import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:bookfort/core/env.dart';
import 'package:bookfort/features/family/family_providers.dart';

enum FeedbackCategory {
  idea('idea', 'Idea', '💡'),
  bug('bug', 'Bug', '🐛'),
  praise('praise', 'Love it', '💛'),
  question('question', 'Question', '❓');

  const FeedbackCategory(this.code, this.label, this.emoji);
  final String code;
  final String label;
  final String emoji;
}

class FeedbackService {
  FeedbackService(this._client);

  final SupabaseClient Function() _client;

  /// Submits grown-up feedback to `public.feedback`.
  /// Returns `null` on success, or a user-friendly error message on failure.
  Future<String?> submit({
    required FeedbackCategory category,
    required String message,
    int? rating,
    required String appVersion,
    required String platform,
  }) async {
    final trimmed = message.trim();
    if (trimmed.length < 3) {
      return 'Please write a short message (at least 3 characters).';
    }
    if (trimmed.length > 2000) {
      return 'Feedback must be 2,000 characters or fewer.';
    }

    if (!AppEnv.remote) {
      return null;
    }

    try {
      final client = _client();
      final userId = client.auth.currentUser?.id;
      if (userId == null) {
        return 'Please sign in before sending feedback.';
      }
      await client.from('feedback').insert({
        'parent_id': userId,
        'category': category.code,
        'rating': ?rating,
        'message': trimmed,
        'app_version': appVersion,
        'platform': platform,
      });
      return null;
    } on PostgrestException catch (e) {
      debugPrint('BookFort feedback PostgrestException: ${e.message}');
      return 'Could not send feedback right now. Please try again shortly.';
    } catch (e) {
      debugPrint('BookFort feedback error: $e');
      return 'Could not send feedback. Check your connection and try again.';
    }
  }
}

final feedbackServiceProvider = Provider<FeedbackService>(
  (ref) => FeedbackService(() => ref.read(supabaseClientProvider)),
);
