import 'package:bookfort/core/sharing_guard.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/data/models/child_profile.dart';
import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/services/ai_service.dart';
import 'package:bookfort/services/pdf_service.dart';
import 'package:bookfort/ui/voice_button.dart';

// ---------------------------------------------------------------- images

/// Renders an image reference: `asset:path` for bundled art, otherwise a URL.
/// When [imagePath] is persisted and [imageRef] is missing or expired after
/// 7 days, automatically resolves a fresh signed URL after checking access.
class SpImage extends ConsumerStatefulWidget {
  const SpImage(
    this.imageRef, {
    super.key,
    this.imagePath,
    this.bookId,
    this.fit = BoxFit.cover,
    this.fallback,
  });

  final String? imageRef;
  final String? imagePath;
  final String? bookId;
  final BoxFit fit;
  final Widget? fallback;

  @override
  ConsumerState<SpImage> createState() => _SpImageState();
}

class _SpImageState extends ConsumerState<SpImage> {
  String? _resolvedUrl;
  bool _refreshAttempted = false;
  bool _resolving = false;

  @override
  void initState() {
    super.initState();
    _syncSource();
  }

  @override
  void didUpdateWidget(covariant SpImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageRef != widget.imageRef ||
        oldWidget.imagePath != widget.imagePath ||
        oldWidget.bookId != widget.bookId) {
      _refreshAttempted = false;
      _syncSource();
    }
  }

  void _syncSource() {
    final refUrl = widget.imageRef;
    final path = widget.imagePath;
    if (refUrl != null && refUrl.startsWith('asset:')) {
      _resolvedUrl = refUrl;
      return;
    }
    if (refUrl != null &&
        refUrl.isNotEmpty &&
        !AiService.isSignedUrlExpired(refUrl)) {
      _resolvedUrl = refUrl;
      return;
    }
    _resolvedUrl = null;
    if (path != null && path.isNotEmpty) {
      _refreshSignedUrl(forceRefresh: true);
    }
  }

  Future<void> _refreshSignedUrl({bool forceRefresh = false}) async {
    final path = widget.imagePath;
    if (_resolving || path == null || path.isEmpty) return;
    _resolving = true;
    try {
      final url = await ref
          .read(aiServiceProvider)
          .resolveImageUrl(
            bookId: widget.bookId,
            imagePath: path,
            imageRef: widget.imageRef,
            forceRefresh: forceRefresh,
          );
      if (mounted && url != null && url.isNotEmpty) {
        setState(() => _resolvedUrl = url);
      }
    } finally {
      _resolving = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final url = _resolvedUrl;
    final fb = widget.fallback ?? const ColoredBox(color: SpColors.paperDeep);
    if (url == null || url.isEmpty) return fb;
    if (url.startsWith('asset:')) {
      return Image.asset(
        url.substring(6),
        fit: widget.fit,
        errorBuilder: (_, _, _) => fb,
      );
    }
    return Image.network(
      url,
      fit: widget.fit,
      errorBuilder: (_, _, _) {
        if (!_refreshAttempted &&
            widget.imagePath != null &&
            widget.imagePath!.isNotEmpty) {
          _refreshAttempted = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _refreshSignedUrl(forceRefresh: true);
          });
        }
        return fb;
      },
      loadingBuilder: (context, child, progress) => progress == null
          ? child
          : Stack(
              fit: StackFit.expand,
              children: [
                fb,
                const Center(child: CircularProgressIndicator(strokeWidth: 3)),
              ],
            ),
    );
  }
}

// ---------------------------------------------------------------- pressable

/// Squishy tap feedback (scale + haptic) for kid-sized touch targets.
class Pressable extends StatefulWidget {
  const Pressable({
    super.key,
    required this.child,
    this.onTap,
    this.scale = 0.96,
  });
  final Widget child;
  final VoidCallback? onTap;
  final double scale;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: enabled ? (_) => setState(() => _down = true) : null,
      onTapCancel: enabled ? () => setState(() => _down = false) : null,
      onTapUp: enabled ? (_) => setState(() => _down = false) : null,
      onTap: enabled
          ? () {
              HapticFeedback.selectionClick();
              widget.onTap!();
            }
          : null,
      child: AnimatedScale(
        scale: _down ? widget.scale : 1,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}

// ---------------------------------------------------------------- surfaces

class SpCard extends StatelessWidget {
  const SpCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.color = SpColors.card,
    this.onTap,
    this.radius = SpRadii.lg,
    this.border,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color color;
  final VoidCallback? onTap;
  final double radius;
  final BoxBorder? border;

  @override
  Widget build(BuildContext context) {
    final effectiveBorder =
        border ?? Border.all(color: SpColors.line, width: 1.5);
    final box = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: const [
          BoxShadow(
            color: Color(0x182B2350),
            offset: Offset(0, 3),
            blurRadius: 0,
          ),
          ...SpShadows.soft,
        ],
        border: effectiveBorder,
      ),
      child: child,
    );
    return onTap == null ? box : Pressable(onTap: onTap, child: box);
  }
}

/// BookFort brand mark (rounded-square app icon) for Sign-In, Settings, and
/// welcome surfaces — distinct from Hoot the Owl, who appears when coaching.
class BookFortLogo extends StatelessWidget {
  const BookFortLogo({super.key, this.size = 64, this.borderWidth});

  final double size;
  final double? borderWidth;

  @override
  Widget build(BuildContext context) {
    final radius = size * 0.24;
    final stroke = borderWidth ?? (size >= 60 ? 3.0 : 2.0);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: Colors.white, width: stroke),
        boxShadow: SpShadows.soft,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular((radius - stroke).clamp(0, radius)),
        child: Image.asset(
          'assets/icon/bookfort_mark.png',
          width: size,
          height: size,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.medium,
          semanticLabel: 'BookFort',
        ),
      ),
    );
  }
}

/// Warm, branded loading screen matching the native launch screen background
/// (`#FAF8EC`) so startup hands off seamlessly into Sign-In or Bookshelf.
class AppLoadingScreen extends StatelessWidget {
  const AppLoadingScreen({super.key});

  static const backgroundColor = Color(0xFFFAF8EC);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      backgroundColor: backgroundColor,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 280),
                  child: Image.asset(
                    'assets/icon/launch_illustration.png',
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.medium,
                    semanticLabel: 'Kids building a fort out of books',
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'BookFort',
                  style: t.displaySmall?.copyWith(color: SpColors.ink),
                ),
                const SizedBox(height: 4),
                Text(
                  'Build Stories Together',
                  textAlign: TextAlign.center,
                  style: t.titleMedium?.copyWith(color: SpColors.inkSoft),
                ),
                const SizedBox(height: 24),
                const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Friendly Hoot the Owl banner that guides young authors through each step.
class HootPromptBanner extends StatelessWidget {
  const HootPromptBanner({
    super.key,
    required this.title,
    required this.subtitle,
    this.trailing,
    this.accent = SpColors.grape,
  });

  final String title;
  final String subtitle;
  final Widget? trailing;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 16, 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            SpColors.sunshineSoft,
            Color.lerp(SpColors.sunshineSoft, Colors.white, 0.55)!,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(SpRadii.lg),
        border: Border.all(
          color: SpColors.sunshine.withValues(alpha: 0.65),
          width: 2,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x22E5A91C),
            offset: Offset(0, 3),
            blurRadius: 0,
          ),
        ],
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stackTrailing = trailing != null && constraints.maxWidth < 480;
          final headerRow = Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 48,
                height: 48,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: SpColors.sunshine,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2.5),
                  boxShadow: SpShadows.soft,
                ),
                child: const Text('🦉', style: TextStyle(fontSize: 25)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: t.titleMedium?.copyWith(color: SpColors.ink),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: t.bodySmall?.copyWith(
                        color: SpColors.ink.withValues(alpha: 0.78),
                      ),
                    ),
                  ],
                ),
              ),
              if (trailing != null && !stackTrailing) ...[
                const SizedBox(width: 10),
                trailing!,
              ],
            ],
          );
          if (!stackTrailing) return headerRow;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              headerRow,
              const SizedBox(height: 12),
              trailing!,
            ],
          );
        },
      ),
    );
  }
}

/// Visual 3-stage studio progress pill bar (1. Idea & Style -> 2. Characters -> 3. Pages).
class StudioStepRail extends StatelessWidget {
  const StudioStepRail({super.key, required this.activeStep});

  /// 1 = Story & Style, 2 = Characters, 3 = Write & Paint.
  final int activeStep;

  static const _steps = [
    (1, Icons.auto_awesome_rounded, '1. Idea & Style', '1. Idea'),
    (2, Icons.face_retouching_natural_rounded, '2. Characters', '2. Cast'),
    (3, Icons.brush_rounded, '3. Story Pages', '3. Pages'),
  ];

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final compact = MediaQuery.sizeOf(context).width < 460;
    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: SpColors.paperDeep,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: SpColors.line, width: 1.5),
      ),
      child: Row(
        children: [
          for (final (num, icon, fullLabel, shortLabel) in _steps)
            Expanded(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                padding: EdgeInsets.symmetric(
                  vertical: 8,
                  horizontal: compact ? 4 : 8,
                ),
                decoration: BoxDecoration(
                  color: num == activeStep
                      ? Colors.white
                      : (num < activeStep
                            ? SpColors.mint.withValues(alpha: 0.14)
                            : Colors.transparent),
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: num == activeStep ? SpShadows.soft : null,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      num < activeStep ? Icons.check_circle_rounded : icon,
                      size: compact ? 14 : 16,
                      color: num == activeStep
                          ? SpColors.grape
                          : (num < activeStep
                                ? SpColors.mint
                                : SpColors.inkSoft),
                    ),
                    SizedBox(width: compact ? 4 : 5),
                    Flexible(
                      child: Text(
                        compact ? shortLabel : fullLabel,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: t.labelSmall?.copyWith(
                          fontSize: compact ? 11 : 12,
                          letterSpacing: 0,
                          color: num == activeStep
                              ? SpColors.ink
                              : (num < activeStep
                                    ? SpColors.ink
                                    : SpColors.inkSoft),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class Pill extends StatelessWidget {
  const Pill({
    super.key,
    required this.label,
    this.icon,
    this.color = SpColors.grape,
    this.background,
  });

  final String label;
  final IconData? icon;
  final Color color;
  final Color? background;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: background ?? color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.labelMedium?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.title, {super.key, this.trailing, this.subtitle});
  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final textColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: t.headlineSmall),
        if (subtitle != null) ...[
          const SizedBox(height: 2),
          Text(subtitle!, style: t.bodySmall),
        ],
      ],
    );
    if (trailing == null) return textColumn;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 460) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              textColumn,
              const SizedBox(height: 10),
              trailing!,
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(child: textColumn),
            const SizedBox(width: 12),
            trailing!,
          ],
        );
      },
    );
  }
}

// ---------------------------------------------------------------- avatars

class KidAvatar extends StatelessWidget {
  const KidAvatar({
    super.key,
    required this.avatarKey,
    this.label,
    this.size = 48,
    this.color = SpColors.grape,
    this.ring = false,
  });

  KidAvatar.child(
    ChildProfile child, {
    super.key,
    this.size = 48,
    this.color = SpColors.grape,
    this.ring = false,
  }) : avatarKey = child.avatarKey,
       label = child.nickname;

  final String avatarKey;
  final String? label;
  final double size;
  final Color color;
  final bool ring;

  @override
  Widget build(BuildContext context) {
    final emoji = avatarEmojiForKey(avatarKey);
    final trimmedLabel = (label ?? '').trim();
    final initial = trimmedLabel.isEmpty
        ? null
        : trimmedLabel.characters.first.toUpperCase();

    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color.withValues(alpha: 0.16),
        border: ring ? Border.all(color: color, width: 3) : null,
      ),
      child: emoji != null
          ? Text(emoji, style: TextStyle(fontSize: size * 0.52))
          : initial != null
          ? Text(
              initial,
              style: TextStyle(
                fontFamily: SpTheme.display,
                fontWeight: FontWeight.w700,
                fontSize: size * 0.48,
                color: color,
                height: 1,
              ),
            )
          : Text('✨', style: TextStyle(fontSize: size * 0.48)),
    );
  }
}

class CharacterAvatar extends StatelessWidget {
  const CharacterAvatar({
    super.key,
    required this.character,
    this.size = 44,
    this.color = SpColors.grape,
  });

  final BookCharacter character;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final initial = character.name.isEmpty
        ? '?'
        : character.name[0].toUpperCase();
    final hasArt =
        (character.imageRef != null && character.imageRef!.isNotEmpty) ||
        (character.imagePath != null && character.imagePath!.isNotEmpty);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color.withValues(alpha: 0.15),
        border: Border.all(color: Colors.white, width: 2.5),
        boxShadow: SpShadows.soft,
      ),
      clipBehavior: Clip.antiAlias,
      child: hasArt
          ? SpImage(character.imageRef, imagePath: character.imagePath)
          : Center(
              child: Text(
                initial,
                style: TextStyle(
                  fontFamily: SpTheme.display,
                  fontWeight: FontWeight.w700,
                  fontSize: size * 0.42,
                  color: color,
                ),
              ),
            ),
    );
  }
}

/// Overlapping author avatars ("Maya & Leo").
class AuthorStack extends StatelessWidget {
  const AuthorStack({super.key, required this.authors, this.size = 32});
  final List<BookAuthor> authors;
  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: size,
      width: size + (authors.length - 1) * size * 0.62,
      child: Stack(
        children: [
          for (var i = 0; i < authors.length; i++)
            Positioned(
              left: i * size * 0.62,
              child: Container(
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white,
                ),
                padding: const EdgeInsets.all(2),
                child: KidAvatar(
                  avatarKey: authors[i].avatarKey,
                  label: authors[i].nickname,
                  size: size - 4,
                  color: SpColors.forIndex(i),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- helpers

void showSpToast(BuildContext context, String message, {IconData? icon}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        duration: message.length > 65
            ? const Duration(seconds: 7)
            : const Duration(seconds: 4),
        content: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (icon != null) ...[
              Icon(icon, color: SpColors.sunshine),
              const SizedBox(width: 10),
            ],
            Expanded(child: Text(message, softWrap: true)),
          ],
        ),
      ),
    );
}

/// Width breakpoint helper for tablet/desktop layouts.
bool isWide(BuildContext context) => MediaQuery.sizeOf(context).width >= 840;

/// Tracks books currently running a PDF export so rapid repeat taps cannot
/// pile up parallel safety checks or duplicate share sheets.
final Set<String> _inFlightPdfExports = <String>{};

/// Exports an 8×8" PDF after safety verification. If one or more illustrations
/// fail to download (even after refreshing signed URLs), shows a clear dialog
/// naming the missing page(s) with **Retry** or **Export Text-Only** choices.
///
/// Once the full-color PDF bytes are ready, presents a clean choice between
/// **Save or Share Full-Color PDF** (`Printing.sharePdf`) and **Print Book**
/// (`Printing.layoutPdf` with `OutputType.photo`) so saving/sharing never picks
/// up a monochrome printer's grayscale preview.
Future<bool> exportBookPdfWithRecovery(
  BuildContext context,
  WidgetRef ref,
  Book book, {
  PdfExportMode? mode,
}) async {
  if (!_inFlightPdfExports.add(book.id)) return false;

  final navigator = Navigator.of(context, rootNavigator: true);
  var progressOpen = false;

  void showProgress(String message) {
    if (progressOpen || !context.mounted) return;
    progressOpen = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      useRootNavigator: true,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(width: 16),
              Expanded(child: Text(message)),
            ],
          ),
        ),
      ),
    ).whenComplete(() => progressOpen = false);
  }

  void hideProgress() {
    if (!progressOpen) return;
    progressOpen = false;
    if (navigator.mounted && navigator.canPop()) {
      navigator.pop();
    }
  }

  try {
    if (!await confirmParentSharing(context, ref, 'export a PDF') ||
        !context.mounted) {
      return false;
    }
    showProgress('Checking safety & preparing your book PDF…');
    final notifier = ref.read(libraryProvider.notifier);
    final verification = await notifier.verifyBookSnapshotForSharing(book.id);
    if (verification.error != null || verification.book == null) {
      hideProgress();
      if (context.mounted) {
        showSpToast(
          context,
          verification.error ?? 'Book not found.',
          icon: Icons.info_outline_rounded,
        );
      }
      return false;
    }

    // Lock export to the exact verified snapshot so concurrent edits neither
    // get overwritten by artwork refresh nor slip into the PDF unverified.
    final verifiedSnapshot = verification.book!;
    final aiService = ref.read(aiServiceProvider);
    final artworkCache = PdfArtworkCache();
    final resolvedSnapshot = await notifier.resolveBookArtworkSnapshot(
      verifiedSnapshot,
      timeout: PdfService.artworkDownloadTimeout,
    );
    var exportWithoutMissingArtwork = false;
    while (true) {
      showProgress('Preparing your book PDF…');
      try {
        final bytes = await PdfService.buildBookPdf(
          resolvedSnapshot,
          aiService: aiService,
          artworkCache: artworkCache,
          allowMissingArtwork: exportWithoutMissingArtwork,
          skipUncachedArtwork: exportWithoutMissingArtwork,
        );
        hideProgress();

        if (!context.mounted) return false;
        final chosenMode =
            mode ??
            await _showPdfReadyActionDialog(
              context,
              book: resolvedSnapshot,
            );
        if (chosenMode == null || !context.mounted) return false;

        final screenSize = MediaQuery.sizeOf(context);
        final shareBounds = Rect.fromCenter(
          center: Offset(screenSize.width / 2, screenSize.height / 2),
          width: 24,
          height: 24,
        );
        final err = await PdfService.presentPdfBytes(
          title: resolvedSnapshot.title,
          bytes: bytes,
          mode: chosenMode,
          shareBounds: shareBounds,
        );
        if (err != null && context.mounted) {
          showSpToast(context, err, icon: Icons.info_outline_rounded);
        }
        return err == null;
      } on PdfArtworkLoadException catch (e) {
        hideProgress();
        if (!context.mounted) return false;
        final choice = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Some Artwork Couldn\'t Load'),
            content: Text(
              '${e.userMessage}\n\nYou can retry downloading the illustrations, or export a text-only PDF without the missing picture(s).',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop('cancel'),
                child: const Text('Cancel'),
              ),
              OutlinedButton(
                onPressed: () => Navigator.of(ctx).pop('text_only'),
                child: const Text('Export Text-Only'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: SpColors.grape,
                  foregroundColor: Colors.white,
                ),
                onPressed: () => Navigator.of(ctx).pop('retry'),
                child: const Text('Retry'),
              ),
            ],
          ),
        );
        if (choice == 'retry') {
          continue;
        } else if (choice == 'text_only') {
          exportWithoutMissingArtwork = true;
          continue;
        }
        return false;
      } on PdfFontLoadException catch (e) {
        hideProgress();
        if (context.mounted) {
          showSpToast(context, e.userMessage, icon: Icons.info_outline_rounded);
        }
        return false;
      } catch (_) {
        hideProgress();
        if (context.mounted) {
          showSpToast(
            context,
            'Could not build the PDF right now. Please try again.',
            icon: Icons.info_outline_rounded,
          );
        }
        return false;
      }
    }
  } finally {
    hideProgress();
    _inFlightPdfExports.remove(book.id);
  }
}

Future<PdfExportMode?> _showPdfReadyActionDialog(
  BuildContext context, {
  required Book book,
}) {
  final t = Theme.of(context).textTheme;
  return showDialog<PdfExportMode>(
    context: context,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(SpRadii.lg),
      ),
      title: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: SpColors.grapeSoft,
              borderRadius: BorderRadius.circular(SpRadii.sm),
            ),
            child: const Icon(
              Icons.picture_as_pdf_rounded,
              color: SpColors.grape,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('8×8" Book PDF Ready', style: t.titleLarge),
                Text(
                  book.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: SpColors.grape,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 14,
                ),
              ),
              onPressed: () => Navigator.of(ctx).pop(PdfExportMode.share),
              icon: const Icon(Icons.ios_share_rounded),
              label: const Text('Save or Share Full-Color PDF'),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 14,
                ),
              ),
              onPressed: () => Navigator.of(ctx).pop(PdfExportMode.print),
              icon: const Icon(Icons.print_rounded),
              label: const Text('Print Book (Color)'),
            ),
            const SizedBox(height: 12),
            Text(
              'Tip: Save or Share exports the exact full-color PDF. When printing, make sure Color is selected if your printer defaults to Black & White.',
              style: t.bodySmall,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Cancel'),
        ),
      ],
    ),
  );
}

/// Modal dialog that lets an author edit a book's title and story idea at any time.
Future<void> showEditBookMetaDialog(
  BuildContext context,
  WidgetRef ref,
  Book book,
) async {
  await showDialog<void>(
    context: context,
    builder: (_) => _EditBookMetaDialog(ref: ref, book: book),
  );
}

class _EditBookMetaDialog extends StatefulWidget {
  const _EditBookMetaDialog({required this.ref, required this.book});
  final WidgetRef ref;
  final Book book;

  @override
  State<_EditBookMetaDialog> createState() => _EditBookMetaDialogState();
}

class _EditBookMetaDialogState extends State<_EditBookMetaDialog> {
  late final TextEditingController _titleController = TextEditingController(
    text: widget.book.title,
  );
  late final TextEditingController _ideaController = TextEditingController(
    text: widget.book.storyIdea,
  );
  String? _error;

  @override
  void dispose() {
    _titleController.dispose();
    _ideaController.dispose();
    super.dispose();
  }

  void _save() {
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      setState(() => _error = 'Give your story a title!');
      return;
    }
    widget.ref.read(libraryProvider.notifier).updateBookMeta(
      widget.book.id,
      title: title,
      storyIdea: _ideaController.text,
    );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit Title & Story Idea'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _titleController,
                autofocus: true,
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
                decoration: InputDecoration(
                  labelText: 'Book Title',
                  prefixIcon: const Icon(
                    Icons.menu_book_rounded,
                    color: SpColors.grape,
                  ),
                  errorText: _error,
                ),
                onSubmitted: (_) => _save(),
              ),
              const SizedBox(height: 14),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _ideaController,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'What is your story about?',
                        hintText: 'Speak or type one or two sentences...',
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  VoiceButton(
                    size: 46,
                    label: 'Speak',
                    controller: _ideaController,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: SpColors.grape,
            foregroundColor: Colors.white,
          ),
          onPressed: _save,
          icon: const Icon(Icons.check_rounded, size: 18),
          label: const Text('Save Changes'),
        ),
      ],
    );
  }
}
