#ifndef FLUTTER_PLUGIN_FLUTTER_NATIVE_HTML_TO_PDF_PLUGIN_H_
#define FLUTTER_PLUGIN_FLUTTER_NATIVE_HTML_TO_PDF_PLUGIN_H_

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <WebView2.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <set>
#include <string>
#include <vector>

namespace flutter_native_html_to_pdf {

class ConversionJob;

class FlutterNativeHtmlToPdfPlugin : public flutter::Plugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar);

  FlutterNativeHtmlToPdfPlugin();
  virtual ~FlutterNativeHtmlToPdfPlugin();

  FlutterNativeHtmlToPdfPlugin(const FlutterNativeHtmlToPdfPlugin&) = delete;
  FlutterNativeHtmlToPdfPlugin& operator=(const FlutterNativeHtmlToPdfPlugin&) =
      delete;

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

 private:
  void EnqueueConversion(std::shared_ptr<ConversionJob> job);
  void EnsureEnvironmentAndStartJobs();
  void OnJobCompleted(const std::shared_ptr<ConversionJob>& job);

  ICoreWebView2Environment* environment_ = nullptr;
  bool environment_creating_ = false;
  std::vector<std::shared_ptr<ConversionJob>> pending_jobs_;
  std::set<std::shared_ptr<ConversionJob>> active_jobs_;
  std::shared_ptr<bool> alive_flag_;
};

}  // namespace flutter_native_html_to_pdf

#endif  // FLUTTER_PLUGIN_FLUTTER_NATIVE_HTML_TO_PDF_PLUGIN_H_
