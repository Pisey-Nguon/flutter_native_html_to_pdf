#include "flutter_native_html_to_pdf_plugin.h"

#include <shlobj.h>

#include <atomic>
#include <cstdint>
#include <cwchar>
#include <filesystem>
#include <fstream>
#include <functional>
#include <iomanip>
#include <sstream>
#include <system_error>
#include <utility>

#include "pdf_helpers.h"

namespace flutter_native_html_to_pdf {

namespace {

// WebView2's NavigateToString rejects HTML larger than 2 MB. Above this UTF-16
// code-unit threshold (~1.5 MB), we load via a temporary file:// URI instead.
constexpr size_t kNavigateToStringMaxChars = 750000;
constexpr const wchar_t* kReadyWebMessage = L"\"__flutter_pdf_ready__\"";

// -----------------------------------------------------------------------------
// Lightweight exception-free COM helpers (no WIL / WRL dependency required,
// compiles cleanly under _HAS_EXCEPTIONS=0 and /W4 /WX).
// -----------------------------------------------------------------------------

template <typename T>
class ComPtr {
 public:
  ComPtr() = default;
  explicit ComPtr(T* ptr) : ptr_(ptr) {}
  ComPtr(const ComPtr& other) : ptr_(other.ptr_) {
    if (ptr_) ptr_->AddRef();
  }
  ComPtr(ComPtr&& other) noexcept : ptr_(other.ptr_) { other.ptr_ = nullptr; }
  ~ComPtr() { Reset(); }

  ComPtr& operator=(const ComPtr& other) {
    if (this != &other) {
      Reset();
      ptr_ = other.ptr_;
      if (ptr_) ptr_->AddRef();
    }
    return *this;
  }

  ComPtr& operator=(ComPtr&& other) noexcept {
    if (this != &other) {
      Reset();
      ptr_ = other.ptr_;
      other.ptr_ = nullptr;
    }
    return *this;
  }

  void Reset() {
    if (ptr_) {
      ptr_->Release();
      ptr_ = nullptr;
    }
  }

  T* Get() const { return ptr_; }
  T** Put() {
    Reset();
    return &ptr_;
  }
  T* operator->() const { return ptr_; }
  explicit operator bool() const { return ptr_ != nullptr; }

 private:
  T* ptr_ = nullptr;
};

template <typename Interface, typename Arg1, typename Arg2>
class ComCallback2 final : public Interface {
 public:
  using Fn = std::function<HRESULT(Arg1, Arg2)>;

  explicit ComCallback2(Fn fn) : fn_(std::move(fn)) {}

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid,
                                           void** ppvObject) override {
    if (!ppvObject) return E_POINTER;
    if (riid == IID_IUnknown || riid == __uuidof(Interface)) {
      *ppvObject = static_cast<Interface*>(this);
      AddRef();
      return S_OK;
    }
    *ppvObject = nullptr;
    return E_NOINTERFACE;
  }

  ULONG STDMETHODCALLTYPE AddRef() override {
    return ref_count_.fetch_add(1, std::memory_order_relaxed) + 1;
  }

  ULONG STDMETHODCALLTYPE Release() override {
    const ULONG count = ref_count_.fetch_sub(1, std::memory_order_acq_rel) - 1;
    if (count == 0) {
      delete this;
    }
    return count;
  }

  HRESULT STDMETHODCALLTYPE Invoke(Arg1 a1, Arg2 a2) override {
    return fn_(a1, a2);
  }

 private:
  std::atomic<ULONG> ref_count_{1};
  Fn fn_;
};

// -----------------------------------------------------------------------------
// UTF-8 / UTF-16 & filesystem utilities
// -----------------------------------------------------------------------------

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return {};
  const int required = MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
  if (required <= 0) return {};
  std::wstring wide(static_cast<size_t>(required), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      wide.data(), required);
  return wide;
}

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) return {};
  const int required = WideCharToMultiByte(CP_UTF8, 0, wide.data(),
                                           static_cast<int>(wide.size()),
                                           nullptr, 0, nullptr, nullptr);
  if (required <= 0) return {};
  std::string utf8(static_cast<size_t>(required), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
                      utf8.data(), required, nullptr, nullptr);
  return utf8;
}

std::filesystem::path GetTempBaseDirectory() {
  wchar_t temp_dir[MAX_PATH]{};
  const DWORD len = GetTempPathW(MAX_PATH, temp_dir);
  if (len > 0 && len < MAX_PATH) {
    return std::filesystem::path(temp_dir);
  }
  std::error_code ec;
  auto fallback = std::filesystem::temp_directory_path(ec);
  return ec ? std::filesystem::path() : fallback;
}

std::wstring GetWebView2UserDataFolder() {
  PWSTR local_app_data = nullptr;
  if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr,
                                     &local_app_data)) &&
      local_app_data != nullptr) {
    std::filesystem::path dir(local_app_data);
    CoTaskMemFree(local_app_data);
    dir /= L"flutter_native_html_to_pdf_webview2";
    std::error_code ec;
    std::filesystem::create_directories(dir, ec);
    return dir.wstring();
  }

  std::filesystem::path dir = GetTempBaseDirectory();
  if (!dir.empty()) {
    dir /= L"flutter_native_html_to_pdf_webview2";
    std::error_code ec;
    std::filesystem::create_directories(dir, ec);
    return dir.wstring();
  }
  return {};
}

std::wstring CreateUniqueTempPath(const wchar_t* prefix,
                                  const wchar_t* extension) {
  static std::atomic<uint64_t> counter{0};
  const std::filesystem::path base = GetTempBaseDirectory();
  const uint64_t seq = counter.fetch_add(1, std::memory_order_relaxed);
  std::wostringstream name;
  name << prefix << GetCurrentProcessId() << L"_" << GetTickCount64() << L"_"
       << seq << extension;
  return (base / name.str()).wstring();
}

std::wstring PathToFileUri(const std::wstring& path) {
  std::string utf8 = WideToUtf8(path);
  for (char& ch : utf8) {
    if (ch == '\\') ch = '/';
  }
  std::ostringstream encoded;
  encoded << "file:///";
  for (unsigned char c : utf8) {
    if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
        (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' ||
        c == '~' || c == '/' || c == ':') {
      encoded << static_cast<char>(c);
    } else {
      encoded << '%' << std::uppercase << std::hex << std::setw(2)
              << std::setfill('0') << static_cast<int>(c);
    }
  }
  return Utf8ToWide(encoded.str());
}

bool WriteUtf8File(const std::wstring& path, const std::string& content) {
  std::ofstream file(std::filesystem::path(path),
                     std::ios::binary | std::ios::trunc);
  if (!file.is_open()) return false;
  file.write(content.data(), static_cast<std::streamsize>(content.size()));
  return static_cast<bool>(file);
}

bool ReadFileBytes(const std::wstring& path, std::vector<uint8_t>* out_bytes) {
  std::ifstream file(std::filesystem::path(path),
                     std::ios::binary | std::ios::ate);
  if (!file.is_open()) return false;
  const std::streamsize size = file.tellg();
  if (size <= 0) return false;
  file.seekg(0, std::ios::beg);
  out_bytes->resize(static_cast<size_t>(size));
  return static_cast<bool>(
      file.read(reinterpret_cast<char*>(out_bytes->data()), size));
}

bool ReadAllFromIStream(IStream* stream, std::vector<uint8_t>* out_bytes) {
  if (!stream || !out_bytes) return false;
  LARGE_INTEGER zero{};
  stream->Seek(zero, STREAM_SEEK_SET, nullptr);

  out_bytes->clear();
  uint8_t chunk[16384];
  while (true) {
    ULONG bytes_read = 0;
    const HRESULT hr = stream->Read(chunk, sizeof(chunk), &bytes_read);
    if (FAILED(hr)) return false;
    if (bytes_read == 0) break;
    out_bytes->insert(out_bytes->end(), chunk, chunk + bytes_read);
    if (hr == S_FALSE) break;
  }
  return !out_bytes->empty();
}

std::string FormatHResult(const char* prefix, HRESULT hr) {
  std::ostringstream oss;
  oss << prefix << " (HRESULT 0x" << std::hex << static_cast<unsigned long>(hr)
      << ")";
  return oss.str();
}

constexpr const wchar_t* kHostWindowClassName =
    L"FlutterNativeHtmlToPdfOffscreenHost";

/// Creates an offscreen, fully transparent, non-activating popup HWND.
///
/// Crucially, the window IS shown with `SW_SHOWNOACTIVATE` and `LWA_ALPHA = 0`
/// (never visible on screen, never in taskbar/Alt-Tab, never steals focus) so
/// Chromium's compositor stays active and WebView2 `PrintToPdf` never produces
/// blank pages.
HWND CreateOffscreenHostWindow(int width, int height) {
  static bool class_registered = false;
  const HINSTANCE hinstance = GetModuleHandleW(nullptr);
  if (!class_registered) {
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(WNDCLASSEXW);
    wc.lpfnWndProc = DefWindowProcW;
    wc.hInstance = hinstance;
    wc.lpszClassName = kHostWindowClassName;
    if (RegisterClassExW(&wc) != 0 ||
        GetLastError() == ERROR_CLASS_ALREADY_EXISTS) {
      class_registered = true;
    }
  }
  HWND hwnd = CreateWindowExW(
      WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_LAYERED | WS_EX_TRANSPARENT,
      kHostWindowClassName, L"", WS_POPUP, -32000, -32000, width, height,
      nullptr, nullptr, hinstance, nullptr);
  if (hwnd) {
    SetLayeredWindowAttributes(hwnd, 0, 0, LWA_ALPHA);
    ShowWindow(hwnd, SW_SHOWNOACTIVATE);
  }
  return hwnd;
}

bool TryGetStringArg(const flutter::EncodableMap& args,
                     const char* key,
                     std::string* out) {
  const auto it = args.find(flutter::EncodableValue(key));
  if (it == args.end()) return false;
  if (const auto* str = std::get_if<std::string>(&it->second)) {
    *out = *str;
    return true;
  }
  return false;
}

bool TryGetDoubleArg(const flutter::EncodableMap& args,
                     const char* key,
                     double* out) {
  const auto it = args.find(flutter::EncodableValue(key));
  if (it == args.end()) return false;
  if (const auto* d = std::get_if<double>(&it->second)) {
    *out = *d;
    return true;
  }
  if (const auto* i32 = std::get_if<int32_t>(&it->second)) {
    *out = static_cast<double>(*i32);
    return true;
  }
  if (const auto* i64 = std::get_if<int64_t>(&it->second)) {
    *out = static_cast<double>(*i64);
    return true;
  }
  return false;
}

}  // namespace

// -----------------------------------------------------------------------------
// ConversionJob – manages one HTML-to-PDF conversion on an offscreen WebView2
// -----------------------------------------------------------------------------

class ConversionJob : public std::enable_shared_from_this<ConversionJob> {
 public:
  ConversionJob(
      std::string html,
      bool return_bytes,
      std::string target_directory,
      std::string target_name,
      double page_width_pt,
      double page_height_pt,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result,
      std::function<void(const std::shared_ptr<ConversionJob>&)> on_done)
      : html_(std::move(html)),
        return_bytes_(return_bytes),
        target_directory_(std::move(target_directory)),
        target_name_(std::move(target_name)),
        geometry_(ComputePrintPageGeometry(page_width_pt, page_height_pt)),
        result_(std::move(result)),
        on_done_(std::move(on_done)) {}

  ~ConversionJob() { CleanupResources(); }

  void Start(ICoreWebView2Environment* environment) {
    if (completed_) return;
    if (!environment) {
      Fail("WEBVIEW2_ERROR", "WebView2 environment is not available.");
      return;
    }
    environment_ = ComPtr<ICoreWebView2Environment>(environment);
    environment_->AddRef();

    host_hwnd_ = CreateOffscreenHostWindow(geometry_.css_width_px,
                                           geometry_.css_height_px);
    if (!host_hwnd_) {
      Fail("WINDOW_ERROR", "Failed to create offscreen host window for WebView2.");
      return;
    }

    auto self = shared_from_this();
    auto* handler = new ComCallback2<
        ICoreWebView2CreateCoreWebView2ControllerCompletedHandler, HRESULT,
        ICoreWebView2Controller*>(
        [self](HRESULT hr, ICoreWebView2Controller* controller) -> HRESULT {
          self->OnControllerCreated(hr, controller);
          return S_OK;
        });

    const HRESULT hr =
        environment_->CreateCoreWebView2Controller(host_hwnd_, handler);
    handler->Release();
    if (FAILED(hr)) {
      Fail("WEBVIEW2_ERROR",
           FormatHResult("CreateCoreWebView2Controller failed", hr));
    }
  }

  void Fail(const std::string& code, const std::string& message) {
    if (completed_) return;
    completed_ = true;

    auto result = std::move(result_);
    auto on_done = std::move(on_done_);
    CleanupResources();

    if (result) {
      result->Error(code, message);
    }
    if (on_done) {
      on_done(shared_from_this());
    }
  }

 private:
  void Succeed(flutter::EncodableValue value) {
    if (completed_) return;
    completed_ = true;

    auto result = std::move(result_);
    auto on_done = std::move(on_done_);
    CleanupResources();

    if (result) {
      result->Success(value);
    }
    if (on_done) {
      on_done(shared_from_this());
    }
  }

  void OnControllerCreated(HRESULT hr, ICoreWebView2Controller* controller) {
    if (completed_) return;
    if (FAILED(hr) || !controller) {
      Fail("WEBVIEW2_ERROR",
           FormatHResult("Failed to create WebView2 controller", hr));
      return;
    }

    controller_ = ComPtr<ICoreWebView2Controller>(controller);
    controller_->AddRef();

    RECT bounds{0, 0, geometry_.css_width_px, geometry_.css_height_px};
    controller_->put_Bounds(bounds);
    // Keep IsVisible = TRUE on the transparent offscreen window so Chromium
    // performs full layout, font loading, and painting before PrintToPdf.
    controller_->put_IsVisible(TRUE);

    hr = controller_->get_CoreWebView2(webview_.Put());
    if (FAILED(hr) || !webview_) {
      Fail("WEBVIEW2_ERROR", FormatHResult("Failed to get CoreWebView2", hr));
      return;
    }

    auto self = shared_from_this();
    auto* nav_handler =
        new ComCallback2<ICoreWebView2NavigationCompletedEventHandler,
                         ICoreWebView2*,
                         ICoreWebView2NavigationCompletedEventArgs*>(
            [self](ICoreWebView2*,
                   ICoreWebView2NavigationCompletedEventArgs* args) -> HRESULT {
              self->OnNavigationCompleted(args);
              return S_OK;
            });

    hr = webview_->add_NavigationCompleted(nav_handler, &nav_token_);
    nav_handler->Release();
    if (FAILED(hr)) {
      Fail("WEBVIEW2_ERROR",
           FormatHResult("Failed to attach NavigationCompleted handler", hr));
      return;
    }

    const std::string prepared_html = InjectPrintColorAdjust(html_);
    const std::wstring wide_html = Utf8ToWide(prepared_html);

    if (wide_html.size() <= kNavigateToStringMaxChars) {
      hr = webview_->NavigateToString(wide_html.c_str());
      if (FAILED(hr)) {
        Fail("LOAD_FAILED", FormatHResult("NavigateToString failed", hr));
      }
      return;
    }

    // Large HTML (> ~1.5 MB, e.g., embedded base64 images): write to a temp
    // .html file and load via file:// URI to bypass WebView2's 2 MB string cap.
    temp_html_path_ = CreateUniqueTempPath(L"flutter_html_src_", L".html");
    if (!WriteUtf8File(temp_html_path_, prepared_html)) {
      Fail("FILE_ERROR", "Failed to write temporary HTML file for WebView2.");
      return;
    }
    const std::wstring file_uri = PathToFileUri(temp_html_path_);
    hr = webview_->Navigate(file_uri.c_str());
    if (FAILED(hr)) {
      Fail("LOAD_FAILED", FormatHResult("Navigate(file://) failed", hr));
    }
  }

  void OnNavigationCompleted(ICoreWebView2NavigationCompletedEventArgs* args) {
    if (completed_) return;
    if (webview_ && nav_token_.value != 0) {
      webview_->remove_NavigationCompleted(nav_token_);
      nav_token_.value = 0;
    }

    BOOL is_success = FALSE;
    if (args) {
      args->get_IsSuccess(&is_success);
    }
    if (!is_success) {
      Fail("LOAD_FAILED", "WebView2 failed to load HTML content.");
      return;
    }

    WaitForRenderAndExport();
  }

  /// Waits for webfonts, images, and two animation frames inside the loaded
  /// document before invoking PrintToPdf so dynamic styles/fonts are painted.
  void WaitForRenderAndExport() {
    auto self = shared_from_this();
    auto* msg_handler =
        new ComCallback2<ICoreWebView2WebMessageReceivedEventHandler,
                         ICoreWebView2*,
                         ICoreWebView2WebMessageReceivedEventArgs*>(
            [self](ICoreWebView2*,
                   ICoreWebView2WebMessageReceivedEventArgs* args) -> HRESULT {
              if (!args) return S_OK;
              LPWSTR raw_json = nullptr;
              if (SUCCEEDED(args->get_WebMessageAsJson(&raw_json)) &&
                  raw_json != nullptr) {
                const bool matched = (wcscmp(raw_json, kReadyWebMessage) == 0);
                CoTaskMemFree(raw_json);
                if (matched) {
                  self->StartExportOnce();
                }
              }
              return S_OK;
            });

    HRESULT hr = webview_->add_WebMessageReceived(msg_handler, &msg_token_);
    msg_handler->Release();
    if (FAILED(hr)) {
      StartExportOnce();
      return;
    }

    static constexpr const wchar_t* kWaitScript =
        L"(function(){"
        L"var sent=false;"
        L"function done(){if(sent)return;sent=true;"
        L"if(window.chrome&&window.chrome.webview){"
        L"window.chrome.webview.postMessage('__flutter_pdf_ready__');}}"
        L"function afterPaint(){"
        L"requestAnimationFrame(function(){requestAnimationFrame(done);});}"
        L"setTimeout(done,6000);"
        L"var imgs=Array.prototype.slice.call(document.images||[]);"
        L"var waits=imgs.filter(function(i){return !i.complete;}).map(function(i){"
        L"return new Promise(function(r){"
        L"i.addEventListener('load',r,{once:true});"
        L"i.addEventListener('error',r,{once:true});"
        L"setTimeout(r,5000);});});"
        L"if(document.fonts&&document.fonts.ready){"
        L"waits.push(Promise.race([document.fonts.ready,"
        L"new Promise(function(r){setTimeout(r,3000);})]));}"
        L"Promise.all(waits).then(afterPaint,afterPaint);"
        L"})();";

    auto* exec_handler =
        new ComCallback2<ICoreWebView2ExecuteScriptCompletedHandler, HRESULT,
                         LPCWSTR>(
            [self](HRESULT exec_hr, LPCWSTR) -> HRESULT {
              if (FAILED(exec_hr)) {
                self->StartExportOnce();
              }
              return S_OK;
            });

    hr = webview_->ExecuteScript(kWaitScript, exec_handler);
    exec_handler->Release();
    if (FAILED(hr)) {
      StartExportOnce();
    }
  }

  void StartExportOnce() {
    if (completed_ || export_started_) return;
    export_started_ = true;

    if (webview_ && msg_token_.value != 0) {
      webview_->remove_WebMessageReceived(msg_token_);
      msg_token_.value = 0;
    }

    ComPtr<ICoreWebView2PrintSettings> print_settings = BuildPrintSettings();
    if (return_bytes_) {
      ExportToBytes(print_settings.Get());
    } else {
      ExportToFile(print_settings.Get());
    }
  }

  ComPtr<ICoreWebView2PrintSettings> BuildPrintSettings() {
    ComPtr<ICoreWebView2Environment6> env6;
    if (!environment_ ||
        FAILED(environment_->QueryInterface(IID_PPV_ARGS(env6.Put()))) ||
        !env6) {
      return {};
    }

    ComPtr<ICoreWebView2PrintSettings> settings;
    if (FAILED(env6->CreatePrintSettings(settings.Put())) || !settings) {
      return {};
    }

    settings->put_Orientation(geometry_.is_landscape
                                  ? COREWEBVIEW2_PRINT_ORIENTATION_LANDSCAPE
                                  : COREWEBVIEW2_PRINT_ORIENTATION_PORTRAIT);
    settings->put_PageWidth(geometry_.width_inches);
    settings->put_PageHeight(geometry_.height_inches);
    settings->put_MarginTop(0.0);
    settings->put_MarginBottom(0.0);
    settings->put_MarginLeft(0.0);
    settings->put_MarginRight(0.0);
    settings->put_ShouldPrintBackgrounds(TRUE);
    settings->put_ShouldPrintSelectionOnly(FALSE);
    settings->put_ShouldPrintHeaderAndFooter(FALSE);
    return settings;
  }

  void ExportToFile(ICoreWebView2PrintSettings* settings) {
    std::filesystem::path dir_path(Utf8ToWide(target_directory_));
    std::error_code ec;
    if (!dir_path.empty()) {
      std::filesystem::create_directories(dir_path, ec);
      if (ec) {
        Fail("FILE_ERROR", "Failed to create target directory: " + ec.message());
        return;
      }
    }

    const std::filesystem::path file_path =
        dir_path / Utf8ToWide(target_name_ + ".pdf");
    const std::wstring wide_path = file_path.wstring();

    ComPtr<ICoreWebView2_7> webview7;
    HRESULT hr = webview_->QueryInterface(IID_PPV_ARGS(webview7.Put()));
    if (FAILED(hr) || !webview7) {
      Fail("WEBVIEW2_ERROR",
           "Installed WebView2 Runtime does not support PrintToPdf.");
      return;
    }

    auto self = shared_from_this();
    auto* handler = new ComCallback2<ICoreWebView2PrintToPdfCompletedHandler,
                                     HRESULT, BOOL>(
        [self, wide_path](HRESULT print_hr, BOOL is_successful) -> HRESULT {
          if (SUCCEEDED(print_hr) && is_successful) {
            self->Succeed(flutter::EncodableValue(WideToUtf8(wide_path)));
          } else {
            self->Fail("PDF_ERROR",
                       FormatHResult("WebView2 PrintToPdf failed", print_hr));
          }
          return S_OK;
        });

    hr = webview7->PrintToPdf(wide_path.c_str(), settings, handler);
    handler->Release();
    if (FAILED(hr)) {
      Fail("PDF_ERROR", FormatHResult("PrintToPdf invocation failed", hr));
    }
  }

  void ExportToBytes(ICoreWebView2PrintSettings* settings) {
    // Prefer ICoreWebView2_16::PrintToPdfStream to avoid temp disk I/O.
    ComPtr<ICoreWebView2_16> webview16;
    if (SUCCEEDED(webview_->QueryInterface(IID_PPV_ARGS(webview16.Put()))) &&
        webview16) {
      auto self = shared_from_this();
      auto* handler =
          new ComCallback2<ICoreWebView2PrintToPdfStreamCompletedHandler,
                           HRESULT, IStream*>(
              [self](HRESULT print_hr, IStream* pdf_stream) -> HRESULT {
                if (FAILED(print_hr) || !pdf_stream) {
                  self->Fail("PDF_ERROR",
                             FormatHResult("WebView2 PrintToPdfStream failed",
                                           print_hr));
                  return S_OK;
                }
                std::vector<uint8_t> bytes;
                if (!ReadAllFromIStream(pdf_stream, &bytes)) {
                  self->Fail("READ_ERROR",
                             "Failed to read PDF bytes from WebView2 stream.");
                  return S_OK;
                }
                self->Succeed(flutter::EncodableValue(bytes));
                return S_OK;
              });

      const HRESULT hr = webview16->PrintToPdfStream(settings, handler);
      handler->Release();
      if (SUCCEEDED(hr)) {
        return;
      }
    }

    // Fallback for older WebView2 Runtimes without ICoreWebView2_16:
    // print to a temp file, read the bytes, and delete the temp file.
    ComPtr<ICoreWebView2_7> webview7;
    HRESULT hr = webview_->QueryInterface(IID_PPV_ARGS(webview7.Put()));
    if (FAILED(hr) || !webview7) {
      Fail("WEBVIEW2_ERROR",
           "Installed WebView2 Runtime does not support PrintToPdf.");
      return;
    }

    const std::wstring temp_path =
        CreateUniqueTempPath(L"flutter_html_pdf_", L".pdf");
    auto self = shared_from_this();
    auto* handler = new ComCallback2<ICoreWebView2PrintToPdfCompletedHandler,
                                     HRESULT, BOOL>(
        [self, temp_path](HRESULT print_hr, BOOL is_successful) -> HRESULT {
          std::vector<uint8_t> bytes;
          const bool ok = SUCCEEDED(print_hr) && is_successful &&
                          ReadFileBytes(temp_path, &bytes);
          std::error_code ec;
          std::filesystem::remove(std::filesystem::path(temp_path), ec);
          if (ok) {
            self->Succeed(flutter::EncodableValue(bytes));
          } else {
            self->Fail("PDF_ERROR",
                       FormatHResult("WebView2 PrintToPdf fallback failed",
                                     print_hr));
          }
          return S_OK;
        });

    hr = webview7->PrintToPdf(temp_path.c_str(), settings, handler);
    handler->Release();
    if (FAILED(hr)) {
      std::error_code ec;
      std::filesystem::remove(std::filesystem::path(temp_path), ec);
      Fail("PDF_ERROR",
           FormatHResult("PrintToPdf fallback invocation failed", hr));
    }
  }

  void CleanupResources() {
    if (webview_) {
      if (nav_token_.value != 0) {
        webview_->remove_NavigationCompleted(nav_token_);
        nav_token_.value = 0;
      }
      if (msg_token_.value != 0) {
        webview_->remove_WebMessageReceived(msg_token_);
        msg_token_.value = 0;
      }
    }
    webview_.Reset();
    if (controller_) {
      controller_->Close();
      controller_.Reset();
    }
    environment_.Reset();
    if (host_hwnd_) {
      DestroyWindow(host_hwnd_);
      host_hwnd_ = nullptr;
    }
    if (!temp_html_path_.empty()) {
      std::error_code ec;
      std::filesystem::remove(std::filesystem::path(temp_html_path_), ec);
      temp_html_path_.clear();
    }
  }

  std::string html_;
  bool return_bytes_;
  std::string target_directory_;
  std::string target_name_;
  PrintPageGeometry geometry_;
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result_;
  std::function<void(const std::shared_ptr<ConversionJob>&)> on_done_;

  ComPtr<ICoreWebView2Environment> environment_;
  ComPtr<ICoreWebView2Controller> controller_;
  ComPtr<ICoreWebView2> webview_;
  EventRegistrationToken nav_token_{};
  EventRegistrationToken msg_token_{};
  HWND host_hwnd_ = nullptr;
  std::wstring temp_html_path_;
  bool export_started_ = false;
  bool completed_ = false;
};

// -----------------------------------------------------------------------------
// FlutterNativeHtmlToPdfPlugin
// -----------------------------------------------------------------------------

void FlutterNativeHtmlToPdfPlugin::RegisterWithRegistrar(
    flutter::PluginRegistrarWindows* registrar) {
  auto channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          registrar->messenger(), "flutter_native_html_to_pdf",
          &flutter::StandardMethodCodec::GetInstance());

  auto plugin = std::make_unique<FlutterNativeHtmlToPdfPlugin>();

  channel->SetMethodCallHandler(
      [plugin_pointer = plugin.get()](const auto& call, auto result) {
        plugin_pointer->HandleMethodCall(call, std::move(result));
      });

  registrar->AddPlugin(std::move(plugin));
}

FlutterNativeHtmlToPdfPlugin::FlutterNativeHtmlToPdfPlugin()
    : alive_flag_(std::make_shared<bool>(true)) {}

FlutterNativeHtmlToPdfPlugin::~FlutterNativeHtmlToPdfPlugin() {
  *alive_flag_ = false;
  pending_jobs_.clear();
  active_jobs_.clear();
  if (environment_) {
    environment_->Release();
    environment_ = nullptr;
  }
}

void FlutterNativeHtmlToPdfPlugin::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const auto& method = method_call.method_name();

  if (method != "convertHtmlToPdf" && method != "convertHtmlToPdfBytes") {
    result->NotImplemented();
    return;
  }

  const auto* args =
      std::get_if<flutter::EncodableMap>(method_call.arguments());
  if (!args) {
    result->Error("INVALID_ARGUMENTS", "Expected a map of arguments.");
    return;
  }

  std::string html;
  if (!TryGetStringArg(*args, "html", &html)) {
    result->Error("INVALID_ARGUMENTS", "Missing required argument: html");
    return;
  }

  const bool return_bytes = (method == "convertHtmlToPdfBytes");
  std::string target_directory;
  std::string target_name;
  if (!return_bytes) {
    if (!TryGetStringArg(*args, "targetDirectory", &target_directory) ||
        !TryGetStringArg(*args, "targetName", &target_name)) {
      result->Error(
          "INVALID_ARGUMENTS",
          "Missing required arguments: html, targetDirectory, targetName");
      return;
    }
  }

  double page_width = kDefaultPageWidthPoints;
  double page_height = kDefaultPageHeightPoints;
  TryGetDoubleArg(*args, "pageWidth", &page_width);
  TryGetDoubleArg(*args, "pageHeight", &page_height);

  auto alive = alive_flag_;
  auto job = std::make_shared<ConversionJob>(
      std::move(html), return_bytes, std::move(target_directory),
      std::move(target_name), page_width, page_height, std::move(result),
      [this, alive](const std::shared_ptr<ConversionJob>& finished) {
        if (*alive) {
          OnJobCompleted(finished);
        }
      });

  EnqueueConversion(std::move(job));
}

void FlutterNativeHtmlToPdfPlugin::EnqueueConversion(
    std::shared_ptr<ConversionJob> job) {
  active_jobs_.insert(job);
  if (environment_) {
    job->Start(environment_);
    return;
  }
  pending_jobs_.push_back(std::move(job));
  EnsureEnvironmentAndStartJobs();
}

void FlutterNativeHtmlToPdfPlugin::EnsureEnvironmentAndStartJobs() {
  if (environment_creating_ || environment_) return;
  environment_creating_ = true;

  const std::wstring user_data_folder = GetWebView2UserDataFolder();
  auto alive = alive_flag_;
  auto* env_handler = new ComCallback2<
      ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler, HRESULT,
      ICoreWebView2Environment*>(
      [this, alive](HRESULT hr, ICoreWebView2Environment* env) -> HRESULT {
        if (!*alive) return S_OK;
        environment_creating_ = false;
        auto queued = std::move(pending_jobs_);
        pending_jobs_.clear();

        if (FAILED(hr) || !env) {
          const std::string msg = FormatHResult(
              "Failed to initialize Microsoft Edge WebView2 Runtime. "
              "Ensure WebView2 Runtime is installed",
              hr);
          for (auto& job : queued) {
            job->Fail("WEBVIEW2_INIT_FAILED", msg);
          }
          return S_OK;
        }

        environment_ = env;
        environment_->AddRef();
        for (auto& job : queued) {
          job->Start(environment_);
        }
        return S_OK;
      });

  const HRESULT hr = CreateCoreWebView2EnvironmentWithOptions(
      nullptr, user_data_folder.empty() ? nullptr : user_data_folder.c_str(),
      nullptr, env_handler);
  env_handler->Release();

  if (FAILED(hr)) {
    environment_creating_ = false;
    auto queued = std::move(pending_jobs_);
    pending_jobs_.clear();
    const std::string msg = FormatHResult(
        "CreateCoreWebView2EnvironmentWithOptions failed", hr);
    for (auto& job : queued) {
      job->Fail("WEBVIEW2_INIT_FAILED", msg);
    }
  }
}

void FlutterNativeHtmlToPdfPlugin::OnJobCompleted(
    const std::shared_ptr<ConversionJob>& job) {
  active_jobs_.erase(job);
}

}  // namespace flutter_native_html_to_pdf
