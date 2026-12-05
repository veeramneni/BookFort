import 'dart:io';
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

const _scriptCandidatePaths = <String, List<String>>{
  'jp': [
    '/system/fonts/DroidSansJapanese.ttf',
    '/System/Library/Fonts/Supplemental/Arial Unicode.ttf',
    '/Library/Fonts/Arial Unicode.ttf',
  ],
  'sc': [
    '/system/fonts/DroidSansFallback.ttf',
    '/System/Library/Fonts/Supplemental/Arial Unicode.ttf',
    '/Library/Fonts/Arial Unicode.ttf',
  ],
  'kr': [
    '/system/fonts/DroidSansFallback.ttf',
    '/System/Library/Fonts/Supplemental/Arial Unicode.ttf',
    '/Library/Fonts/Arial Unicode.ttf',
  ],
  'arabic': [
    '/system/fonts/NotoSansArabic-Regular.ttf',
    '/system/fonts/DroidNaskh-Regular.ttf',
    '/System/Library/Fonts/Supplemental/Arial Unicode.ttf',
  ],
  'hebrew': [
    '/system/fonts/NotoSansHebrew-Regular.ttf',
    '/system/fonts/DroidSansHebrew-Regular.ttf',
    '/System/Library/Fonts/Supplemental/Arial Unicode.ttf',
  ],
  'devanagari': [
    '/system/fonts/NotoSansDevanagari-Regular.ttf',
    '/System/Library/Fonts/Supplemental/Arial Unicode.ttf',
  ],
  'thai': [
    '/system/fonts/NotoSansThai-Regular.ttf',
    '/system/fonts/DroidSansThai.ttf',
    '/System/Library/Fonts/Supplemental/Arial Unicode.ttf',
  ],
  'noto': [
    '/system/fonts/Roboto-Regular.ttf',
    '/System/Library/Fonts/Supplemental/Arial Unicode.ttf',
  ],
};

/// Attempts to load a valid TrueType (.ttf) system fallback font from local
/// OS font paths so offline devices can still render non-Latin PDFs when
/// possible. Returns `null` if no compatible TrueType font exists locally.
Future<pw.Font?> tryLoadLocalSystemFallbackFont(String script) async {
  final candidates = _scriptCandidatePaths[script];
  if (candidates == null) return null;

  for (final path in candidates) {
    try {
      final file = File(path);
      if (!file.existsSync()) continue;
      final bytes = await file.readAsBytes();
      if (bytes.length < 12) continue;
      final byteData = ByteData.sublistView(bytes);
      // Verify the font parses cleanly as a single-face TrueType font with
      // glyph outlines (package:pdf's TtfParser does not support TTC or CFF).
      final parsed = TtfParser(byteData);
      if (parsed.charToGlyphIndexMap.isEmpty) continue;
      return pw.Font.ttf(byteData);
    } catch (_) {
      continue;
    }
  }
  return null;
}
