import 'package:bookfort/core/pii_tokenizer.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:bookfort/core/env.dart';
import 'package:bookfort/features/family/family_providers.dart';

/// Which AI-generated output surface is being reported.
enum ReportedContentType {
  pageIllustration('page_illustration', 'Page illustration'),
  characterPortrait('character_portrait', 'Character portrait'),
  bookCover('book_cover', 'Book cover illustration'),
  hootResponse('hoot_response', 'Hoot response'),
  hootPolish('hoot_polish', 'Hoot spelling & grammar tip'),
  pageNarration('page_narration', 'Read-aloud narration');

  const ReportedContentType(this.code, this.label);
  final String code;
  final String label;
}

/// Structured reason categories for reporting offensive or inappropriate AI output.
enum ContentReportReason {
  inappropriate('inappropriate', 'Inappropriate or offensive', '🚫'),
  scary('scary', 'Scary or upsetting', '😨'),
  hateOrHarassment('hate_or_harassment', 'Mean or hateful', '⚠️'),
  wrongOrBroken('wrong_or_broken', 'Weird or inaccurate', '🧩'),
  other('other', 'Something else', '📝');

  const ContentReportReason(this.code, this.label, this.emoji);
  final String code;
  final String label;
  final String emoji;
}

final _uuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

/// Submits in-app reports of offensive or inappropriate AI-generated content.
class ContentReportService {
  ContentReportService(this._client);

  final SupabaseClient Function() _client;

  /// Submits a report to `public.content_reports` (falling back to
  /// `public.feedback` if the `content_reports` migration has not yet been
  /// applied on the server).
  /// Returns `null` on success, or a user-friendly error message on failure.
  Future<String?> submit({
    required ReportedContentType contentType,
    required ContentReportReason reason,
    String? bookId,
    String? targetId,
    String? outputExcerpt,
    String details = '',
    required String appVersion,
    required String platform,
  }) async {
    final trimmedDetails = PiiTokenizer.redactContacts(details.trim());
    if (trimmedDetails.length > 2000) {
      return 'Details must be 2,000 characters or fewer.';
    }

    if (!AppEnv.remote) {
      return 'Content reporting is only available when signed in to a BookFort account.';
    }

    final cleanExcerpt = _truncate(
      PiiTokenizer.redactContacts((outputExcerpt ?? '').trim()),
      1000,
    );
    final cleanTargetId = _truncate((targetId ?? '').trim(), 128);
    final validBookUuid =
        (bookId != null && _uuidPattern.hasMatch(bookId.trim()))
        ? bookId.trim()
        : null;

    try {
      final client = _client();
      final userId = client.auth.currentUser?.id;
      if (userId == null) {
        return 'Please sign in before reporting content.';
      }

      try {
        await client.from('content_reports').insert({
          'parent_id': userId,
          'content_type': contentType.code,
          'reason': reason.code,
          'book_id': ?validBookUuid,
          'target_id': cleanTargetId,
          'output_excerpt': cleanExcerpt,
          'details': trimmedDetails,
          'app_version': appVersion,
          'platform': platform,
        });
        return null;
      } on PostgrestException catch (e) {
        // If `content_reports` table has not been applied yet, fall back to
        // `public.feedback` so user reports are never dropped.
        if (e.code == '42P01' || e.code == 'PGRST205') {
          final summaryParts = <String>[
            '[AI Content Report]',
            'type=${contentType.code}',
            'reason=${reason.code}',
            if (validBookUuid != null) 'book=$validBookUuid',
            if (cleanTargetId.isNotEmpty) 'target=$cleanTargetId',
            if (cleanExcerpt.isNotEmpty) 'excerpt=$cleanExcerpt',
            if (trimmedDetails.isNotEmpty) 'details=$trimmedDetails',
          ];
          final fallbackMessage = _truncate(summaryParts.join(' | '), 2000);
          await client.from('feedback').insert({
            'parent_id': userId,
            'category': 'general',
            'message': fallbackMessage,
            'app_version': appVersion,
            'platform': platform,
          });
          return null;
        }
        rethrow;
      }
    } on PostgrestException {
      return 'Could not send your report right now. Please try again shortly.';
    } catch (_) {
      return 'Could not send your report. Check your connection and try again.';
    }
  }

  static String _truncate(String value, int maxLength) {
    if (value.length <= maxLength) return value;
    return value.substring(0, maxLength);
  }
}

final contentReportServiceProvider = Provider<ContentReportService>(
  (ref) => ContentReportService(() => ref.read(supabaseClientProvider)),
);
