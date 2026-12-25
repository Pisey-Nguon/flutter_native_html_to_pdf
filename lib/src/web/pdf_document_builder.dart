import 'dart:convert';
import 'dart:typed_data';

/// A clickable hyperlink annotation on a PDF page.
///
/// Coordinates are in PDF points (72 pt = 1 inch) with a top-left page origin
/// (matching CSS / UIKit coordinates). They are flipped to PDF's bottom-left
/// coordinate space when written into the PDF document.
class PdfLinkAnnotation {
  final String url;
  final double x;
  final double y;
  final double width;
  final double height;

  const PdfLinkAnnotation({
    required this.url,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });
}

/// A single rasterized page image (JPEG) plus any hyperlink annotations on it.
class PdfPageImage {
  final Uint8List jpegBytes;
  final int pixelWidth;
  final int pixelHeight;
  final List<PdfLinkAnnotation> links;

  const PdfPageImage({
    required this.jpegBytes,
    required this.pixelWidth,
    required this.pixelHeight,
    this.links = const [],
  });
}

/// Builds a spec-compliant multi-page PDF 1.4 binary from per-page JPEG images
/// and optional URI link annotations without any external dependencies.
class PdfDocumentBuilder {
  /// Encodes [pages] into a valid PDF 1.4 document with MediaBox dimensions
  /// `[0, 0, pageWidthPoints, pageHeightPoints]`.
  static Uint8List build({
    required List<PdfPageImage> pages,
    required double pageWidthPoints,
    required double pageHeightPoints,
  }) {
    if (pages.isEmpty) {
      throw ArgumentError.value(pages, 'pages', 'Must contain at least one page.');
    }
    if (pageWidthPoints <= 0 || pageHeightPoints <= 0) {
      throw ArgumentError('Page dimensions must be positive.');
    }

    final widthStr = _fmt(pageWidthPoints);
    final heightStr = _fmt(pageHeightPoints);

    // Pre-assign indirect object IDs:
    //   1 = Catalog
    //   2 = Pages
    //   For each page: image XObject, content stream, link annots..., page object.
    final objects = <int, Uint8List>{};
    final pageIds = <int>[];
    var nextId = 3;

    for (final page in pages) {
      final imageId = nextId++;
      final contentId = nextId++;
      final annotIds = <int>[];

      for (final link in page.links) {
        if (link.width <= 0 || link.height <= 0 || link.url.isEmpty) {
          continue;
        }
        final annotId = nextId++;
        annotIds.add(annotId);

        final x1 = link.x.clamp(0.0, pageWidthPoints);
        final x2 = (link.x + link.width).clamp(0.0, pageWidthPoints);
        final yBottom =
            (pageHeightPoints - (link.y + link.height)).clamp(0.0, pageHeightPoints);
        final yTop = (pageHeightPoints - link.y).clamp(0.0, pageHeightPoints);

        final escapedUrl = _escapePdfString(link.url);
        objects[annotId] = _ascii(
          '<< /Type /Annot /Subtype /Link '
          '/Rect [${_fmt(x1)} ${_fmt(yBottom)} ${_fmt(x2)} ${_fmt(yTop)}] '
          '/Border [0 0 0] '
          '/A << /S /URI /URI ($escapedUrl) >> >>',
        );
      }

      final pageId = nextId++;
      pageIds.add(pageId);

      // Image XObject (DCTDecode = raw JPEG stream).
      final imgHeader = _ascii(
        '<< /Type /XObject /Subtype /Image '
        '/Width ${page.pixelWidth} /Height ${page.pixelHeight} '
        '/ColorSpace /DeviceRGB /BitsPerComponent 8 '
        '/Filter /DCTDecode /Length ${page.jpegBytes.length} >>\nstream\n',
      );
      final imgFooter = _ascii('\nendstream');
      final imgBuf = BytesBuilder(copy: false)
        ..add(imgHeader)
        ..add(page.jpegBytes)
        ..add(imgFooter);
      objects[imageId] = imgBuf.toBytes();

      // Content stream drawing the JPEG across the full page MediaBox.
      final drawCmd = 'q $widthStr 0 0 $heightStr 0 0 cm /Im0 Do Q\n';
      final drawBytes = _ascii(drawCmd);
      objects[contentId] = _ascii(
        '<< /Length ${drawBytes.length} >>\nstream\n$drawCmd'
        'endstream',
      );

      // Page object.
      final annotsEntry = annotIds.isEmpty
          ? ''
          : ' /Annots [${annotIds.map((id) => '$id 0 R').join(' ')}]';
      objects[pageId] = _ascii(
        '<< /Type /Page /Parent 2 0 R '
        '/MediaBox [0 0 $widthStr $heightStr] '
        '/Resources << /XObject << /Im0 $imageId 0 R >> >> '
        '/Contents $contentId 0 R$annotsEntry >>',
      );
    }

    objects[1] = _ascii('<< /Type /Catalog /Pages 2 0 R >>');
    objects[2] = _ascii(
      '<< /Type /Pages /Kids [${pageIds.map((id) => '$id 0 R').join(' ')}] '
      '/Count ${pageIds.length} >>',
    );

    final totalObjects = nextId - 1;
    final offsets = List<int>.filled(totalObjects + 1, 0);
    final out = BytesBuilder(copy: false);

    // PDF 1.4 header + binary marker comment.
    out.add(Uint8List.fromList([
      0x25, 0x50, 0x44, 0x46, 0x2D, 0x31, 0x2E, 0x34, 0x0A, // %PDF-1.4\n
      0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A, // binary comment\n
    ]));

    for (var id = 1; id <= totalObjects; id++) {
      offsets[id] = out.length;
      out.add(_ascii('$id 0 obj\n'));
      out.add(objects[id]!);
      out.add(_ascii('\nendobj\n'));
    }

    final xrefOffset = out.length;
    final xref = StringBuffer()
      ..writeln('xref')
      ..writeln('0 ${totalObjects + 1}')
      ..write('0000000000 65535 f \n');
    for (var id = 1; id <= totalObjects; id++) {
      xref.write('${offsets[id].toString().padLeft(10, '0')} 00000 n \n');
    }
    xref
      ..writeln('trailer')
      ..writeln('<< /Size ${totalObjects + 1} /Root 1 0 R >>')
      ..writeln('startxref')
      ..writeln(xrefOffset)
      ..writeln('%%EOF');

    out.add(_ascii(xref.toString()));
    return out.toBytes();
  }

  static Uint8List _ascii(String s) => Uint8List.fromList(ascii.encode(s));

  static String _fmt(double value) {
    final fixed = value.toStringAsFixed(2);
    if (fixed.endsWith('.00')) {
      return fixed.substring(0, fixed.length - 3);
    }
    if (fixed.endsWith('0')) {
      return fixed.substring(0, fixed.length - 1);
    }
    return fixed;
  }

  static String _escapePdfString(String input) {
    final sb = StringBuffer();
    for (final unit in utf8.encode(input)) {
      if (unit == 0x5C) {
        sb.write(r'\\');
      } else if (unit == 0x28) {
        sb.write(r'\(');
      } else if (unit == 0x29) {
        sb.write(r'\)');
      } else if (unit < 0x20 || unit > 0x7E) {
        sb.write('\\${unit.toRadixString(8).padLeft(3, '0')}');
      } else {
        sb.writeCharCode(unit);
      }
    }
    return sb.toString();
  }
}
