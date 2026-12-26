import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:in_app_review/in_app_review.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:bookfort/core/env.dart';
import 'package:bookfort/data/models/book_models.dart';

/// Thin platform adapter around [InAppReview] so unit and widget tests can
/// verify review triggers without invoking native store channels.
abstract class ReviewStoreAdapter {
  Future<bool> isAvailable();
  Future<void> requestReview();
  Future<void> openStoreListing({String? appStoreId});
}

class InAppReviewStoreAdapter implements ReviewStoreAdapter {
  InAppReviewStoreAdapter([InAppReview? instance])
    : _instance = instance ?? InAppReview.instance;

  final InAppReview _instance;

  @override
  Future<bool> isAvailable() => _instance.isAvailable();

  @override
  Future<void> requestReview() => _instance.requestReview();

  @override
  Future<void> openStoreListing({String? appStoreId}) =>
      _instance.openStoreListing(appStoreId: appStoreId);
}

enum ManualRatingOutcome {
  openedStoreListing,
  requestedInAppReview,
  unavailable,
  failed,
}

/// Manages parent-gated App Store / Google Play rating prompts.
///
/// Design rules (Kids Category & Google Play Families friendly):
/// - Automatic prompts are only invoked from grown-up surfaces behind the
///   parental gate (Parent Studio & post-PDF export in Parent Studio), never
///   from Kid Mode or mid-story creation.
/// - Respects a strict [cooldown] (90 days) persisted in [SharedPreferences]
///   so we stay well within Apple's 3-prompts-per-365-days cap and never nag.
/// - Guards against concurrent triggers and swallows platform exceptions so
///   review prompts can never disrupt a parent workflow.
class ReviewService {
  ReviewService({
    ReviewStoreAdapter? adapter,
    Future<SharedPreferences> Function()? prefsLoader,
    DateTime Function()? now,
    TargetPlatform Function()? targetPlatform,
    bool Function()? isWeb,
    String? appStoreId,
  }) : _adapter = adapter ?? InAppReviewStoreAdapter(),
       _prefsLoader = prefsLoader ?? SharedPreferences.getInstance,
       _now = now ?? (() => DateTime.now().toUtc()),
       _targetPlatform = targetPlatform ?? (() => defaultTargetPlatform),
       _isWeb = isWeb ?? (() => kIsWeb),
       _appStoreId = (appStoreId ?? AppEnv.appleAppStoreId).trim();

  static const lastPromptedKey = 'bookfort.review.last_prompted_ms';
  static const cooldown = Duration(days: 90);
  static const minIllustratedPages = 2;

  final ReviewStoreAdapter _adapter;
  final Future<SharedPreferences> Function() _prefsLoader;
  final DateTime Function() _now;
  final TargetPlatform Function() _targetPlatform;
  final bool Function() _isWeb;
  final String _appStoreId;

  bool _inFlight = false;

  bool get _isSupportedPlatform {
    if (_isWeb()) return false;
    final platform = _targetPlatform();
    return platform == TargetPlatform.iOS ||
        platform == TargetPlatform.android ||
        platform == TargetPlatform.macOS;
  }

  /// Returns true when the family has created real (non-sample) content worth
  /// celebrating: at least one published book or [minIllustratedPages]
  /// illustrated pages across their own books.
  static bool hasEnoughEngagement(Iterable<Book> books) {
    var illustratedPages = 0;
    for (final book in books) {
      if (book.isSample) continue;
      if (book.isPublished) return true;
      illustratedPages += book.illustratedCount;
      if (illustratedPages >= minIllustratedPages) return true;
    }
    return false;
  }

  /// Attempts to show the native in-app review sheet when a grown-up opens
  /// Parent Studio after meaningful family engagement.
  Future<bool> maybeRequestReviewForParentStudio({
    required Iterable<Book> books,
    required bool hasChildren,
  }) async {
    if (!hasChildren || !hasEnoughEngagement(books)) return false;
    return _maybeRequestReview();
  }

  /// Attempts to show the native in-app review sheet after a grown-up finishes
  /// exporting a real (non-sample) book PDF in Parent Studio.
  Future<bool> maybeRequestReviewAfterPdfExport({required Book book}) async {
    if (book.isSample) return false;
    return _maybeRequestReview();
  }

  Future<bool> _maybeRequestReview() async {
    if (!_isSupportedPlatform || _inFlight) return false;
    _inFlight = true;
    try {
      final prefs = await _prefsLoader();
      final lastMs = prefs.getInt(lastPromptedKey);
      final current = _now();
      if (lastMs != null) {
        final last = DateTime.fromMillisecondsSinceEpoch(lastMs, isUtc: true);
        if (current.difference(last) < cooldown) {
          return false;
        }
      }

      if (!await _adapter.isAvailable()) {
        return false;
      }

      await _adapter.requestReview();
      await prefs.setInt(lastPromptedKey, current.millisecondsSinceEpoch);
      return true;
    } catch (e) {
      debugPrint('BookFort in-app review request skipped: $e');
      return false;
    } finally {
      _inFlight = false;
    }
  }

  Future<void> _recordPromptedBestEffort() async {
    try {
      final prefs = await _prefsLoader();
      await prefs.setInt(lastPromptedKey, _now().millisecondsSinceEpoch);
    } catch (_) {
      // Best-effort cooldown marker; never block manual rating.
    }
  }

  /// Triggered manually by a parent tapping "Rate BookFort" in Settings.
  ///
  /// Opens the platform store listing directly when supported and configured
  /// (always on Android; on iOS/macOS when `APPLE_APP_STORE_ID` is set),
  /// falling back to the native in-app review sheet on Apple platforms when
  /// the numeric App Store ID is not configured yet.
  Future<ManualRatingOutcome> openManualRating() async {
    if (!_isSupportedPlatform) return ManualRatingOutcome.unavailable;
    final platform = _targetPlatform();
    try {
      if (platform == TargetPlatform.android) {
        await _adapter.openStoreListing();
        await _recordPromptedBestEffort();
        return ManualRatingOutcome.openedStoreListing;
      }

      if (_appStoreId.isNotEmpty) {
        await _adapter.openStoreListing(appStoreId: _appStoreId);
        await _recordPromptedBestEffort();
        return ManualRatingOutcome.openedStoreListing;
      }

      if (await _adapter.isAvailable()) {
        await _adapter.requestReview();
        await _recordPromptedBestEffort();
        return ManualRatingOutcome.requestedInAppReview;
      }
      return ManualRatingOutcome.unavailable;
    } catch (e) {
      debugPrint('BookFort manual rating failed: $e');
      return ManualRatingOutcome.failed;
    }
  }
}

final reviewServiceProvider = Provider<ReviewService>((_) => ReviewService());
