// Integration test: runs on a real device/emulator against the native plugin.
//
// Regression test for issue #49 (Android: conversion Future hanging forever
// when the WebView was garbage collected before onPageFinished).

import 'dart:typed_data';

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
