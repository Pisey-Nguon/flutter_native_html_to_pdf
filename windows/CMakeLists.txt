# The Flutter tooling requires that developers have a version of Visual Studio
# installed that includes CMake 3.14 or later.
cmake_minimum_required(VERSION 3.14)

# Project-level configuration.
set(PROJECT_NAME "flutter_native_html_to_pdf")
project(${PROJECT_NAME} LANGUAGES CXX)

cmake_policy(VERSION 3.14...3.25)

# This value is used when generating builds using this plugin, so it must
# not be changed.
set(PLUGIN_NAME "flutter_native_html_to_pdf_plugin")

# ------------------------------------------------------------------------------
# Fetch Microsoft.Web.WebView2 NuGet package (headers + WebView2Loader.dll)
# Uses CMake's built-in download + archive extraction (no nuget.exe required),
# with fallback to nuget.exe if present.
# ------------------------------------------------------------------------------
set(WEBVIEW2_VERSION "1.0.2792.45")
set(WEBVIEW2_PACKAGES_DIR "${CMAKE_BINARY_DIR}/packages")
set(WEBVIEW2_DIR "${WEBVIEW2_PACKAGES_DIR}/Microsoft.Web.WebView2.${WEBVIEW2_VERSION}")
set(WEBVIEW2_NUPKG "${WEBVIEW2_PACKAGES_DIR}/Microsoft.Web.WebView2.${WEBVIEW2_VERSION}.nupkg")

if(NOT EXISTS "${WEBVIEW2_DIR}/build/native/include/WebView2.h")
  file(MAKE_DIRECTORY "${WEBVIEW2_PACKAGES_DIR}")
  find_program(NUGET_EXE NAMES nuget)
  if(NUGET_EXE)
    message(STATUS "Downloading Microsoft.Web.WebView2 ${WEBVIEW2_VERSION} via NuGet...")
    execute_process(
      COMMAND "${NUGET_EXE}" install Microsoft.Web.WebView2
        -Version "${WEBVIEW2_VERSION}"
        -OutputDirectory "${WEBVIEW2_PACKAGES_DIR}"
      RESULT_VARIABLE NUGET_RESULT
    )
  endif()

  if(NOT EXISTS "${WEBVIEW2_DIR}/build/native/include/WebView2.h")
    message(STATUS "Downloading Microsoft.Web.WebView2 ${WEBVIEW2_VERSION} directly from nuget.org...")
    file(DOWNLOAD
      "https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2/${WEBVIEW2_VERSION}"
      "${WEBVIEW2_NUPKG}"
      STATUS DOWNLOAD_STATUS
      TLS_VERIFY ON
    )
    list(GET DOWNLOAD_STATUS 0 DOWNLOAD_ERROR)
    if(NOT DOWNLOAD_ERROR EQUAL 0)
      list(GET DOWNLOAD_STATUS 1 DOWNLOAD_MSG)
      message(FATAL_ERROR
        "Failed to download Microsoft.Web.WebView2 ${WEBVIEW2_VERSION}: ${DOWNLOAD_MSG}")
    endif()

    file(MAKE_DIRECTORY "${WEBVIEW2_DIR}")
    if(CMAKE_VERSION VERSION_GREATER_EQUAL "3.18")
      file(ARCHIVE_EXTRACT
        INPUT "${WEBVIEW2_NUPKG}"
        DESTINATION "${WEBVIEW2_DIR}"
      )
    else()
      execute_process(
        COMMAND powershell -NoProfile -Command
          "Expand-Archive -Force -Path '${WEBVIEW2_NUPKG}' -DestinationPath '${WEBVIEW2_DIR}'"
        RESULT_VARIABLE EXTRACT_RESULT
      )
      if(NOT EXTRACT_RESULT EQUAL 0)
        message(FATAL_ERROR "Failed to extract Microsoft.Web.WebView2 package.")
      endif()
    endif()
  endif()
endif()

# Determine target architecture for WebView2Loader binaries.
string(TOLOWER "${CMAKE_GENERATOR_PLATFORM}" _WV2_GEN_PLAT)
string(TOLOWER "${CMAKE_VS_PLATFORM_NAME}" _WV2_VS_PLAT)
string(TOLOWER "${CMAKE_SYSTEM_PROCESSOR}" _WV2_SYS_PROC)
if(_WV2_GEN_PLAT STREQUAL "arm64" OR _WV2_VS_PLAT STREQUAL "arm64" OR _WV2_SYS_PROC MATCHES "arm64|aarch64")
  set(WEBVIEW2_ARCH "arm64")
elseif(CMAKE_SIZEOF_VOID_P EQUAL 8 OR _WV2_GEN_PLAT STREQUAL "x64" OR _WV2_VS_PLAT STREQUAL "x64")
  set(WEBVIEW2_ARCH "x64")
else()
  set(WEBVIEW2_ARCH "x86")
endif()

set(WEBVIEW2_INCLUDE_DIR "${WEBVIEW2_DIR}/build/native/include")
set(WEBVIEW2_LOADER_LIB "${WEBVIEW2_DIR}/build/native/${WEBVIEW2_ARCH}/WebView2Loader.dll.lib")
set(WEBVIEW2_LOADER_DLL "${WEBVIEW2_DIR}/build/native/${WEBVIEW2_ARCH}/WebView2Loader.dll")

# ------------------------------------------------------------------------------
# Plugin target
# ------------------------------------------------------------------------------
list(APPEND PLUGIN_SOURCES
  "flutter_native_html_to_pdf_plugin.cpp"
  "flutter_native_html_to_pdf_plugin.h"
  "pdf_helpers.h"
)

add_library(${PLUGIN_NAME} SHARED
  "include/flutter_native_html_to_pdf/flutter_native_html_to_pdf_plugin_c_api.h"
  "flutter_native_html_to_pdf_plugin_c_api.cpp"
  ${PLUGIN_SOURCES}
)

apply_standard_settings(${PLUGIN_NAME})

set_target_properties(${PLUGIN_NAME} PROPERTIES
  CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)

target_include_directories(${PLUGIN_NAME}
  INTERFACE "${CMAKE_CURRENT_SOURCE_DIR}/include"
  PRIVATE "${WEBVIEW2_INCLUDE_DIR}"
)

target_link_libraries(${PLUGIN_NAME} PRIVATE
  flutter
  flutter_wrapper_plugin
  "${WEBVIEW2_LOADER_LIB}"
  ole32
  shell32
  user32
)

# Bundle WebView2Loader.dll alongside the Flutter runner executable.
set(flutter_native_html_to_pdf_bundled_libraries
  "${WEBVIEW2_LOADER_DLL}"
  PARENT_SCOPE
)

# ------------------------------------------------------------------------------
# Unit tests (built only when enabled by the example runner)
# ------------------------------------------------------------------------------
if (${include_${PROJECT_NAME}_tests})
  set(TEST_RUNNER "${PROJECT_NAME}_test")
  enable_testing()

  include(FetchContent)
  FetchContent_Declare(
    googletest
    URL https://github.com/google/googletest/archive/release-1.11.0.zip
  )
  set(gtest_force_shared_crt ON CACHE BOOL "" FORCE)
  set(INSTALL_GTEST OFF CACHE BOOL "Disable installation of googletest" FORCE)
  FetchContent_MakeAvailable(googletest)

  add_executable(${TEST_RUNNER}
    test/flutter_native_html_to_pdf_plugin_test.cpp
    ${PLUGIN_SOURCES}
  )
  apply_standard_settings(${TEST_RUNNER})
  target_include_directories(${TEST_RUNNER} PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}"
    "${WEBVIEW2_INCLUDE_DIR}"
  )
  target_link_libraries(${TEST_RUNNER} PRIVATE
    flutter_wrapper_plugin
    "${WEBVIEW2_LOADER_LIB}"
    ole32
    shell32
    user32
    gtest_main
    gmock
  )
  add_custom_command(TARGET ${TEST_RUNNER} POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
      "${FLUTTER_LIBRARY}" $<TARGET_FILE_DIR:${TEST_RUNNER}>
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
      "${WEBVIEW2_LOADER_DLL}" $<TARGET_FILE_DIR:${TEST_RUNNER}>
  )

  include(GoogleTest)
  gtest_discover_tests(${TEST_RUNNER})
endif()
