import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:storypals/app/age_band_config.dart';
import 'package:storypals/app/theme.dart';
import 'package:storypals/data/models/book_models.dart';
import 'package:storypals/data/models/child_profile.dart';
import 'package:storypals/features/book/library_providers.dart';
import 'package:storypals/services/ai_service.dart';
import 'package:storypals/ui/voice_button.dart';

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
      child: Row(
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
          if (trailing != null) ...[
            const SizedBox(width: 10),
            trailing!,
          ],
        ],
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
    (1, Icons.auto_awesome_rounded, '1. Idea & Style'),
    (2, Icons.face_retouching_natural_rounded, '2. Characters'),
    (3, Icons.brush_rounded, '3. Story Pages'),
  ];

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final compact = MediaQuery.sizeOf(context).width < 430;
    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: SpColors.paperDeep,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: SpColors.line, width: 1.5),
      ),
      child: Row(
        children: [
          for (final (num, icon, label) in _steps)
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
                        label,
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
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: t.headlineSmall),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(subtitle!, style: t.bodySmall),
              ],
            ],
          ),
        ),
        ?trailing,
      ],
    );
  }
}

// ---------------------------------------------------------------- avatars

class KidAvatar extends StatelessWidget {
  const KidAvatar({
    super.key,
    required this.avatarKey,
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
  }) : avatarKey = child.avatarKey;

  final String avatarKey;
  final double size;
  final Color color;
  final bool ring;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color.withValues(alpha: 0.16),
        border: ring ? Border.all(color: color, width: 3) : null,
      ),
      child: Text(
        avatarForKey(avatarKey).emoji,
        style: TextStyle(fontSize: size * 0.52),
      ),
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

// ---------------------------------------------------------------- word goal

class WordGoalMeter extends StatelessWidget {
  const WordGoalMeter({super.key, required this.words, required this.config});
  final int words;
  final AgeBandConfig config;

  @override
  Widget build(BuildContext context) {
    final min = config.minWordsPerPage;
    final max = config.maxWordsPerPage;
    final progress = (words / min).clamp(0.0, 1.0);
    final (String msg, Color color) = switch (words) {
      0 => ('Start with one sentence', SpColors.inkSoft),
      _ when words < min ~/ 2 => ('Great start, keep going!', SpColors.sky),
      _ when words < min => ('Almost there!', SpColors.sky),
      _ when words <= max => ('Perfect page length!', SpColors.mint),
      _ => ('Lots of words! Maybe start a new page?', SpColors.coral),
    };

    return Row(
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: progress),
              duration: const Duration(milliseconds: 350),
              builder: (_, v, _) => LinearProgressIndicator(
                value: v,
                minHeight: 8,
                color: color,
                backgroundColor: SpColors.line,
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
            Expanded(
              child: Text(
                '$words words · $msg',
                textAlign: TextAlign.end,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(
                  context,
                ).textTheme.labelMedium?.copyWith(color: color),
              ),
            ),
      ],
    );
  }
}

// ---------------------------------------------------------------- helpers

void showSpToast(BuildContext context, String message, {IconData? icon}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Row(
          children: [
            if (icon != null) ...[
              Icon(icon, color: SpColors.sunshine),
              const SizedBox(width: 10),
            ],
            Expanded(child: Text(message)),
          ],
        ),
      ),
    );
}

/// Width breakpoint helper for tablet/desktop layouts.
bool isWide(BuildContext context) => MediaQuery.sizeOf(context).width >= 840;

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
                    onText: (words) {
                      final cur = _ideaController.text.trim();
                      _ideaController.text = cur.isEmpty ? words : '$cur $words';
                    },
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
