import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// Combines several page photos (JPEG or PNG bytes) into one A4 PDF, one image
/// per page in the given order. Used so a student's multi-page paper is stored
/// as the single result sheet the API expects.
Future<Uint8List> imagesToPdf(List<Uint8List> pages) async {
  if (pages.isEmpty) {
    throw ArgumentError('At least one page is required.');
  }
  final doc = pw.Document();
  for (final bytes in pages) {
    final image = pw.MemoryImage(bytes);
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(12),
        build: (_) => pw.Center(
          child: pw.Image(image, fit: pw.BoxFit.contain),
        ),
      ),
    );
  }
  return doc.save();
}
