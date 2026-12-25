// Integration test: runs on a real device/desktop/emulator against the native plugin.
//
// Verifies HTML-to-PDF conversion (bytes & file output, custom/landscape page
// sizes, clickable hyperlinks, repeated & concurrent conversions).

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_native_html_to_pdf/flutter_native_html_to_pdf.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final converter = HtmlToPdfConverter();

  String html(int i) =>
      '<html><body><h1>Doc $i</h1>${List.generate(200, (j) => '<p>Line $j of document $i</p>').join()}</body></html>';

  bool isPdf(Uint8List? b) =>
      b != null &&
      b.length > 4 &&
      String.fromCharCodes(b.sublist(0, 4)) == '%PDF';

  testWidgets('converts styled HTML to PDF bytes with custom and landscape sizes',
      (tester) async {
    const styledHtml = '''
<!DOCTYPE html>
<html>
<head>
  <style>
    body { font-family: Helvetica, Arial, sans-serif; margin: 20px; }
    .banner { background-color: #1d70b7; color: #ffffff; padding: 16px; border-radius: 8px; }
  </style>
</head>
<body>
  <div class="banner"><h1>Cross-Platform PDF</h1></div>
  <p>Visit <a href="https://flutter.dev">Flutter</a>.</p>
</body>
</html>
''';

    final portraitBytes = await converter
        .convertHtmlToPdfBytes(html: styledHtml, pageSize: PdfPageSize.a4)
        .timeout(const Duration(seconds: 30));
    expect(isPdf(portraitBytes), isTrue);
    expect(portraitBytes.length, greaterThan(500));
    final portraitText = latin1.decode(portraitBytes);
    expect(portraitText, contains('https://flutter.dev'));
    final portraitBox =
        RegExp(r'/MediaBox\s*\[\s*0\s+0\s+([\d.]+)\s+([\d.]+)\s*\]')
            .firstMatch(portraitText);
    expect(portraitBox, isNotNull);
    expect(double.parse(portraitBox!.group(1)!), closeTo(595.2, 2.0));
    expect(double.parse(portraitBox.group(2)!), closeTo(841.8, 2.0));

    final landscapeBytes = await converter
        .convertHtmlToPdfBytes(
          html: styledHtml,
          pageSize: PdfPageSize.letter.landscape,
        )
        .timeout(const Duration(seconds: 30));
    expect(isPdf(landscapeBytes), isTrue);
    expect(landscapeBytes.length, greaterThan(500));
    final landscapeText = latin1.decode(landscapeBytes);
    final landscapeBox =
        RegExp(r'/MediaBox\s*\[\s*0\s+0\s+([\d.]+)\s+([\d.]+)\s*\]')
            .firstMatch(landscapeText);
    expect(landscapeBox, isNotNull);
    expect(double.parse(landscapeBox!.group(1)!), closeTo(792.0, 2.0));
    expect(double.parse(landscapeBox.group(2)!), closeTo(612.0, 2.0));
  });

  testWidgets('convertHtmlToPdf saves valid PDF file to disk', (tester) async {
    if (kIsWeb) return;

    final tempDir = Directory.systemTemp.createTempSync('pdf_int_test_');
    try {
      final file = await converter
          .convertHtmlToPdf(
            html: '<html><body><h1>File Output Test</h1><p>Saved to disk.</p></body></html>',
            targetDirectory: tempDir.path,
            targetName: 'integration_sample',
            pageSize: PdfPageSize.letter,
          )
          .timeout(const Duration(seconds: 30));

      expect(file.existsSync(), isTrue);
      expect(file.path, endsWith('integration_sample.pdf'));
      final bytes = await file.readAsBytes();
      expect(isPdf(bytes), isTrue);
      expect(bytes.length, greaterThan(500));
      final rawText = latin1.decode(bytes);
      expect(rawText, contains('%%EOF'));
    } finally {
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('repeated conversions always complete (issue #49)',
      (tester) async {
    const iterations = 60;
    final garbage = <List<int>>[];
    for (var i = 0; i < iterations; i++) {
      // Create memory pressure to encourage GC between page load and callback.
      garbage.add(List<int>.filled(500000, i));
      if (garbage.length > 20) garbage.removeAt(0);

      final bytes = await converter
          .convertHtmlToPdfBytes(html: html(i))
          .timeout(const Duration(seconds: 30),
              onTimeout: () => throw StateError('Conversion $i hung'));
      expect(isPdf(bytes), isTrue, reason: 'iteration $i');
    }
  });

  testWidgets('concurrent conversions all complete', (tester) async {
    final results = await Future.wait(List.generate(
      10,
      (i) => converter
          .convertHtmlToPdfBytes(html: html(i))
          .timeout(const Duration(seconds: 60)),
    ));
    for (final r in results) {
      expect(isPdf(r), isTrue);
    }
  });
}
