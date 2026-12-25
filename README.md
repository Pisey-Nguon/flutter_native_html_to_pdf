# Flutter Native HTML to PDF

A Flutter plugin that converts HTML into high-quality PDFs using each platform's native WebView or browser rendering engine — supporting **Android**, **iOS**, **macOS**, **Windows**, and **Web (JS & Wasm)**.

## Platform Support

| Platform | Rendering Engine | `convertHtmlToPdf` | `convertHtmlToPdfBytes` | Requirements |
| :--- | :--- | :---: | :---: | :--- |
| **Android** | Android `WebView` + `PrintDocumentAdapter` | ✅ Saves `.pdf` file | ✅ Returns `Uint8List` | Android API 21+ |
| **iOS** | `WKWebView` + `UIPrintPageRenderer` | ✅ Saves `.pdf` file | ✅ Returns `Uint8List` | iOS 12.0+ (CocoaPods & SPM) |
| **macOS** | `WKWebView` + `NSPrintOperation` | ✅ Saves `.pdf` file | ✅ Returns `Uint8List` | macOS 11.0+ (CocoaPods & SPM) |
| **Windows** | Microsoft Edge `WebView2` (`PrintToPdf` / `PrintToPdfStream`) | ✅ Saves `.pdf` file | ✅ Returns `Uint8List` | Windows 10/11 + Edge WebView2 Runtime |
| **Web** | Browser DOM `<iframe>` + Pure-Dart PDF 1.4 encoder | ✅ Triggers browser download | ✅ Returns `Uint8List` | Modern browsers (JS & Wasm) |

## Features

- **Cross-Platform Native Rendering**: Works on Android, iOS, macOS, Windows, and Web using real platform WebView/browser engines
- **Full CSS Support**: Complete support for modern CSS3, flexbox, CSS Grid, background colors, borders, shadows, and custom fonts
- **HTML to PDF File Conversion**: Save rendered HTML directly to a `.pdf` file (or trigger a browser `.pdf` download on Web)
- **HTML to PDF Bytes Conversion**: Convert HTML directly into in-memory `Uint8List` PDF bytes for sharing, uploading, or previewing
- **Customizable Page Sizes**: Built-in A4, Letter, Legal, A3, A5, B5, Executive, Tabloid, custom dimensions (points, mm, inches), and `.portrait` / `.landscape` orientations
- **Clickable Hyperlinks**: Preserves `<a href>` links as clickable PDF annotations
- **WebAssembly (Wasm) Ready**: Uses `package:web` and conditional `File` exports for full `flutter build web --wasm` compatibility

## Installation

Add this to your package's `pubspec.yaml` file:

```yaml
dependencies:
  flutter_native_html_to_pdf: ^3.2.0
```

## Usage

### Convert HTML to PDF File (Android, iOS, macOS, Windows, Web)

```dart
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_native_html_to_pdf/flutter_native_html_to_pdf.dart';
import 'package:path_provider/path_provider.dart';

final converter = HtmlToPdfConverter();

const htmlContent = """
<!DOCTYPE html>
<html>
<head><title>Sample PDF</title></head>
<body>
    <h1>Hello World!</h1>
    <p>This is a sample PDF.</p>
</body>
</html>
""";

// On Android, iOS, macOS, and Windows, pass a writable directory path.
// On Web, this triggers a browser download of "my_document.pdf".
final targetPath =
    kIsWeb ? '' : (await getApplicationDocumentsDirectory()).path;

final pdfFile = await converter.convertHtmlToPdf(
  html: htmlContent,
  targetDirectory: targetPath,
  targetName: "my_document",
);

print('PDF output: ${pdfFile.path}');
```

### Convert HTML to PDF Bytes (Recommended for Web & In-Memory Workflows)

For better performance when you don't need to save the PDF to disk (or when targeting Flutter Web):

```dart
import 'package:flutter_native_html_to_pdf/flutter_native_html_to_pdf.dart';

final converter = HtmlToPdfConverter();

const htmlContent = """
<!DOCTYPE html>
<html>
<head><title>Sample PDF</title></head>
<body>
    <h1>Hello World!</h1>
    <p>This PDF is generated directly as bytes.</p>
</body>
</html>
""";

final pdfBytes = await converter.convertHtmlToPdfBytes(
  html: htmlContent,
);

print('PDF size: ${pdfBytes.length} bytes');
```

### Custom Page Sizes

You can specify predefined or custom page sizes and orientations:

```dart
import 'package:flutter_native_html_to_pdf/flutter_native_html_to_pdf.dart';

final converter = HtmlToPdfConverter();

// Use a predefined page size
final pdfFile = await converter.convertHtmlToPdf(
  html: htmlContent,
  targetDirectory: targetPath,
  targetName: "my_document",
  pageSize: PdfPageSize.letter, // US Letter size
);

// Custom page size (dimensions in points, 72 points = 1 inch)
final customPageSize = PdfPageSize.custom(
  width: 500,
  height: 700,
  name: 'My Custom Size',
);

// Create from millimeters
final mmPageSize = PdfPageSize.fromMillimeters(
  widthMm: 210,
  heightMm: 297,
  name: 'A4 from mm',
);

// Create from inches
final inchPageSize = PdfPageSize.fromInches(
  widthInches: 8.5,
  heightInches: 11,
  name: 'Letter from inches',
);

// Landscape / portrait orientation
final landscapeA4 = PdfPageSize.a4.landscape;
final portraitA4 = PdfPageSize.a4.portrait;
```

**Available predefined page sizes:**
- `PdfPageSize.a4` - A4 (210mm x 297mm) - Default
- `PdfPageSize.letter` - US Letter (8.5" x 11")
- `PdfPageSize.legal` - US Legal (8.5" x 14")
- `PdfPageSize.a3` - A3 (297mm x 420mm)
- `PdfPageSize.a5` - A5 (148mm x 210mm)
- `PdfPageSize.b5` - B5 (176mm x 250mm)
- `PdfPageSize.executive` - Executive (7.25" x 10.5")
- `PdfPageSize.tabloid` - US Tabloid (11" x 17")

**Note:** If no page size is specified, the default is A4.

## Platform Setup & Notes

### macOS
- Uses native `WKWebView` + `NSPrintOperation` and supports both **CocoaPods** and **Swift Package Manager**.
- Requires **macOS 11.0 or later** at runtime.
- If your HTML loads external images or web fonts over HTTP/HTTPS in a sandboxed macOS app, enable outgoing network access in both `macos/Runner/DebugProfile.entitlements` and `macos/Runner/Release.entitlements`:

```xml
<key>com.apple.security.network.client</key>
<true/>
```

### Windows
- Uses the **Microsoft Edge WebView2 Runtime** (pre-installed on Windows 11 and modern Windows 10 systems).
- During `flutter build windows`, CMake automatically downloads `Microsoft.Web.WebView2` and bundles `WebView2Loader.dll` alongside your app (for `x64`, `arm64`, and `x86`) — no manual `nuget.exe` installation is required.
- Supports both small and large (> 2 MB) HTML documents (such as HTML with embedded base64 images).

### Web
- Works with both standard **JS** (`flutter build web`) and **WebAssembly** (`flutter build web --wasm`) builds.
- `convertHtmlToPdfBytes` renders HTML in an offscreen browser `<iframe>` and returns multi-page PDF bytes (`Uint8List`) with clickable `<a href>` link annotations.
- `convertHtmlToPdf` generates the PDF bytes and automatically triggers a browser file download named `<targetName>.pdf` (browsers do not expose arbitrary local filesystem paths).
- For external `<img>` elements from another domain, the remote server must provide CORS headers (`Access-Control-Allow-Origin`) to be captured into the canvas; base64 `data:` images always work offline.

### Android
If your HTML loads external images via HTTP/HTTPS, add the `INTERNET` permission to `android/app/src/main/AndroidManifest.xml`:

```xml
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-permission android:name="android.permission.INTERNET" />

    <application>
        ...
    </application>
</manifest>
```

### iOS
If your HTML loads non-HTTPS external images, configure App Transport Security in `ios/Runner/Info.plist`:

```xml
<key>NSAppTransportSecurity</key>
<dict>
    <key>NSAllowsArbitraryLoads</key>
    <true/>
</dict>
```

## CSS Styles, Fonts & Images

This plugin supports modern HTML5 and CSS3 styling across all supported platforms (**Android, iOS, macOS, Windows, and Web**):
- **Colors & Backgrounds**: Background colors, text colors, gradients, borders
- **Typography**: Font families, sizes, weights, styles, and web fonts
- **Layout**: Margins, padding, flexbox, CSS Grid, positioning, border-radius
- **Images**: External HTTP/HTTPS URLs, base64 `data:` URIs, and local images (on native platforms)

```dart
const htmlContent = """
<!DOCTYPE html>
<html>
<head>
    <title>Styled PDF</title>
    <style>
        body {
            font-family: Arial, sans-serif;
            margin: 20px;
        }
        h1 {
            color: #ff0000;
            font-weight: bold;
        }
        p {
            color: #008000;
            font-size: 16px;
        }
        .highlight {
            background-color: #ffff00;
            padding: 10px;
        }
    </style>
</head>
<body>
    <h1>Red Heading</h1>
    <p>Green paragraph text.</p>
    <div class="highlight">
        <p>Yellow highlighted section.</p>
    </div>
</body>
</html>
""";
```

## Migration from v1.x and v2.x

If you're upgrading from version 1.x or 2.x, the API remains the same:

```dart
// Old (v1.x)
final plugin = FlutterNativeHtmlToPdf();
final pdfFile = await plugin.convertHtmlToPdf(...);

// New (v2.x and v3.x)
final converter = HtmlToPdfConverter();
final pdfFile = await converter.convertHtmlToPdf(...);
```
