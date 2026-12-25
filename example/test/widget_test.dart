import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_native_html_to_pdf_example/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('flutter_native_html_to_pdf');
  final fakePdfBytes = Uint8List.fromList('%PDF-1.4 sample bytes'.codeUnits);

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      if (call.method == 'convertHtmlToPdfBytes') {
        return fakePdfBytes;
      }
      if (call.method == 'convertHtmlToPdf') {
        final args = call.arguments as Map;
        return '${args['targetDirectory']}/${args['targetName']}.pdf';
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets('renders controls and generates PDF bytes via plugin channel',
      (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());

    expect(find.text('Flutter Native Html to PDF'), findsOneWidget);
    expect(find.text('Select Page Size:'), findsOneWidget);
    expect(find.text('Generate PDF Bytes'), findsOneWidget);

    await tester.tap(find.text('Generate PDF Bytes'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('PDF Bytes: ${fakePdfBytes.length} bytes ready (A4)'),
      findsOneWidget,
    );
  });

  testWidgets('switches to custom page size inputs cleanly',
      (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());

    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Custom Size...').last);
    await tester.pumpAndSettle();

    expect(find.text('Enter custom dimensions:'), findsOneWidget);
    expect(find.text('Width'), findsOneWidget);
    expect(find.text('Height'), findsOneWidget);
  });
}
