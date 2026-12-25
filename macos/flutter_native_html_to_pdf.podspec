Pod::Spec.new do |s|
  s.name             = 'flutter_native_html_to_pdf'
  s.version          = '3.2.0'
  s.summary          = 'A Flutter plugin that uses native WKWebView to render HTML and convert it to a PDF.'
  s.description      = <<-DESC
A Flutter plugin that uses WKWebView on macOS to render HTML content and generate high-quality
PDF files or PDF bytes without any third-party dependencies.
                       DESC
  s.homepage         = 'https://github.com/Pisey-Nguon/flutter_native_html_to_pdf'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Pisey Nguon' => 'author@example.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'flutter_native_html_to_pdf/Sources/flutter_native_html_to_pdf/**/*.swift'
  s.dependency 'FlutterMacOS'
  s.platform         = :osx, '10.15'
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES'
  }
  s.swift_version = '5.0'
end
