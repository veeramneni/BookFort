import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/services/ai_service.dart';
import 'package:bookfort/services/pdf_system_font_stub.dart'
    if (dart.library.io) 'package:bookfort/services/pdf_system_font_io.dart';

/// Thrown when one or more illustrations exist on a book but could not be
/// downloaded (even after refreshing signed URLs), preventing silent export
/// of an incomplete PDF.
class PdfArtworkLoadException implements Exception {
  const PdfArtworkLoadException(this.missingLabels);
  final List<String> missingLabels;

  String get userMessage {
    final joined = missingLabels.take(3).join(', ');
    final more = missingLabels.length > 3
        ? ' (+${missingLabels.length - 3} more)'
        : '';
    return 'Could not download artwork for $joined$more. '
        'Check your connection and try exporting the PDF again.';
  }

  @override
  String toString() => userMessage;
}

/// Thrown when a book contains non-Latin or symbol characters whose required
/// fallback font could not be loaded (for example when offline), preventing
/// silent export of a PDF with missing-glyph boxes.
class PdfFontLoadException implements Exception {
  const PdfFontLoadException(
    this.missingScripts, {
    this.unsupportedRunes = const [],
  });

  final List<String> missingScripts;
  final List<int> unsupportedRunes;

  static String _labelForScript(String script) => switch (script) {
    'jp' => 'Japanese',
    'sc' => 'Chinese',
    'kr' => 'Korean',
    'arabic' => 'Arabic',
    'hebrew' => 'Hebrew',
    'devanagari' => 'Devanagari',
    'thai' => 'Thai',
    'emoji' => 'emoji',
    _ => 'international',
  };

  String get userMessage {
    final labels = missingScripts.map(_labelForScript).toSet().toList();
    final desc = labels.isEmpty ? 'international' : labels.join(', ');
    return 'Could not load the font needed for $desc text. '
        'Check your internet connection and try exporting the PDF again.';
  }

  @override
  String toString() => userMessage;
}

/// Builds and shares/prints an 8×8" square picture-book PDF.
class PdfService {
  /// 8 inches × 72 pt/inch = 576 pt square page.
  static const pageFormat = PdfPageFormat(
    8 * PdfPageFormat.inch,
    8 * PdfPageFormat.inch,
  );

  static pw.Font? _cachedBaseFont;
  static pw.Font? _cachedBoldFont;
  static final Map<String, pw.Font> _fallbackFontCache = {};
  static final Expando<Map<int, int>> _ttfRuneMapCache = Expando<Map<int, int>>(
    'pdfTtfRuneMap',
  );

  /// Optional test hook to override the entire fallback font resolution step.
  @visibleForTesting
  static Future<pw.Font?> Function(String script)? fallbackFontLoaderForTest;

  /// Optional test hook to override only the remote Google Fonts download step
  /// so tests can simulate `PdfGoogleFonts` returning `Font.helvetica()` on
  /// download failure while still exercising local system-font fallback.
  @visibleForTesting
  static Future<pw.Font?> Function(String script)? remoteFontLoaderForTest;

  /// Optional test hook to override only the local OS system-font fallback step.
  @visibleForTesting
  static Future<pw.Font?> Function(String script)? localSystemFontLoaderForTest;

  /// Clears cached fallback fonts between tests.
  @visibleForTesting
  static void clearFallbackFontCacheForTest() => _fallbackFontCache.clear();

  /// Optional test hook to observe or mock PDF presentation in widget tests.
  @visibleForTesting
  static Future<void> Function(String name, Uint8List bytes)?
  presentPdfOverrideForTest;

  static bool _isIgnorableWhitespaceOrControl(int rune) {
    if (rune <= 0x20 || (rune >= 0x7F && rune <= 0x9F)) return true;
    if (rune == 0x00A0 ||
        rune == 0x200B ||
        rune == 0x200C ||
        rune == 0x200D ||
        rune == 0x202F ||
        rune == 0x205F ||
        rune == 0x3000 ||
        rune == 0xFEFF) {
      return true;
    }
    if (rune >= 0x2000 && rune <= 0x200F) return true;
    if (rune >= 0x2028 && rune <= 0x202E) return true;
    if (rune >= 0xFE00 && rune <= 0xFE0F) return true;
    return false;
  }

  static bool _fontSupportsRune(pw.Font font, int rune) {
    if (font is pw.TtfFont) {
      var cmap = _ttfRuneMapCache[font];
      if (cmap == null) {
        try {
          cmap = TtfParser(font.data).charToGlyphIndexMap;
        } catch (_) {
          cmap = const <int, int>{};
        }
        _ttfRuneMapCache[font] = cmap;
      }
      return cmap.containsKey(rune);
    }
    // Built-in Type1 fonts (e.g. Helvetica) only support basic Latin-1 (0x00..0xFF).
    return rune >= 0x00 && rune <= 0xFF;
  }

  /// Returns all unique printable runes in [text] that are NOT covered by any
  /// font in [fonts]. A non-empty list means the PDF would render tofu boxes.
  @visibleForTesting
  static List<int> findUnsupportedRunes(String text, List<pw.Font> fonts) {
    final missing = <int>{};
    for (final rune in text.runes) {
      if (_isIgnorableWhitespaceOrControl(rune)) continue;
      final supported = fonts.any((f) => _fontSupportsRune(f, rune));
      if (!supported) {
        missing.add(rune);
      }
    }
    return missing.toList();
  }

  /// Detects which non-Latin/Unicode fallback font scripts are needed to render
  /// all text in [text] without missing-glyph boxes.
  @visibleForTesting
  static Set<String> detectRequiredFallbackScripts(String text) {
    final scripts = <String>{};
    var hasJapaneseKana = false;
    var hasCjkIdeograph = false;

    for (final rune in text.runes) {
      if ((rune >= 0x3040 && rune <= 0x30FF) ||
          (rune >= 0x31F0 && rune <= 0x31FF)) {
        hasJapaneseKana = true;
      } else if ((rune >= 0x3000 && rune <= 0x303F) ||
          (rune >= 0x3400 && rune <= 0x4DBF) ||
          (rune >= 0x4E00 && rune <= 0x9FFF) ||
          (rune >= 0xF900 && rune <= 0xFAFF) ||
          (rune >= 0xFF00 && rune <= 0xFFEF)) {
        hasCjkIdeograph = true;
      } else if ((rune >= 0x1100 && rune <= 0x11FF) ||
          (rune >= 0x3130 && rune <= 0x318F) ||
          (rune >= 0xAC00 && rune <= 0xD7AF)) {
        scripts.add('kr');
      } else if ((rune >= 0x0600 && rune <= 0x06FF) ||
          (rune >= 0x0750 && rune <= 0x077F) ||
          (rune >= 0x08A0 && rune <= 0x08FF) ||
          (rune >= 0xFB50 && rune <= 0xFDFF) ||
          (rune >= 0xFE70 && rune <= 0xFEFF)) {
        scripts.add('arabic');
      } else if (rune >= 0x0590 && rune <= 0x05FF) {
        scripts.add('hebrew');
      } else if (rune >= 0x0900 && rune <= 0x097F) {
        scripts.add('devanagari');
      } else if (rune >= 0x0E00 && rune <= 0x0E7F) {
        scripts.add('thai');
      } else if ((rune >= 0x2600 && rune <= 0x27BF) || rune >= 0x1F000) {
        scripts.add('emoji');
      } else if (rune > 0x024F) {
        scripts.add('noto');
      }
    }

    if (hasJapaneseKana) {
      scripts.add('jp');
    } else if (hasCjkIdeograph) {
      scripts.add('sc');
      scripts.add('jp');
    }

    return scripts;
  }

  static Future<pw.Font?> _loadBundledFont(String assetPath) async {
    try {
      final data = await rootBundle.load(assetPath);
      return pw.Font.ttf(data);
    } catch (_) {
      return null;
    }
  }

  static Future<pw.Font?> _loadFallbackScriptFont(String script) async {
    final override = fallbackFontLoaderForTest;
    if (override != null) {
      return override(script);
    }
    final cached = _fallbackFontCache[script];
    if (cached != null) return cached;

    // 1. Try PdfGoogleFonts (cached on disk by `printing` once downloaded).
    //    NOTE: `DownloadableFont.getFont()` catches network errors internally
    //    and returns `Font.helvetica()` (a Type1Font, NOT a TtfFont) without
    //    throwing. Only accept a real `pw.TtfFont` here so failed downloads
    //    always fall through to the local OS system-font fallback.
    try {
      final pw.Font? remoteFont;
      final remoteOverride = remoteFontLoaderForTest;
      if (remoteOverride != null) {
        remoteFont = await remoteOverride(script);
      } else {
        final Future<pw.Font> loader = switch (script) {
          'jp' => PdfGoogleFonts.notoSansJPRegular(),
          'sc' => PdfGoogleFonts.notoSansSCRegular(),
          'kr' => PdfGoogleFonts.notoSansKRRegular(),
          'arabic' => PdfGoogleFonts.notoSansArabicRegular(),
          'hebrew' => PdfGoogleFonts.notoSansHebrewRegular(),
          'devanagari' => PdfGoogleFonts.notoSansDevanagariRegular(),
          'thai' => PdfGoogleFonts.notoSansThaiRegular(),
          'emoji' => PdfGoogleFonts.notoEmojiRegular(),
          _ => PdfGoogleFonts.notoSansRegular(),
        };
        remoteFont = await loader.timeout(const Duration(seconds: 10));
      }
      if (remoteFont is pw.TtfFont) {
        _fallbackFontCache[script] = remoteFont;
        return remoteFont;
      }
    } catch (_) {
      // Fall through to local OS system font lookup.
    }

    // 2. Fallback to an installed local TrueType system font when offline or
    //    when Google Fonts returned Helvetica / failed to download.
    try {
      final localLoader = localSystemFontLoaderForTest;
      final localFont = localLoader != null
          ? await localLoader(script)
          : await tryLoadLocalSystemFallbackFont(script);
      if (localFont is pw.TtfFont) {
        _fallbackFontCache[script] = localFont;
        return localFont;
      }
    } catch (_) {
      // Fall through so glyph verification raises PdfFontLoadException.
    }

    return null;
  }

  static Future<pw.ThemeData> _buildPdfTheme(
    Book book, {
    List<pw.Font>? extraFallbackFonts,
    bool allowMissingFonts = false,
  }) async {
    _cachedBaseFont ??= await _loadBundledFont('assets/fonts/nunito-400.ttf');
    _cachedBoldFont ??= await _loadBundledFont('assets/fonts/nunito-700.ttf');

    final base = _cachedBaseFont ?? pw.Font.helvetica();
    final bold = _cachedBoldFont ?? pw.Font.helveticaBold();

    final buffer = StringBuffer()
      ..writeln(book.title)
      ..writeln(book.byline)
      ..writeln(book.artStyle.name);
    for (final a in book.authors) {
      buffer.writeln(a.nickname);
    }
    for (final p in book.pages) {
      buffer.writeln(p.text);
    }
    final allText = buffer.toString();

    final fallbacks = <pw.Font>[...?extraFallbackFonts];
    final uncoveredByBase = findUnsupportedRunes(allText, [base, ...fallbacks]);
    final scripts = uncoveredByBase.isEmpty
        ? const <String>{}
        : detectRequiredFallbackScripts(String.fromCharCodes(uncoveredByBase));

    for (final script in scripts) {
      final loaded = await _loadFallbackScriptFont(script);
      if (loaded != null) {
        fallbacks.add(loaded);
      }
    }

    if (!allowMissingFonts && uncoveredByBase.isNotEmpty) {
      final unsupported = findUnsupportedRunes(allText, [base, ...fallbacks]);
      if (unsupported.isNotEmpty) {
        final missingScripts = detectRequiredFallbackScripts(
          String.fromCharCodes(unsupported),
        );
        throw PdfFontLoadException(
          missingScripts.isNotEmpty ? missingScripts.toList() : scripts.toList(),
          unsupportedRunes: unsupported,
        );
      }
    }

    return pw.ThemeData.withFont(
      base: base,
      bold: bold,
      fontFallback: fallbacks,
    );
  }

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
    bool allowMissingArtwork = false,
    bool allowMissingFonts = false,
    List<pw.Font>? extraFallbackFonts,
  }) async {
    final safetyErr = await verifyBookSafety(book, aiService: aiService);
    if (safetyErr != null) {
      throw StateError(safetyErr);
    }

    final theme = await _buildPdfTheme(
      book,
      extraFallbackFonts: extraFallbackFonts,
      allowMissingFonts: allowMissingFonts,
    );

    final doc = pw.Document(
      title: book.title,
      author: book.byline,
      creator: 'BookFort',
      theme: theme,
    );

    final missingArtwork = <String>[];
    final hasCoverSource =
        (book.coverImageRef != null && book.coverImageRef!.isNotEmpty) ||
        (book.coverImagePath != null && book.coverImagePath!.isNotEmpty);
    final coverImg = await _loadImage(
      book.coverImageRef,
      imagePath: book.coverImagePath,
      bookId: book.id,
      aiService: aiService,
    );
    if (hasCoverSource && coverImg == null) {
      missingArtwork.add('Cover');
    }

    final pageImages = <String, pw.MemoryImage?>{};
    for (var i = 0; i < book.pages.length; i++) {
      final p = book.pages[i];
      final img = await _loadImage(
        p.imageRef,
        imagePath: p.imagePath,
        bookId: book.id,
        aiService: aiService,
      );
      if (p.hasImage && img == null) {
        missingArtwork.add('Page ${i + 1}');
      }
      pageImages[p.id] = img;
    }

    if (missingArtwork.isNotEmpty && !allowMissingArtwork) {
      throw PdfArtworkLoadException(missingArtwork);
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
                width: 310,
                height: 310,
                decoration: pw.BoxDecoration(
                  borderRadius: pw.BorderRadius.circular(18),
                  image: pw.DecorationImage(
                    image: coverImg,
                    fit: pw.BoxFit.cover,
                  ),
                ),
              ),
            pw.SizedBox(height: 20),
            pw.Text(
              book.title,
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(
                fontSize: book.title.length > 40 ? 24 : 30,
                fontWeight: pw.FontWeight.bold,
                color: PdfColor.fromInt(0xFF2B2350),
              ),
            ),
            pw.SizedBox(height: 8),
            pw.Text(
              'Written by ${book.byline}',
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(
                fontSize: 16,
                color: PdfColor.fromInt(0xFF6E6890),
              ),
            ),
            pw.SizedBox(height: 6),
            pw.Text(
              '100% Kid-Authored on BookFort',
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(
                fontSize: 11,
                color: PdfColor.fromInt(0xFF6C4CE0),
              ),
            ),
          ],
        ),
      ),
    );

    // 2. Story pages — each story page uses MultiPage so long text flows onto
    // continuation sheets automatically without clipping or overlapping the footer.
    for (var i = 0; i < book.pages.length; i++) {
      final page = book.pages[i];
      final img = pageImages[page.id];
      final author = book.authorById(page.authorChildId)?.nickname ?? '';
      final rawParagraphs = page.text
          .split(RegExp(r'\r?\n'))
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty)
          .toList();
      final paragraphs = rawParagraphs.isEmpty ? const [' '] : rawParagraphs;

      int? firstSheetNumber;
      doc.addPage(
        pw.MultiPage(
          pageFormat: pageFormat,
          margin: const pw.EdgeInsets.all(40),
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          footer: (ctx) {
            firstSheetNumber ??= ctx.pageNumber;
            final isContinuation = ctx.pageNumber > firstSheetNumber!;
            final pageLabel = isContinuation
                ? 'Page ${i + 1} (cont.)'
                : 'Page ${i + 1}';
            return pw.Padding(
              padding: const pw.EdgeInsets.only(top: 12),
              child: pw.Row(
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
                    pageLabel,
                    style: pw.TextStyle(
                      fontSize: 10,
                      color: PdfColor.fromInt(0xFF6E6890),
                    ),
                  ),
                ],
              ),
            );
          },
          build: (_) => [
            pw.Center(
              child: img != null
                  ? pw.Container(
                      width: 310,
                      height: 310,
                      decoration: pw.BoxDecoration(
                        borderRadius: pw.BorderRadius.circular(16),
                        image: pw.DecorationImage(
                          image: img,
                          fit: pw.BoxFit.cover,
                        ),
                      ),
                    )
                  : pw.Container(
                      width: 310,
                      height: 310,
                      alignment: pw.Alignment.center,
                      decoration: pw.BoxDecoration(
                        color: PdfColor.fromInt(0xFFF7EBD9),
                        borderRadius: pw.BorderRadius.circular(16),
                      ),
                      child: pw.Text(book.artStyle.name),
                    ),
            ),
            pw.SizedBox(height: 18),
            for (var pIdx = 0; pIdx < paragraphs.length; pIdx++) ...[
              // Use RichText directly (a SpanningWidget) so MultiPage splits
              // long paragraphs cleanly across continuation sheets instead of
              // treating the whole paragraph as an unsplittable block.
              pw.RichText(
                textAlign: pw.TextAlign.center,
                overflow: pw.TextOverflow.span,
                text: pw.TextSpan(
                  text: paragraphs[pIdx],
                  style: pw.TextStyle(
                    fontSize: 15.5,
                    lineSpacing: 4.5,
                    color: PdfColor.fromInt(0xFF2B2350),
                  ),
                ),
              ),
              if (pIdx < paragraphs.length - 1) pw.SizedBox(height: 10),
            ],
          ],
        ),
      );
    }

    return doc.save();
  }

  /// Shares or prints already-generated PDF [bytes] without rebuilding the PDF.
  static Future<String?> shareOrPrintBytes({
    required String title,
    required Uint8List bytes,
  }) async {
    try {
      final name = '$title.pdf';
      final override = presentPdfOverrideForTest;
      if (override != null) {
        await override(name, bytes);
        return null;
      }
      await Printing.layoutPdf(
        name: name,
        format: pageFormat,
        onLayout: (_) async => bytes,
      );
      return null;
    } catch (_) {
      return 'Could not share or print the PDF right now. Please try again.';
    }
  }

  static Future<String?> shareOrPrint(
    Book book, {
    AiService? aiService,
    bool allowMissingArtwork = false,
  }) async {
    try {
      final bytes = await buildBookPdf(
        book,
        aiService: aiService,
        allowMissingArtwork: allowMissingArtwork,
      );
      return await shareOrPrintBytes(title: book.title, bytes: bytes);
    } on PdfArtworkLoadException catch (e) {
      return e.userMessage;
    } on PdfFontLoadException catch (e) {
      return e.userMessage;
    } on StateError catch (e) {
      return e.message;
    } catch (_) {
      return 'Could not build the PDF right now. Please try again.';
    }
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
