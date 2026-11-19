import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:storypals/data/models/book_models.dart';
import 'package:storypals/services/ai_service.dart';

/// Builds and shares/prints an 8×8" square picture-book PDF.
class PdfService {
  /// 8 inches × 72 pt/inch = 576 pt square page.
  static const pageFormat = PdfPageFormat(
    8 * PdfPageFormat.inch,
    8 * PdfPageFormat.inch,
  );

  /// Verifies that every page and character in [book] has an explicit privacy
  /// and safety pass for its exact text before PDF export or sharing.
  static Future<String?> verifyBookSafety(
    Book book, {
    AiService? aiService,
  }) async {
    final localCoach = LocalCoach();
    final nicknames = book.authors.map((a) => a.nickname).toList();

    final metaCheck = localCoach.moderate('${book.title}. ${book.storyIdea}');
    if (!metaCheck.allowed) return metaCheck.reason;

    for (final c in book.characters) {
      final check = localCoach.moderate(c.moderationInput);
      if (!check.allowed) return check.reason;
      if (aiService != null && !c.hasVerifiedModeration) {
        final remote = await aiService.moderate(
          c.moderationInput,
          book.ageBand,
          bookId: book.id,
          subjectType: 'character',
          subjectId: c.id,
          nicknames: nicknames,
        );
        if (!remote.allowed) return remote.reason;
      }
    }

    for (var i = 0; i < book.pages.length; i++) {
      final p = book.pages[i];
      if (!p.hasText) continue;
      final check = localCoach.moderate(p.text);
      if (!check.allowed) return check.reason;
      if (aiService != null && !p.hasVerifiedModeration) {
        final remote = await aiService.moderate(
          p.text,
          book.ageBand,
          bookId: book.id,
          subjectType: 'page',
          subjectId: p.id,
          nicknames: nicknames,
        );
        if (!remote.allowed) return remote.reason;
      }
    }
    return null;
  }

  static Future<Uint8List> buildBookPdf(
    Book book, {
    AiService? aiService,
  }) async {
    final safetyErr = await verifyBookSafety(book, aiService: aiService);
    if (safetyErr != null) {
      throw StateError(safetyErr);
    }

    final doc = pw.Document(
      title: book.title,
      author: book.byline,
      creator: 'StoryPals',
    );

    final coverImg = await _loadImage(
      book.coverImageRef,
      imagePath: book.coverImagePath,
      bookId: book.id,
      aiService: aiService,
    );
    final pageImages = <String, pw.MemoryImage?>{};
    for (final p in book.pages) {
      pageImages[p.id] = await _loadImage(
        p.imageRef,
        imagePath: p.imagePath,
        bookId: book.id,
        aiService: aiService,
      );
    }

    // 1. Cover page
    doc.addPage(
      pw.Page(
        pageFormat: pageFormat,
        margin: const pw.EdgeInsets.all(42),
        build: (_) => pw.Column(
          mainAxisAlignment: pw.MainAxisAlignment.center,
          crossAxisAlignment: pw.CrossAxisAlignment.center,
          children: [
            if (coverImg != null)
              pw.Container(
                width: 340,
                height: 340,
                decoration: pw.BoxDecoration(
                  borderRadius: pw.BorderRadius.circular(18),
                  image: pw.DecorationImage(
                    image: coverImg,
                    fit: pw.BoxFit.cover,
                  ),
                ),
              ),
            pw.SizedBox(height: 24),
            pw.Text(
              book.title,
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(
                fontSize: 30,
                fontWeight: pw.FontWeight.bold,
                color: PdfColor.fromInt(0xFF2B2350),
              ),
            ),
            pw.SizedBox(height: 8),
            pw.Text(
              'Written by ${book.byline}',
              style: pw.TextStyle(
                fontSize: 16,
                color: PdfColor.fromInt(0xFF6E6890),
              ),
            ),
            pw.SizedBox(height: 6),
            pw.Text(
              '100% Kid-Authored on StoryPals',
              style: pw.TextStyle(
                fontSize: 11,
                color: PdfColor.fromInt(0xFF6C4CE0),
              ),
            ),
          ],
        ),
      ),
    );

    // 2. Story pages
    for (var i = 0; i < book.pages.length; i++) {
      final page = book.pages[i];
      final img = pageImages[page.id];
      final author = book.authorById(page.authorChildId)?.nickname ?? '';

      doc.addPage(
        pw.Page(
          pageFormat: pageFormat,
          margin: const pw.EdgeInsets.all(40),
          build: (_) => pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: [
              if (img != null)
                pw.Container(
                  width: 320,
                  height: 320,
                  decoration: pw.BoxDecoration(
                    borderRadius: pw.BorderRadius.circular(16),
                    image: pw.DecorationImage(
                      image: img,
                      fit: pw.BoxFit.cover,
                    ),
                  ),
                )
              else
                pw.Container(
                  width: 320,
                  height: 320,
                  alignment: pw.Alignment.center,
                  decoration: pw.BoxDecoration(
                    color: PdfColor.fromInt(0xFFF7EBD9),
                    borderRadius: pw.BorderRadius.circular(16),
                  ),
                  child: pw.Text(book.artStyle.name),
                ),
              pw.SizedBox(height: 22),
              pw.Expanded(
                child: pw.Center(
                  child: pw.Text(
                    page.text.isEmpty ? ' ' : page.text,
                    textAlign: pw.TextAlign.center,
                    style: pw.TextStyle(
                      fontSize: 16,
                      lineSpacing: 5,
                      color: PdfColor.fromInt(0xFF2B2350),
                    ),
                  ),
                ),
              ),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text(
                    page.isAlternateEnding
                        ? 'Alternate Ending by $author'
                        : (book.isCollaborative ? 'Written by $author' : ''),
                    style: pw.TextStyle(
                      fontSize: 10,
                      color: PdfColor.fromInt(0xFF6E6890),
                    ),
                  ),
                  pw.Text(
                    'Page ${i + 1}',
                    style: pw.TextStyle(
                      fontSize: 10,
                      color: PdfColor.fromInt(0xFF6E6890),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    return doc.save();
  }

  static Future<String?> shareOrPrint(
    Book book, {
    AiService? aiService,
  }) async {
    final safetyErr = await verifyBookSafety(book, aiService: aiService);
    if (safetyErr != null) return safetyErr;
    final bytes = await buildBookPdf(book, aiService: aiService);
    await Printing.layoutPdf(
      name: '${book.title}.pdf',
      format: pageFormat,
      onLayout: (_) async => bytes,
    );
    return null;
  }

  static Future<pw.MemoryImage?> _loadImage(
    String? ref, {
    String? imagePath,
    String? bookId,
    AiService? aiService,
  }) async {
    try {
      if (ref != null && ref.startsWith('asset:')) {
        final data = await rootBundle.load(ref.substring(6));
        return pw.MemoryImage(data.buffer.asUint8List());
      }

      var candidateUrl = ref;
      if ((candidateUrl == null ||
              candidateUrl.isEmpty ||
              AiService.isSignedUrlExpired(candidateUrl)) &&
          imagePath != null &&
          imagePath.isNotEmpty &&
          aiService != null) {
        candidateUrl = await aiService.resolveImageUrl(
          bookId: bookId,
          imagePath: imagePath,
          imageRef: ref,
          forceRefresh: true,
        );
      }

      if (candidateUrl != null && candidateUrl.isNotEmpty) {
        final res = await http.get(Uri.parse(candidateUrl));
        if (res.statusCode == 200) {
          return pw.MemoryImage(res.bodyBytes);
        }
      }

      // If the cached signed URL failed (e.g. expired), mint a fresh one from `imagePath`.
      if (imagePath != null && imagePath.isNotEmpty && aiService != null) {
        final freshUrl = await aiService.resolveImageUrl(
          bookId: bookId,
          imagePath: imagePath,
          imageRef: ref,
          forceRefresh: true,
        );
        if (freshUrl != null &&
            freshUrl.isNotEmpty &&
            freshUrl != candidateUrl) {
          final res = await http.get(Uri.parse(freshUrl));
          if (res.statusCode == 200) {
            return pw.MemoryImage(res.bodyBytes);
          }
        }
      }
    } catch (_) {
      // Ignore missing/offline image during PDF export.
    }
    return null;
  }
}
