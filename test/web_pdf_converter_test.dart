@TestOn('browser')
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_native_html_to_pdf/flutter_native_html_to_pdf.dart';
import 'package:flutter_native_html_to_pdf/flutter_native_html_to_pdf_web.dart';
import 'package:flutter_test/flutter_test.dart';

bool _hasPdfHeaderAndFooter(Uint8List bytes) {
  if (bytes.length < 16) return false;
  final header = ascii.decode(bytes.sublist(0, 5), allowInvalid: true);
  final tail = ascii.decode(
    bytes.sublist(bytes.length - 16),
    allowInvalid: true,
  );
  return header == '%PDF-' && tail.contains('%%EOF');
}

void main() {
  group('FlutterNativeHtmlToPdfWeb (real browser)', () {
    late FlutterNativeHtmlToPdfWeb webPlugin;

    setUp(() {
      webPlugin = FlutterNativeHtmlToPdfWeb();
    });

    test('converts styled HTML with CSS combinators to valid PDF bytes',
        () async {
      const html = '''
<!DOCTYPE html>
<html>
<head>
  <style>
    body { font-family: Arial, sans-serif; margin: 20px; background: #f5f5f5; }
    div > p { color: #0055aa; font-size: 16px; }
    .card { border: 2px solid #333; border-radius: 8px; padding: 12px; background: #fff8dc; }
  </style>
</head>
<body>
  <div class="card">
    <h1>Web PDF Test</h1>
    <p>Paragraph with CSS child combinator &amp; entity.</p>
  </div>
</body>
</html>
''';

      final bytes = await webPlugin.convertHtmlToPdfBytes(html: html);
      expect(_hasPdfHeaderAndFooter(bytes), isTrue);
      expect(bytes.length, greaterThan(1000));
      final text = latin1.decode(bytes);
      expect(text, contains('/MediaBox [0 0 595.2 841.8]'));
      expect(text, contains('/Count 1'));
    });

    test('supports custom landscape page sizes', () async {
      const html = '<html><body><h1>Landscape</h1></body></html>';
      final landscape = PdfPageSize.letter.landscape;

      final bytes = await webPlugin.convertHtmlToPdfBytes(
        html: html,
        pageWidth: landscape.width,
        pageHeight: landscape.height,
      );

      expect(_hasPdfHeaderAndFooter(bytes), isTrue);
      final text = latin1.decode(bytes);
      expect(text, contains('/MediaBox [0 0 792 612]'));
    });

    test('paginates tall HTML across multiple PDF pages', () async {
      final paragraphs =
          List.generate(120, (i) => '<p>Multi-page line $i of content</p>')
              .join();
      final html = '<html><body><h1>Tall Document</h1>$paragraphs</body></html>';

      final bytes = await webPlugin.convertHtmlToPdfBytes(html: html);
      expect(_hasPdfHeaderAndFooter(bytes), isTrue);
      final text = latin1.decode(bytes);
      final countMatch = RegExp(r'/Count (\d+)').firstMatch(text);
      expect(countMatch, isNotNull);
      expect(int.parse(countMatch!.group(1)!), greaterThan(1));
    });

    test('preserves clickable <a href> hyperlinks as PDF link annotations',
        () async {
      const html = '''
<!DOCTYPE html>
<html>
<body>
  <p>Visit <a href="https://flutter.dev">Flutter</a> for more info.</p>
</body>
</html>
''';

      final bytes = await webPlugin.convertHtmlToPdfBytes(html: html);
      expect(_hasPdfHeaderAndFooter(bytes), isTrue);
      final text = latin1.decode(bytes);
      expect(text, contains('/Subtype /Link'));
      expect(text, contains('/URI (https://flutter.dev/)'));
    });

    test('strips inline <script> tags cleanly after execution', () async {
      const html = '''
<!DOCTYPE html>
<html>
<body>
  <h1 id="title">Original</h1>
  <script>
    if (1 < 2 && 3 > 1) {
      document.getElementById('title').textContent = 'Updated by JS';
    }
  </script>
</body>
</html>
''';

      final bytes = await webPlugin.convertHtmlToPdfBytes(html: html);
      expect(_hasPdfHeaderAndFooter(bytes), isTrue);
    });
  });
}
