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

/// How a generated BookFort PDF is handed off to the OS.
enum PdfExportMode {
  /// Opens the native share/save sheet (`Printing.sharePdf`) with the exact
  /// full-color PDF file (Files, AirDrop, email, Drive, etc.).
  share,

  /// Opens the native print sheet (`Printing.layoutPdf`) with
  /// `OutputType.photo` so iOS treats the illustrated book as full-color art.
  print,
}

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

/// Keeps successfully loaded artwork across attempts to export one book.
class PdfArtworkCache {
  final _images = <(String, String), pw.MemoryImage>{};
}

/// Builds and shares/prints an 8×8" square picture-book PDF.
class PdfService {
  /// 8 inches × 72 pt/inch = 576 pt square page.
  static const pageFormat = PdfPageFormat(
    8 * PdfPageFormat.inch,
    8 * PdfPageFormat.inch,
  );

  /// Target print resolution for embedded illustrations. `package:pdf`'s
  /// `MemoryImage` only downsamples source images that exceed the pixel width
  /// needed at this DPI (`326 pt ÷ 72 × 300 ≈ 1,358 px`), never upscaling.
  static const double printDpi = 300;

  /// Shared square illustration size (in PDF points) for the cover and regular
  /// story pages so reused artwork hits the exact same `MemoryImage` XObject
  /// cache entry instead of embedding duplicate image streams.
  static const double standardIllustrationSize = 326;

  /// Maximum number of distinct remote artwork files fetched concurrently
  /// during a single PDF build.
  static const int maxArtworkConcurrency = 4;

  /// Default per-request deadline for artwork signed-URL resolution and HTTP
  /// image downloads during PDF export so a stalled network response cannot
  /// leave the non-dismissible progress dialog open indefinitely.
  static const Duration defaultArtworkDownloadTimeout = Duration(seconds: 15);

  /// Optional test override for the per-request artwork download deadline.
  @visibleForTesting
  static Duration? artworkDownloadTimeoutForTest;

  /// Effective per-request deadline for artwork fetches during PDF export.
  static Duration get artworkDownloadTimeout =>
      artworkDownloadTimeoutForTest ?? defaultArtworkDownloadTimeout;

  // BookFort brand palette mirrored from `SpColors` for on-screen parity and
  // crisp color printing (opaque colors avoid translucent ink muddying).
  static const _ink = PdfColor.fromInt(0xFF2B2350);
  static const _inkSoft = PdfColor.fromInt(0xFF6E6890);
  static const _paper = PdfColor.fromInt(0xFFFFF8EE);
  static const _card = PdfColor.fromInt(0xFFFFFFFF);
  static const _line = PdfColor.fromInt(0xFFEDE3D3);
  static const _grape = PdfColor.fromInt(0xFF6C4CE0);
  static const _grapeSoft = PdfColor.fromInt(0xFFEDE7FF);
  static const _coral = PdfColor.fromInt(0xFFFF7A59);
  static const _coralDark = PdfColor.fromInt(0xFFD65132);
  static const _coralSoft = PdfColor.fromInt(0xFFFFE9E2);
  static const _sunshine = PdfColor.fromInt(0xFFFFC94A);
  static const _sunshineDark = PdfColor.fromInt(0xFFA86F00);
  static const _sunshineSoft = PdfColor.fromInt(0xFFFFF4D6);
  static const _mint = PdfColor.fromInt(0xFF2FBF95);
  static const _mintDark = PdfColor.fromInt(0xFF1E8E6D);
  static const _mintSoft = PdfColor.fromInt(0xFFDDF7EE);
  static const _sky = PdfColor.fromInt(0xFF4DA8E8);
  static const _skyDark = PdfColor.fromInt(0xFF2278B8);
  static const _skySoft = PdfColor.fromInt(0xFFE2F2FD);

  static const _authorColors = <PdfColor>[
    _grape,
    _coral,
    _mint,
    _sky,
    _sunshine,
  ];
  static const _authorTextColors = <PdfColor>[
    _grape,
    _coralDark,
    _mintDark,
    _skyDark,
    _sunshineDark,
  ];
  static const _authorSoftColors = <PdfColor>[
    _grapeSoft,
    _coralSoft,
    _mintSoft,
    _skySoft,
    _sunshineSoft,
  ];

  static PdfColor _blendWithWhite(PdfColor color, double strength) {
    final s = strength.clamp(0.0, 1.0);
    return PdfColor(
      1.0 - (1.0 - color.red) * s,
      1.0 - (1.0 - color.green) * s,
      1.0 - (1.0 - color.blue) * s,
    );
  }

  static pw.Font? _cachedBaseFont;
  static pw.Font? _cachedBoldFont;
  static pw.Font? _cachedDisplayFont;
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

  /// Optional test hook to observe or mock PDF presentation along with the
  /// chosen [PdfExportMode] (`share` vs `print`).
  @visibleForTesting
  static Future<void> Function(
    String name,
    Uint8List bytes,
    PdfExportMode mode,
  )?
  presentPdfWithModeOverrideForTest;

  /// Optional test hook to supply a custom `http.Client` (e.g. `MockClient`)
  /// when fetching remote artwork during PDF builds.
  @visibleForTesting
  static http.Client Function()? httpClientFactoryForTest;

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

  static Future<_PdfFontBundle> _buildPdfFonts(
    Book book, {
    List<pw.Font>? extraFallbackFonts,
    bool allowMissingFonts = false,
  }) async {
    _cachedBaseFont ??= await _loadBundledFont('assets/fonts/nunito-400.ttf');
    _cachedBoldFont ??= await _loadBundledFont('assets/fonts/nunito-700.ttf');
    _cachedDisplayFont ??= await _loadBundledFont(
      'assets/fonts/fredoka-700.ttf',
    );

    final base = _cachedBaseFont ?? pw.Font.helvetica();
    final bold = _cachedBoldFont ?? pw.Font.helveticaBold();
    final display = _cachedDisplayFont ?? bold;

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

    final theme = pw.ThemeData.withFont(
      base: base,
      bold: bold,
      fontFallback: fallbacks,
    );
    return _PdfFontBundle(
      theme: theme,
      displayFont: display,
      displayFallbacks: [bold, base, ...fallbacks],
    );
  }

  static pw.PageTheme _storybookPageTheme({
    required pw.EdgeInsets margin,
    PdfColor? cardBorderColor,
    PdfColor? topAccentColor,
  }) {
    return pw.PageTheme(
      pageFormat: pageFormat,
      margin: margin,
      buildBackground: (_) => pw.FullPage(
        ignoreMargins: true,
        child: pw.Container(
          color: _paper,
          padding: const pw.EdgeInsets.all(18),
          child: pw.Container(
            decoration: pw.BoxDecoration(
              color: _card,
              borderRadius: pw.BorderRadius.circular(20),
              border: pw.Border.all(
                color: cardBorderColor ?? _line,
                width: 1.5,
              ),
            ),
            child: topAccentColor == null
                ? null
                : pw.Align(
                    alignment: pw.Alignment.topCenter,
                    child: pw.Container(
                      margin: const pw.EdgeInsets.only(top: 14),
                      width: 56,
                      height: 4.5,
                      decoration: pw.BoxDecoration(
                        color: topAccentColor,
                        borderRadius: pw.BorderRadius.circular(2.25),
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  static pw.Widget _pdfPill({
    required String label,
    required PdfColor backgroundColor,
    required PdfColor borderColor,
    required PdfColor textColor,
    double fontSize = 10.5,
    double borderRadius = 10,
    pw.EdgeInsets padding = const pw.EdgeInsets.symmetric(
      horizontal: 13,
      vertical: 5,
    ),
  }) {
    return pw.Container(
      padding: padding,
      decoration: pw.BoxDecoration(
        color: backgroundColor,
        // package:pdf does not clamp borderRadius to box half-height, so keep
        // radius strictly <= half the pill height to avoid Bezier blowup.
        borderRadius: pw.BorderRadius.circular(borderRadius),
        border: pw.Border.all(color: borderColor, width: 1),
      ),
      child: pw.Text(
        label,
        style: pw.TextStyle(
          fontSize: fontSize,
          fontWeight: pw.FontWeight.bold,
          color: textColor,
        ),
      ),
    );
  }

  static pw.Widget _framedIllustration({
    required pw.MemoryImage? image,
    required double size,
    required double radius,
    required ArtStylePreset style,
    required PdfColor styleColor,
  }) {
    if (image != null) {
      return pw.Container(
        padding: const pw.EdgeInsets.all(5),
        decoration: pw.BoxDecoration(
          color: _card,
          borderRadius: pw.BorderRadius.circular(radius + 4),
          border: pw.Border.all(color: _line, width: 1.4),
        ),
        child: pw.Container(
          width: size,
          height: size,
          decoration: pw.BoxDecoration(
            borderRadius: pw.BorderRadius.circular(radius),
            image: pw.DecorationImage(
              image: image,
              fit: pw.BoxFit.cover,
            ),
          ),
        ),
      );
    }

    return pw.Container(
      width: size,
      height: size * 0.68,
      padding: const pw.EdgeInsets.all(20),
      alignment: pw.Alignment.center,
      decoration: pw.BoxDecoration(
        color: _blendWithWhite(styleColor, 0.10),
        borderRadius: pw.BorderRadius.circular(radius + 2),
        border: pw.Border.all(
          color: _blendWithWhite(styleColor, 0.35),
          width: 1.5,
        ),
      ),
      child: pw.Column(
        mainAxisAlignment: pw.MainAxisAlignment.center,
        children: [
          pw.Container(
            width: 36,
            height: 5,
            decoration: pw.BoxDecoration(
              color: styleColor,
              borderRadius: pw.BorderRadius.circular(2.5),
            ),
          ),
          pw.SizedBox(height: 10),
          pw.Text(
            style.name,
            textAlign: pw.TextAlign.center,
            style: pw.TextStyle(
              fontSize: 15,
              fontWeight: pw.FontWeight.bold,
              color: styleColor,
            ),
          ),
          pw.SizedBox(height: 4),
          pw.Text(
            style.tagline,
            textAlign: pw.TextAlign.center,
            style: const pw.TextStyle(
              fontSize: 11,
              color: _inkSoft,
            ),
          ),
        ],
      ),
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
    PdfArtworkCache? artworkCache,
    bool allowMissingArtwork = false,
    bool skipUncachedArtwork = false,
    bool allowMissingFonts = false,
    List<pw.Font>? extraFallbackFonts,
  }) async {
    final safetyErr = await verifyBookSafety(book, aiService: aiService);
    if (safetyErr != null) {
      throw StateError(safetyErr);
    }

    final fonts = await _buildPdfFonts(
      book,
      extraFallbackFonts: extraFallbackFonts,
      allowMissingFonts: allowMissingFonts,
    );

    final doc = pw.Document(
      title: book.title,
      author: book.byline,
      creator: 'BookFort',
      theme: fonts.theme,
    );

    final styleColor = PdfColor.fromInt(book.artStyle.color.toARGB32());

    // Deduplicate artwork sources across cover and pages (e.g. the cover
    // usually reuses Page 1's illustration) and fetch distinct images with
    // bounded concurrency so we neither re-download nor embed duplicate PDF
    // image XObjects.
    final distinctSources = <String, _ArtworkSource>{};

    String? registerArtwork({String? ref, String? imagePath}) {
      final key = _artworkKey(ref: ref, imagePath: imagePath);
      if (key == null) return null;
      final existing = distinctSources[key];
      if (existing == null) {
        distinctSources[key] = _ArtworkSource(
          key: key,
          ref: ref,
          imagePath: imagePath,
        );
      } else if ((existing.ref == null || existing.ref!.isEmpty) &&
          ref != null &&
          ref.isNotEmpty) {
        distinctSources[key] = _ArtworkSource(
          key: key,
          ref: ref,
          imagePath: existing.imagePath ?? imagePath,
        );
      }
      return key;
    }

    final coverArtwork = book.coverArtwork;
    final coverKey = registerArtwork(
      ref: coverArtwork?.imageRef,
      imagePath: coverArtwork?.imagePath,
    );
    final pageArtworkKeys = <String, String?>{};
    for (final p in book.pages) {
      pageArtworkKeys[p.id] = registerArtwork(
        ref: p.imageRef,
        imagePath: p.imagePath,
      );
    }

    final loadedArtwork = await _loadDistinctArtwork(
      distinctSources.values.toList(),
      bookId: book.id,
      aiService: aiService,
      artworkCache: artworkCache,
      skipUncached: skipUncachedArtwork,
    );

    final missingArtwork = <String>[];
    final coverImg = coverKey == null ? null : loadedArtwork[coverKey];
    if (coverKey != null && coverImg == null) {
      missingArtwork.add('Cover');
    }

    final pageImages = <String, pw.MemoryImage?>{};
    for (var i = 0; i < book.pages.length; i++) {
      final p = book.pages[i];
      final key = pageArtworkKeys[p.id];
      final img = key == null ? null : loadedArtwork[key];
      if (p.hasImage && img == null) {
        missingArtwork.add('Page ${i + 1}');
      }
      pageImages[p.id] = img;
    }

    if (missingArtwork.isNotEmpty && !allowMissingArtwork) {
      throw PdfArtworkLoadException(missingArtwork);
    }

    // 1. Cover page — warm storybook mat, framed art, Fredoka title & mint badge.
    doc.addPage(
      pw.Page(
        pageTheme: _storybookPageTheme(
          margin: const pw.EdgeInsets.fromLTRB(40, 44, 40, 36),
          cardBorderColor: _blendWithWhite(styleColor, 0.32),
          topAccentColor: styleColor,
        ),
        build: (_) => pw.Center(
          child: pw.Column(
            mainAxisAlignment: pw.MainAxisAlignment.center,
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: [
              _framedIllustration(
                image: coverImg,
                size: standardIllustrationSize,
                radius: 14,
                style: book.artStyle,
                styleColor: styleColor,
              ),
              pw.SizedBox(height: 20),
              pw.Text(
                book.title,
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(
                  font: fonts.displayFont,
                  fontFallback: fonts.displayFallbacks,
                  fontSize: book.title.length > 36 ? 23 : 28,
                  fontWeight: pw.FontWeight.bold,
                  color: _ink,
                ),
              ),
              if (book.byline.isNotEmpty) ...[
                pw.SizedBox(height: 7),
                pw.Text(
                  'Written by ${book.byline}',
                  textAlign: pw.TextAlign.center,
                  style: pw.TextStyle(
                    fontSize: 14.5,
                    fontWeight: pw.FontWeight.bold,
                    color: _inkSoft,
                  ),
                ),
              ],
              pw.SizedBox(height: 14),
              _pdfPill(
                label: '100% Kid-Authored · ${book.artStyle.name}',
                backgroundColor: _mintSoft,
                borderColor: _blendWithWhite(_mint, 0.45),
                textColor: _mintDark,
                fontSize: 10.5,
              ),
            ],
          ),
        ),
      ),
    );

    // 2. Story pages — each story page uses MultiPage so long text flows onto
    // continuation sheets automatically without clipping or overlapping the footer.
    final storyPageTheme = _storybookPageTheme(
      margin: const pw.EdgeInsets.fromLTRB(42, 36, 42, 32),
    );
    for (var i = 0; i < book.pages.length; i++) {
      final page = book.pages[i];
      final img = pageImages[page.id];
      final author = book.authorById(page.authorChildId)?.nickname ?? '';
      final authorIdx = book.authorIndex(page.authorChildId);
      final authorColor = _authorColors[authorIdx % _authorColors.length];
      final rawParagraphs = page.text
          .split(RegExp(r'\r?\n'))
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty)
          .toList();
      final paragraphs = rawParagraphs.isEmpty ? const [' '] : rawParagraphs;

      int? firstSheetNumber;
      doc.addPage(
        pw.MultiPage(
          pageTheme: storyPageTheme,
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          footer: (ctx) {
            firstSheetNumber ??= ctx.pageNumber;
            final isContinuation = ctx.pageNumber > firstSheetNumber!;
            final pageLabel = isContinuation
                ? 'Page ${i + 1} (cont.)'
                : 'Page ${i + 1}';
            return pw.Column(
              mainAxisSize: pw.MainAxisSize.min,
              children: [
                pw.SizedBox(height: 10),
                pw.Container(height: 0.9, color: _line),
                pw.SizedBox(height: 8),
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    if (page.isAlternateEnding)
                      pw.Text(
                        'Alternate Ending by $author',
                        style: pw.TextStyle(
                          fontSize: 9.5,
                          fontWeight: pw.FontWeight.bold,
                          color: _coralDark,
                        ),
                      )
                    else if (book.isCollaborative && author.isNotEmpty)
                      pw.Row(
                        mainAxisSize: pw.MainAxisSize.min,
                        children: [
                          pw.Container(
                            width: 7,
                            height: 7,
                            decoration: pw.BoxDecoration(
                              color: authorColor,
                              shape: pw.BoxShape.circle,
                            ),
                          ),
                          pw.SizedBox(width: 6),
                          pw.Text(
                            'Written by $author',
                            style: const pw.TextStyle(
                              fontSize: 9.5,
                              color: _inkSoft,
                            ),
                          ),
                        ],
                      )
                    else
                      pw.Expanded(
                        child: pw.Text(
                          book.title,
                          maxLines: 1,
                          overflow: pw.TextOverflow.clip,
                          style: const pw.TextStyle(
                            fontSize: 9.5,
                            color: _inkSoft,
                          ),
                        ),
                      ),
                    pw.SizedBox(width: 8),
                    _pdfPill(
                      label: pageLabel,
                      backgroundColor: _paper,
                      borderColor: _line,
                      textColor: _ink,
                      fontSize: 9.5,
                      borderRadius: 8,
                      padding: const pw.EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 3,
                      ),
                    ),
                  ],
                ),
              ],
            );
          },
          build: (_) => [
            if (page.isAlternateEnding) ...[
              pw.Center(
                child: _pdfPill(
                  label:
                      'Alternate Ending by ${author.isEmpty ? "Author" : author}',
                  backgroundColor: _coralSoft,
                  borderColor: _blendWithWhite(_coral, 0.45),
                  textColor: _coralDark,
                  fontSize: 10,
                ),
              ),
              pw.SizedBox(height: 10),
            ],
            pw.Center(
              child: _framedIllustration(
                image: img,
                size: page.isAlternateEnding ? 304 : standardIllustrationSize,
                radius: 13,
                style: book.artStyle,
                styleColor: styleColor,
              ),
            ),
            pw.SizedBox(height: 16),
            for (var pIdx = 0; pIdx < paragraphs.length; pIdx++) ...[
              // Use RichText directly (a SpanningWidget) so MultiPage splits
              // long paragraphs cleanly across continuation sheets instead of
              // treating the whole paragraph as an unsplittable block.
              pw.RichText(
                textAlign: pw.TextAlign.center,
                overflow: pw.TextOverflow.span,
                text: pw.TextSpan(
                  text: paragraphs[pIdx],
                  style: const pw.TextStyle(
                    fontSize: 15,
                    lineSpacing: 4.5,
                    color: _ink,
                  ),
                ),
              ),
              if (pIdx < paragraphs.length - 1) pw.SizedBox(height: 10),
            ],
          ],
        ),
      );
    }

    // 3. Authorship back page — mirrors the reader's "100% Written by Kids"
    //    certificate so printed copies feel like a finished picture book.
    if (book.authors.isNotEmpty) {
      final wordsByAuthor = book.wordsByAuthor;
      final backPageTheme = _storybookPageTheme(
        margin: const pw.EdgeInsets.fromLTRB(44, 42, 44, 38),
        cardBorderColor: _blendWithWhite(_grape, 0.25),
        topAccentColor: _sunshine,
      );
      final backPageChildren = <pw.Widget>[
        pw.Center(
          child: _pdfPill(
            label: 'BOOKFORT AUTHORSHIP CERTIFICATE',
            backgroundColor: _sunshineSoft,
            borderColor: _blendWithWhite(_sunshine, 0.6),
            textColor: _sunshineDark,
            fontSize: 9.5,
          ),
        ),
        pw.SizedBox(height: 14),
        pw.Text(
          '100% Written by Kids',
          textAlign: pw.TextAlign.center,
          style: pw.TextStyle(
            font: fonts.displayFont,
            fontFallback: fonts.displayFallbacks,
            fontSize: 25,
            fontWeight: pw.FontWeight.bold,
            color: _ink,
          ),
        ),
        pw.SizedBox(height: 8),
        pw.Text(
          'Every sentence in "${book.title}" was written or spoken by its young authors.',
          textAlign: pw.TextAlign.center,
          style: const pw.TextStyle(
            fontSize: 12.5,
            lineSpacing: 3.5,
            color: _inkSoft,
          ),
        ),
        pw.SizedBox(height: 22),
        for (var i = 0; i < book.authors.length; i++) ...[
          () {
            final a = book.authors[i];
            final badgeColor = _authorColors[i % _authorColors.length];
            final badgeText = _authorTextColors[i % _authorTextColors.length];
            final badgeSoft = _authorSoftColors[i % _authorSoftColors.length];
            final words = wordsByAuthor[a.childId] ?? 0;
            final initial = a.nickname.trim().isEmpty
                ? '?'
                : String.fromCharCode(
                    a.nickname.trim().runes.first,
                  ).toUpperCase();
            return pw.Container(
              margin: const pw.EdgeInsets.only(bottom: 10),
              padding: const pw.EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 10,
              ),
              decoration: pw.BoxDecoration(
                color: _paper,
                borderRadius: pw.BorderRadius.circular(14),
                border: pw.Border.all(color: _line, width: 1),
              ),
              child: pw.Row(
                children: [
                  pw.Container(
                    width: 30,
                    height: 30,
                    alignment: pw.Alignment.center,
                    decoration: pw.BoxDecoration(
                      color: badgeColor,
                      shape: pw.BoxShape.circle,
                    ),
                    child: pw.Text(
                      initial,
                      style: pw.TextStyle(
                        fontSize: 13,
                        fontWeight: pw.FontWeight.bold,
                        color: _card,
                      ),
                    ),
                  ),
                  pw.SizedBox(width: 12),
                  pw.Expanded(
                    child: pw.Text(
                      a.nickname,
                      style: pw.TextStyle(
                        fontSize: 14,
                        fontWeight: pw.FontWeight.bold,
                        color: _ink,
                      ),
                    ),
                  ),
                  _pdfPill(
                    label: '$words ${words == 1 ? 'word' : 'words'}',
                    backgroundColor: badgeSoft,
                    borderColor: _blendWithWhite(badgeColor, 0.4),
                    textColor: badgeText,
                    fontSize: 10.5,
                    borderRadius: 9,
                    padding: const pw.EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 4,
                    ),
                  ),
                ],
              ),
            );
          }(),
        ],
        pw.SizedBox(height: 18),
        pw.Center(child: pw.Container(height: 1, width: 120, color: _line)),
        pw.SizedBox(height: 14),
        pw.Text(
          'Created on BookFort · ${book.artStyle.name} Edition',
          textAlign: pw.TextAlign.center,
          style: pw.TextStyle(
            fontSize: 10.5,
            fontWeight: pw.FontWeight.bold,
            color: _grape,
          ),
        ),
      ];

      if (book.authors.length <= 5) {
        doc.addPage(
          pw.Page(
            pageTheme: backPageTheme,
            build: (_) => pw.Column(
              mainAxisAlignment: pw.MainAxisAlignment.center,
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: backPageChildren,
            ),
          ),
        );
      } else {
        doc.addPage(
          pw.MultiPage(
            pageTheme: backPageTheme,
            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
            build: (_) => backPageChildren,
          ),
        );
      }
    }

    return doc.save();
  }

  /// Sanitizes a book title into a safe `.pdf` filename across iOS, Android,
  /// macOS, and Windows.
  static String safeFileName(String title) {
    final cleaned = title
        .replaceAll(RegExp(r'[\\/:*?"<>|\r\n]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final base = cleaned.isEmpty ? 'BookFort Story' : cleaned;
    return base.toLowerCase().endsWith('.pdf') ? base : '$base.pdf';
  }

  /// Hands off already-generated PDF [bytes] to the OS either via the native
  /// Share/Save sheet (`PdfExportMode.share`, preserving full color directly)
  /// or the native Print dialog (`PdfExportMode.print`, configured with
  /// `OutputType.photo` for full-color illustrated output).
  static Future<String?> presentPdfBytes({
    required String title,
    required Uint8List bytes,
    PdfExportMode mode = PdfExportMode.share,
    Rect? shareBounds,
  }) async {
    try {
      final name = safeFileName(title);
      final modeOverride = presentPdfWithModeOverrideForTest;
      if (modeOverride != null) {
        await modeOverride(name, bytes, mode);
        return null;
      }
      final override = presentPdfOverrideForTest;
      if (override != null) {
        await override(name, bytes);
        return null;
      }
      switch (mode) {
        case PdfExportMode.share:
          await Printing.sharePdf(
            bytes: bytes,
            filename: name,
            bounds: shareBounds,
            subject: title,
          );
        case PdfExportMode.print:
          await Printing.layoutPdf(
            name: name,
            format: pageFormat,
            outputType: OutputType.photo,
            onLayout: (_) async => bytes,
          );
      }
      return null;
    } catch (_) {
      return mode == PdfExportMode.print
          ? 'Could not open the print dialog right now. Please try again.'
          : 'Could not share or save the PDF right now. Please try again.';
    }
  }

  /// Shares or prints already-generated PDF [bytes] without rebuilding the PDF.
  static Future<String?> shareOrPrintBytes({
    required String title,
    required Uint8List bytes,
    PdfExportMode mode = PdfExportMode.share,
    Rect? shareBounds,
  }) => presentPdfBytes(
    title: title,
    bytes: bytes,
    mode: mode,
    shareBounds: shareBounds,
  );

  static Future<String?> shareOrPrint(
    Book book, {
    AiService? aiService,
    bool allowMissingArtwork = false,
    PdfExportMode mode = PdfExportMode.share,
    Rect? shareBounds,
  }) async {
    try {
      final bytes = await buildBookPdf(
        book,
        aiService: aiService,
        allowMissingArtwork: allowMissingArtwork,
      );
      return await presentPdfBytes(
        title: book.title,
        bytes: bytes,
        mode: mode,
        shareBounds: shareBounds,
      );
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

  static String? _artworkKey({String? ref, String? imagePath}) {
    final trimmedRef = ref?.trim() ?? '';
    if (trimmedRef.startsWith('asset:')) {
      return 'ref:$trimmedRef';
    }
    final trimmedPath = imagePath?.trim() ?? '';
    if (trimmedPath.isNotEmpty) {
      return 'path:$trimmedPath';
    }
    if (trimmedRef.isNotEmpty) {
      return 'ref:$trimmedRef';
    }
    return null;
  }

  static Future<Map<String, pw.MemoryImage?>> _loadDistinctArtwork(
    List<_ArtworkSource> sources, {
    required String bookId,
    AiService? aiService,
    PdfArtworkCache? artworkCache,
    bool skipUncached = false,
    int maxConcurrency = maxArtworkConcurrency,
  }) async {
    if (skipUncached) {
      return {
        for (final src in sources)
          src.key: artworkCache?._images[(bookId, src.key)],
      };
    }
    if (sources.isEmpty) return const {};
    final results = <String, pw.MemoryImage?>{};
    final workerCount = sources.length < maxConcurrency
        ? sources.length
        : maxConcurrency;
    final client = httpClientFactoryForTest?.call() ?? http.Client();
    var nextIndex = 0;

    Future<void> worker() async {
      while (true) {
        final idx = nextIndex++;
        if (idx >= sources.length) return;
        final src = sources[idx];
        final cacheKey = (bookId, src.key);
        final image =
            artworkCache?._images[cacheKey] ??
            await _loadImage(
              src.ref,
              imagePath: src.imagePath,
              bookId: bookId,
              aiService: aiService,
              client: client,
            );
        results[src.key] = image;
        if (image != null) artworkCache?._images[cacheKey] = image;
      }
    }

    try {
      await Future.wait(List.generate(workerCount, (_) => worker()));
    } finally {
      client.close();
    }
    return results;
  }

  static Future<pw.MemoryImage?> _loadImage(
    String? ref, {
    String? imagePath,
    String? bookId,
    AiService? aiService,
    required http.Client client,
  }) async {
    try {
      if (ref != null && ref.startsWith('asset:')) {
        final data = await rootBundle.load(ref.substring(6));
        return pw.MemoryImage(data.buffer.asUint8List(), dpi: printDpi);
      }

      var candidateUrl = ref;
      if ((candidateUrl == null ||
              candidateUrl.isEmpty ||
              AiService.isSignedUrlExpired(candidateUrl)) &&
          imagePath != null &&
          imagePath.isNotEmpty &&
          aiService != null) {
        candidateUrl = await aiService
            .resolveImageUrl(
              bookId: bookId,
              imagePath: imagePath,
              imageRef: ref,
              forceRefresh: true,
            )
            .timeout(artworkDownloadTimeout);
      }

      if (candidateUrl != null && candidateUrl.isNotEmpty) {
        final res = await client
            .get(Uri.parse(candidateUrl))
            .timeout(artworkDownloadTimeout);
        if (res.statusCode == 200) {
          return pw.MemoryImage(res.bodyBytes, dpi: printDpi);
        }
      }

      // If the cached signed URL failed (e.g. expired), mint a fresh one from `imagePath`.
      if (imagePath != null && imagePath.isNotEmpty && aiService != null) {
        final freshUrl = await aiService
            .resolveImageUrl(
              bookId: bookId,
              imagePath: imagePath,
              imageRef: ref,
              forceRefresh: true,
            )
            .timeout(artworkDownloadTimeout);
        if (freshUrl != null &&
            freshUrl.isNotEmpty &&
            freshUrl != candidateUrl) {
          final res = await client
              .get(Uri.parse(freshUrl))
              .timeout(artworkDownloadTimeout);
          if (res.statusCode == 200) {
            return pw.MemoryImage(res.bodyBytes, dpi: printDpi);
          }
        }
      }
    } catch (_) {
      // Ignore missing/offline image during PDF export.
    }
    return null;
  }
}

class _ArtworkSource {
  const _ArtworkSource({
    required this.key,
    this.ref,
    this.imagePath,
  });

  final String key;
  final String? ref;
  final String? imagePath;
}

class _PdfFontBundle {
  const _PdfFontBundle({
    required this.theme,
    required this.displayFont,
    required this.displayFallbacks,
  });

  final pw.ThemeData theme;
  final pw.Font displayFont;
  final List<pw.Font> displayFallbacks;
}
