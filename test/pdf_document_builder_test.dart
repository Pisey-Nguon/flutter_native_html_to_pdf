import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_native_html_to_pdf/src/web/pdf_document_builder.dart';
import 'package:flutter_test/flutter_test.dart';

/// Minimal synthetic JPEG payload (SOI + EOI) sufficient for PDF structure tests.
final Uint8List _fakeJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);

void main() {
  group('PdfDocumentBuilder', () {
    test('produces valid single-page PDF 1.4 with accurate xref offsets', () {
      final bytes = PdfDocumentBuilder.build(
        pages: [
          PdfPageImage(
            jpegBytes: _fakeJpeg,
            pixelWidth: 794,
            pixelHeight: 1122,
          ),
        ],
        pageWidthPoints: 595.2,
        pageHeightPoints: 841.8,
      );

      final text = latin1.decode(bytes);
      expect(text.startsWith('%PDF-1.4\n'), isTrue);
      expect(text.trimRight().endsWith('%%EOF'), isTrue);
      expect(text, contains('/Count 1'));
      expect(text, contains('/MediaBox [0 0 595.2 841.8]'));
      expect(text, contains('/Filter /DCTDecode'));
      expect(text, contains('/Width 794 /Height 1122'));

      // Verify startxref points directly at the "xref" marker.
      final startXrefMatch = RegExp(r'startxref\n(\d+)\n%%EOF').firstMatch(text);
      expect(startXrefMatch, isNotNull);
      final xrefOffset = int.parse(startXrefMatch!.group(1)!);
      expect(latin1.decode(bytes.sublist(xrefOffset, xrefOffset + 4)), 'xref');

      // Verify every object offset in the xref table points at "<id> 0 obj".
      final xrefSection = text.substring(xrefOffset);
      final entryMatches =
          RegExp(r'^(\d{10}) 00000 n $', multiLine: true).allMatches(xrefSection).toList();
      expect(entryMatches.length, equals(5)); // Catalog, Pages, Image, Content, Page
      for (var i = 0; i < entryMatches.length; i++) {
        final objOffset = int.parse(entryMatches[i].group(1)!);
        final prefix = latin1.decode(bytes.sublist(objOffset, objOffset + 10));
        expect(prefix.startsWith('${i + 1} 0 obj\n'), isTrue);
      }
    });

    test('supports multi-page landscape documents', () {
      final bytes = PdfDocumentBuilder.build(
        pages: [
          PdfPageImage(jpegBytes: _fakeJpeg, pixelWidth: 1122, pixelHeight: 794),
          PdfPageImage(jpegBytes: _fakeJpeg, pixelWidth: 1122, pixelHeight: 794),
          PdfPageImage(jpegBytes: _fakeJpeg, pixelWidth: 1122, pixelHeight: 794),
        ],
        pageWidthPoints: 841.8,
        pageHeightPoints: 595.2,
      );

      final text = latin1.decode(bytes);
      expect(text, contains('/Count 3'));
      expect(text, contains('/MediaBox [0 0 841.8 595.2]'));
    });

    test('writes flipped and escaped URI link annotations', () {
      final bytes = PdfDocumentBuilder.build(
        pages: [
          PdfPageImage(
            jpegBytes: _fakeJpeg,
            pixelWidth: 794,
            pixelHeight: 1122,
            links: const [
              PdfLinkAnnotation(
                url: 'https://example.com/a(b)\\c',
                x: 10,
                y: 20,
                width: 100,
                height: 15,
              ),
            ],
          ),
        ],
        pageWidthPoints: 595.2,
        pageHeightPoints: 841.8,
      );

      final text = latin1.decode(bytes);
      expect(text, contains('/Subtype /Link'));
      // y=20, height=15 on 841.8 page -> yBottom = 806.8, yTop = 821.8
      expect(text, contains('/Rect [10 806.8 110 821.8]'));
      expect(text, contains(r'/URI (https://example.com/a\(b\)\\c)'));
    });

    test('throws on empty pages or non-positive dimensions', () {
      expect(
        () => PdfDocumentBuilder.build(
          pages: const [],
          pageWidthPoints: 595.2,
          pageHeightPoints: 841.8,
        ),
        throwsArgumentError,
      );
      expect(
        () => PdfDocumentBuilder.build(
          pages: [
            PdfPageImage(jpegBytes: _fakeJpeg, pixelWidth: 10, pixelHeight: 10),
          ],
          pageWidthPoints: 0,
          pageHeightPoints: 841.8,
        ),
        throwsArgumentError,
      );
    });
  });
}
