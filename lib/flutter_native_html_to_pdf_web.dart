import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_web_plugins/flutter_web_plugins.dart';
import 'package:web/web.dart' as web;

import 'src/web/pdf_document_builder.dart';

/// Web implementation of the `flutter_native_html_to_pdf` plugin.
///
/// Renders HTML inside a hidden same-origin browser `<iframe>` (using the
/// browser's native HTML/CSS/JS engine), extracts clickable `<a href>` link
/// regions, rasterizes each page to a high-DPI canvas via SVG `<foreignObject>`,
/// and assembles a multi-page PDF 1.4 binary.
///
/// - `convertHtmlToPdfBytes`: returns the generated PDF as a [Uint8List].
/// - `convertHtmlToPdf`: generates the PDF bytes, triggers a browser download
///   named `<targetName>.pdf`, and returns the resulting path string.
class FlutterNativeHtmlToPdfWeb {
  /// Default A4 width in PDF points (72 pt = 1 inch).
  static const double defaultPageWidthPoints = 595.2;

  /// Default A4 height in PDF points (72 pt = 1 inch).
  static const double defaultPageHeightPoints = 841.8;

  /// 1x1 transparent PNG used as a safe fallback for cross-origin images that
  /// cannot be read into a canvas due to CORS restrictions.
  static const String _transparentPixelDataUri =
      'data:image/png;base64,'
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

  /// Registers this class as the web handler for the plugin's [MethodChannel].
  static void registerWith(Registrar registrar) {
    final channel = MethodChannel(
      'flutter_native_html_to_pdf',
      const StandardMethodCodec(),
      registrar,
    );
    final instance = FlutterNativeHtmlToPdfWeb();
    channel.setMethodCallHandler(instance.handleMethodCall);
  }

  /// Handles method calls sent over the `flutter_native_html_to_pdf` channel.
  Future<dynamic> handleMethodCall(MethodCall call) async {
    switch (call.method) {
      case 'convertHtmlToPdfBytes':
        final args = call.arguments as Map?;
        final html = args?['html'] as String?;
        if (html == null) {
          throw PlatformException(
            code: 'INVALID_ARGUMENTS',
            message: 'Missing required argument: html',
          );
        }
        final pageWidth =
            (args?['pageWidth'] as num?)?.toDouble() ?? defaultPageWidthPoints;
        final pageHeight =
            (args?['pageHeight'] as num?)?.toDouble() ?? defaultPageHeightPoints;

        return convertHtmlToPdfBytes(
          html: html,
          pageWidth: pageWidth,
          pageHeight: pageHeight,
        );

      case 'convertHtmlToPdf':
        final args = call.arguments as Map?;
        final html = args?['html'] as String?;
        final targetDirectory = args?['targetDirectory'] as String?;
        final targetName = args?['targetName'] as String?;
        if (html == null || targetDirectory == null || targetName == null) {
          throw PlatformException(
            code: 'INVALID_ARGUMENTS',
            message:
                'Missing required arguments: html, targetDirectory, targetName',
          );
        }
        final pageWidth =
            (args?['pageWidth'] as num?)?.toDouble() ?? defaultPageWidthPoints;
        final pageHeight =
            (args?['pageHeight'] as num?)?.toDouble() ?? defaultPageHeightPoints;

        final bytes = await convertHtmlToPdfBytes(
          html: html,
          pageWidth: pageWidth,
          pageHeight: pageHeight,
        );
        final fileName =
            targetName.endsWith('.pdf') ? targetName : '$targetName.pdf';
        triggerBrowserDownload(bytes, fileName);
        return targetDirectory.isEmpty
            ? fileName
            : '$targetDirectory/$fileName';

      default:
        throw PlatformException(
          code: 'Unimplemented',
          details:
              "flutter_native_html_to_pdf for web doesn't implement '${call.method}'",
        );
    }
  }

  /// Converts [html] to multi-page PDF bytes using the browser's rendering engine.
  Future<Uint8List> convertHtmlToPdfBytes({
    required String html,
    double pageWidth = defaultPageWidthPoints,
    double pageHeight = defaultPageHeightPoints,
  }) async {
    final safeWidth = pageWidth > 0 ? pageWidth : defaultPageWidthPoints;
    final safeHeight = pageHeight > 0 ? pageHeight : defaultPageHeightPoints;

    // PDF points → CSS px: px = pt * (96 / 72)
    final cssWidth = math.max(1, (safeWidth * 96.0 / 72.0).round());
    final cssPageHeight = math.max(1.0, safeHeight * 96.0 / 72.0);

    final iframe =
        web.document.createElement('iframe') as web.HTMLIFrameElement;
    iframe.style
      ..position = 'fixed'
      ..left = '-100000px'
      ..top = '0px'
      ..width = '${cssWidth}px'
      ..height = '${cssPageHeight.floor()}px'
      ..border = '0'
      ..visibility = 'hidden'
      ..pointerEvents = 'none';

    final loadCompleter = Completer<void>();
    void onLoad(web.Event _) {
      if (!loadCompleter.isCompleted) {
        loadCompleter.complete();
      }
    }

    iframe.addEventListener('load', onLoad.toJS);

    try {
      final hostBody = web.document.body;
      if (hostBody == null) {
        throw PlatformException(
          code: 'DOM_ERROR',
          message: 'Document body is not available.',
        );
      }

      iframe.srcdoc = _injectPrintColorAdjust(html).toJS;
      hostBody.appendChild(iframe);

      await loadCompleter.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () {},
      );

      final doc = iframe.contentDocument;
      final win = iframe.contentWindow;
      if (doc == null || win == null) {
        throw PlatformException(
          code: 'IFRAME_ERROR',
          message: 'Unable to access hidden iframe document.',
        );
      }

      // Wait for fonts and images inside the iframe to settle.
      await _waitForResources(doc);

      // Measure full rendered document height and expand iframe so layout is complete.
      final minPageHeightPx = math.max(1, cssPageHeight.floor());
      final measuredHeight = _measureContentHeight(doc, minPageHeightPx);
      iframe.style.height = '${measuredHeight}px';
      await _nextAnimationFrame(win);

      final finalHeight = _measureContentHeight(doc, minPageHeightPx);
      // Allow 1 CSS px rounding tolerance so fractional page heights (e.g. A4 = 1122.4px)
      // never spill a single-page document onto a blank second page.
      final pageCount = math.max(
        1,
        ((finalHeight - 1.0) / cssPageHeight).ceil(),
      );

      // Extract clickable <a href> link rects before modifying the DOM.
      final linksByPage = _extractLinks(doc, safeHeight);

      // Inline image sources as data URIs (or safe fallback if CORS blocks)
      // and strip <script> nodes before XML serialization for SVG foreignObject.
      await _inlineImagesForSvg(doc);
      _stripScripts(doc);

      final rootElement = doc.documentElement;
      if (rootElement == null) {
        throw PlatformException(
          code: 'DOM_ERROR',
          message: 'Rendered HTML document has no root element.',
        );
      }

      // Serialize rendered DOM as XHTML.
      final serializer = web.XMLSerializer();
      var xhtml = serializer.serializeToString(rootElement);
      if (!xhtml.contains('xmlns="http://www.w3.org/1999/xhtml"')) {
        xhtml = xhtml.replaceFirst(
          '<html',
          '<html xmlns="http://www.w3.org/1999/xhtml"',
        );
      }

      // Choose high-DPI render scale (2x = 192 DPI) clamped for safe canvas size.
      final maxPixels = 16 * 1000 * 1000;
      var scale = 2.0;
      if (cssWidth * cssPageHeight * scale * scale > maxPixels) {
        scale = math.sqrt(maxPixels / (cssWidth * cssPageHeight));
        scale = scale.clamp(1.0, 2.0);
      }
      final canvasWidth = math.max(1, (cssWidth * scale).round());
      final canvasHeight = math.max(1, (cssPageHeight * scale).round());

      final pages = <PdfPageImage>[];
      for (var pageIndex = 0; pageIndex < pageCount; pageIndex++) {
        final yOffset = pageIndex * cssPageHeight;
        final jpegBytes = await _renderPageToJpeg(
          xhtml: xhtml,
          cssWidth: cssWidth,
          cssPageHeight: cssPageHeight,
          contentHeight: finalHeight,
          yOffset: yOffset,
          canvasWidth: canvasWidth,
          canvasHeight: canvasHeight,
          scale: scale,
        );
        pages.add(
          PdfPageImage(
            jpegBytes: jpegBytes,
            pixelWidth: canvasWidth,
            pixelHeight: canvasHeight,
            links: linksByPage[pageIndex] ?? const [],
          ),
        );
      }

      return PdfDocumentBuilder.build(
        pages: pages,
        pageWidthPoints: safeWidth,
        pageHeightPoints: safeHeight,
      );
    } on PlatformException {
      rethrow;
    } catch (e) {
      throw PlatformException(
        code: 'PDF_ERROR',
        message: 'Failed to generate PDF on Web: $e',
      );
    } finally {
      iframe.remove();
    }
  }

  /// Triggers a browser file download of [bytes] as [fileName].
  void triggerBrowserDownload(Uint8List bytes, String fileName) {
    final blob = web.Blob(
      [bytes.toJS].toJS,
      web.BlobPropertyBag(type: 'application/pdf'),
    );
    final url = web.URL.createObjectURL(blob);
    final anchor =
        web.document.createElement('a') as web.HTMLAnchorElement
          ..href = url
          ..download = fileName
          ..style.display = 'none';
    web.document.body?.appendChild(anchor);
    anchor.click();
    anchor.remove();
    Future<void>.delayed(const Duration(seconds: 5), () {
      web.URL.revokeObjectURL(url);
    });
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  static String _injectPrintColorAdjust(String html) {
    const style =
        '<style>* { -webkit-print-color-adjust: exact !important; '
        'print-color-adjust: exact !important; }</style>';
    final lower = html.toLowerCase();
    final closeHead = lower.indexOf('</head>');
    if (closeHead != -1) {
      return '${html.substring(0, closeHead)}$style${html.substring(closeHead)}';
    }
    final openHead = lower.indexOf('<head>');
    if (openHead != -1) {
      final insertPos = openHead + '<head>'.length;
      return '${html.substring(0, insertPos)}$style${html.substring(insertPos)}';
    }
    return '$style$html';
  }

  static Future<void> _waitForResources(web.Document doc) async {
    try {
      await doc.fonts.ready.toDart.timeout(const Duration(seconds: 3));
    } catch (_) {
      // Ignore font loading timeout or unsupported browsers.
    }

    final imgs = doc.querySelectorAll('img');
    final futures = <Future<void>>[];
    for (var i = 0; i < imgs.length; i++) {
      final node = imgs.item(i);
      if (node == null) continue;
      final img = node as web.HTMLImageElement;
      if (img.complete) continue;
      final c = Completer<void>();
      void done(web.Event _) {
        if (!c.isCompleted) c.complete();
      }

      img.addEventListener('load', done.toJS);
      img.addEventListener('error', done.toJS);
      futures.add(
        c.future.timeout(const Duration(seconds: 5), onTimeout: () {}),
      );
    }
    if (futures.isNotEmpty) {
      await Future.wait(futures);
    }
  }

  static Future<void> _nextAnimationFrame(web.Window win) {
    final completer = Completer<void>();
    void cb(num _) {
      if (!completer.isCompleted) completer.complete();
    }

    win.requestAnimationFrame(cb.toJS);
    return completer.future.timeout(
      const Duration(milliseconds: 250),
      onTimeout: () {},
    );
  }

  static int _measureContentHeight(web.Document doc, int minHeight) {
    final bodyHeight = doc.body?.scrollHeight ?? 0;
    final docHeight = doc.documentElement?.scrollHeight ?? 0;
    return math.max(minHeight, math.max(bodyHeight, docHeight));
  }

  static Map<int, List<PdfLinkAnnotation>> _extractLinks(
    web.Document doc,
    double pageHeightPoints,
  ) {
    final result = <int, List<PdfLinkAnnotation>>{};
    const scale = 72.0 / 96.0;
    final anchors = doc.querySelectorAll('a[href]');

    for (var i = 0; i < anchors.length; i++) {
      final node = anchors.item(i);
      if (node == null) continue;
      final anchor = node as web.HTMLAnchorElement;
      final href = anchor.href;
      if (href.isEmpty || href.startsWith('javascript:')) continue;

      final rects = <web.DOMRect>[];
      final clientRects = anchor.getClientRects();
      for (var j = 0; j < clientRects.length; j++) {
        final r = clientRects.item(j);
        if (r != null && r.width > 0 && r.height > 0) {
          rects.add(r);
        }
      }
      if (rects.isEmpty) {
        final br = anchor.getBoundingClientRect();
        if (br.width > 0 && br.height > 0) {
          rects.add(br);
        }
      }

      for (final r in rects) {
        final xPdf = r.left * scale;
        final yPdf = r.top * scale;
        final wPdf = r.width * scale;
        final hPdf = r.height * scale;

        final pageIndex = math.max(0, (yPdf / pageHeightPoints).floor());
        final yOnPage = yPdf - pageIndex * pageHeightPoints;
        final clampedH = math.min(hPdf, pageHeightPoints - yOnPage);
        if (clampedH <= 0) continue;

        result.putIfAbsent(pageIndex, () => []).add(
          PdfLinkAnnotation(
            url: href,
            x: xPdf,
            y: yOnPage,
            width: wPdf,
            height: clampedH,
          ),
        );
      }
    }
    return result;
  }

  static Future<void> _inlineImagesForSvg(web.Document doc) async {
    final imgs = doc.querySelectorAll('img');
    for (var i = 0; i < imgs.length; i++) {
      final node = imgs.item(i);
      if (node == null) continue;
      final img = node as web.HTMLImageElement;
      final src = img.getAttribute('src') ?? '';
      if (src.isEmpty || src.startsWith('data:')) continue;

      String? dataUri;
      if (img.complete && img.naturalWidth > 0 && img.naturalHeight > 0) {
        dataUri = _tryImageToDataUri(img);
      }

      // If direct canvas read failed (e.g. tainted), try CORS fetch.
      dataUri ??= await _tryFetchImageAsDataUri(img.src);

      img.setAttribute('src', dataUri ?? _transparentPixelDataUri);
    }
  }

  static String? _tryImageToDataUri(web.HTMLImageElement img) {
    try {
      final canvas =
          web.document.createElement('canvas') as web.HTMLCanvasElement
            ..width = img.naturalWidth
            ..height = img.naturalHeight;
      final ctx = canvas.getContext('2d') as web.CanvasRenderingContext2D?;
      if (ctx == null) return null;
      ctx.drawImage(img, 0, 0);
      return canvas.toDataURL('image/png');
    } catch (_) {
      return null;
    }
  }

  static Future<String?> _tryFetchImageAsDataUri(String url) async {
    try {
      final response = await web.window
          .fetch(url.toJS)
          .toDart
          .timeout(const Duration(seconds: 4));
      if (!response.ok) return null;
      final blob = await response.blob().toDart;
      final buffer = await blob.arrayBuffer().toDart;
      final bytes = buffer.toDart.asUint8List();
      final mime = blob.type.isNotEmpty ? blob.type : 'image/png';
      return 'data:$mime;base64,${base64Encode(bytes)}';
    } catch (_) {
      return null;
    }
  }

  static void _stripScripts(web.Document doc) {
    final scripts = doc.querySelectorAll('script');
    for (var i = scripts.length - 1; i >= 0; i--) {
      scripts.item(i)?.parentNode?.removeChild(scripts.item(i)!);
    }
  }

  static Future<Uint8List> _renderPageToJpeg({
    required String xhtml,
    required int cssWidth,
    required double cssPageHeight,
    required int contentHeight,
    required double yOffset,
    required int canvasWidth,
    required int canvasHeight,
    required double scale,
  }) async {
    final svg =
        '<svg xmlns="http://www.w3.org/2000/svg" '
        'width="$cssWidth" height="${cssPageHeight.toStringAsFixed(2)}">'
        '<rect width="100%" height="100%" fill="#ffffff"/>'
        '<foreignObject x="0" y="${(-yOffset).toStringAsFixed(2)}" '
        'width="$cssWidth" height="$contentHeight">'
        '$xhtml'
        '</foreignObject>'
        '</svg>';

    final dataUrl =
        'data:image/svg+xml;charset=utf-8,${Uri.encodeComponent(svg)}';

    final img = web.document.createElement('img') as web.HTMLImageElement;
    final completer = Completer<void>();
    void onLoad(web.Event _) {
      if (!completer.isCompleted) completer.complete();
    }

    void onError(web.Event _) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('Failed to render HTML SVG snapshot.'));
      }
    }

    img.addEventListener('load', onLoad.toJS);
    img.addEventListener('error', onError.toJS);
    img.src = dataUrl;

    await completer.future.timeout(const Duration(seconds: 10));

    final canvas =
        web.document.createElement('canvas') as web.HTMLCanvasElement
          ..width = canvasWidth
          ..height = canvasHeight;
    final ctx = canvas.getContext('2d') as web.CanvasRenderingContext2D?;
    if (ctx == null) {
      throw StateError('Failed to acquire 2D canvas context.');
    }

    ctx.fillStyle = '#ffffff'.toJS;
    ctx.fillRect(0, 0, canvasWidth, canvasHeight);
    ctx.scale(scale, scale);
    ctx.drawImage(img, 0, 0);

    final jpegDataUrl = canvas.toDataURL('image/jpeg', 0.92.toJS);
    final commaIdx = jpegDataUrl.indexOf(',');
    if (commaIdx == -1) {
      throw StateError('Canvas produced invalid JPEG data URL.');
    }
    return base64Decode(jpegDataUrl.substring(commaIdx + 1));
  }
}
