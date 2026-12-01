import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tms_mobile/features/teacher/data/paper_pdf.dart';

// 1x1 PNG.
final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==');

void main() {
  test('several page images become one PDF', () async {
    final pdf = await imagesToPdf([_png, _png, _png]);
    expect(String.fromCharCodes(pdf.sublist(0, 5)), '%PDF-');
    final text = latin1.decode(pdf, allowInvalid: true);
    expect(RegExp(r'/Type\s*/Page\b').allMatches(text).length, 3);
  });

  test('no pages is rejected', () async {
    expect(() => imagesToPdf(<Uint8List>[]), throwsArgumentError);
  });
}
