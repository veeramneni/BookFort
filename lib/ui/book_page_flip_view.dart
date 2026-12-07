import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:bookfort/app/theme.dart';

/// Controller for [BookPageFlipView], providing programmatic page turns
/// (Next / Previous / Jump) with the same 3D spine-flip animation as swiping.
class BookPageFlipController extends ChangeNotifier {
  BookPageFlipController({int initialPage = 0}) : _page = initialPage;

  int _page;
  _BookPageFlipViewState? _state;

  /// The current settled or committed target slide index.
  int get page => _page;

  /// True while a committed page turn animation is in flight and will emit
  /// [BookPageFlipView.onPageSettled] upon landing.
  bool get isTurning => _state?._isCommittedTurnInFlight ?? false;

  void _attach(_BookPageFlipViewState state) {
    _state = state;
  }

  void _detach(_BookPageFlipViewState state) {
    if (_state == state) {
      _state = null;
    }
  }

  void _syncPage(int page) {
    if (_page == page) return;
    _page = page;
    notifyListeners();
  }

  Future<void> nextPage({
    Duration duration = const Duration(milliseconds: 440),
    Curve curve = Curves.easeInOutCubic,
  }) => animateToPage(_page + 1, duration: duration, curve: curve);

  Future<void> previousPage({
    Duration duration = const Duration(milliseconds: 440),
    Curve curve = Curves.easeInOutCubic,
  }) => animateToPage(_page - 1, duration: duration, curve: curve);

  Future<void> animateToPage(
    int target, {
    Duration duration = const Duration(milliseconds: 440),
    Curve curve = Curves.easeInOutCubic,
  }) async {
    final state = _state;
    if (state == null) {
      _syncPage(target);
      return;
    }
    await state._animateToPage(target, duration: duration, curve: curve);
  }

  void jumpToPage(int target) {
    final state = _state;
    if (state == null) {
      _syncPage(target);
      return;
    }
    state._jumpToPage(target);
  }
}

/// Interactive picture-book pager with a realistic 3D spine-flip transition.
///
/// * In wide landscape layouts (`twoPageSpread: true`), the page bends and
///   rotates around the center spine like a hardcover spread lying open.
/// * In portrait layouts (`twoPageSpread: false`), each sheet lifts from the
///   right edge and hinges cleanly around the left spine.
/// * Respects `MediaQuery.disableAnimationsOf(context)` by falling back to a
///   gentle cross-fade when Reduce Motion is enabled.
/// * At rest, only the active page is mounted so scrolling, tap targets,
///   semantics, and widget queries behave normally.
/// * During a turn, the outgoing and incoming page trees are built once and
///   reused across animation frames.
class BookPageFlipView extends StatefulWidget {
  const BookPageFlipView({
    super.key,
    required this.controller,
    required this.itemCount,
    required this.itemBuilder,
    this.onPageChanged,
    this.onPageSettled,
    this.twoPageSpread = false,
  });

  final BookPageFlipController controller;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  /// Fired once as soon as a page turn is committed (button turn, jump, or
  /// committed swipe release). Use this to update chrome and stop old audio.
  final ValueChanged<int>? onPageChanged;

  /// Fired once after the committed page has finished landing on screen.
  /// Intermediate pages interrupted during rapid turns do not emit this event.
  final ValueChanged<int>? onPageSettled;

  final bool twoPageSpread;

  @override
  State<BookPageFlipView> createState() => _BookPageFlipViewState();
}

class _BookPageFlipViewState extends State<BookPageFlipView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;
  late int _currentIndex;
  late int _committedIndex;

  // Non-null only while actively flipping (via swipe or programmatic turn).
  int? _fromIndex;
  int? _toIndex;
  Curve _activeCurve = Curves.easeInOutCubic;
  bool _isDragging = false;
  bool _cancelingDrag = false;
  double _dragDx = 0;

  bool get _isFlipping => _fromIndex != null && _toIndex != null;

  bool get _isCommittedTurnInFlight =>
      _isFlipping && !_isDragging && !_cancelingDrag;

  int? _pendingClampTarget;
  bool _pendingClampEmitChanged = false;

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.controller.page.clamp(
      0,
      math.max(0, widget.itemCount - 1),
    );
    _committedIndex = _currentIndex;
    _anim = AnimationController(vsync: this)
      ..addStatusListener(_handleAnimStatus);
    widget.controller._attach(this);
  }

  @override
  void didUpdateWidget(covariant BookPageFlipView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller._detach(this);
      widget.controller._attach(this);
    }
    final maxIndex = math.max(0, widget.itemCount - 1);
    final committedChanged = _committedIndex > maxIndex;
    final flipEndpointOutOfRange =
        _currentIndex > maxIndex ||
        (_fromIndex != null && _fromIndex! > maxIndex) ||
        (_toIndex != null && _toIndex! > maxIndex);

    if (committedChanged || flipEndpointOutOfRange) {
      final hadCommittedTurn = _isCommittedTurnInFlight;
      _anim.stop();
      _anim.reset();
      _currentIndex = _committedIndex.clamp(0, maxIndex);
      _committedIndex = _currentIndex;
      _clearFlip();
      if (committedChanged || hadCommittedTurn) {
        final shouldSchedule = _pendingClampTarget == null;
        _pendingClampTarget = _currentIndex;
        _pendingClampEmitChanged =
            _pendingClampEmitChanged || committedChanged;
        if (shouldSchedule) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            final target = _pendingClampTarget;
            final emitChanged = _pendingClampEmitChanged;
            _pendingClampTarget = null;
            _pendingClampEmitChanged = false;
            if (!mounted || target == null || widget.itemCount == 0) return;
            final clamped = target.clamp(0, widget.itemCount - 1);
            widget.controller._syncPage(clamped);
            if (emitChanged) {
              widget.onPageChanged?.call(clamped);
            }
            widget.onPageSettled?.call(clamped);
          });
        }
      }
    }
  }

  @override
  void dispose() {
    widget.controller._detach(this);
    _anim.removeStatusListener(_handleAnimStatus);
    _anim.dispose();
    super.dispose();
  }

  void _clearFlip() {
    _fromIndex = null;
    _toIndex = null;
    _isDragging = false;
    _cancelingDrag = false;
    _dragDx = 0;
  }

  /// Single unified commit path for swipes, programmatic turns, and jumps.
  void _commitPage(int target) {
    _pendingClampTarget = null;
    _pendingClampEmitChanged = false;
    if (_committedIndex == target) return;
    _committedIndex = target;
    widget.controller._syncPage(target);
    widget.onPageChanged?.call(target);
  }

  void _finishFlipAndSettle(int landed) {
    _commitPage(landed);
    setState(() {
      _currentIndex = landed;
      _clearFlip();
    });
    widget.onPageSettled?.call(landed);
  }

  void _handleAnimStatus(AnimationStatus status) {
    // Never finalize a drag before the pointer is released; full-width swipes
    // settle cleanly through _onDragEnd using the unified commit path.
    if (!mounted || !_isFlipping || _isDragging) return;
    if (status == AnimationStatus.completed) {
      final landed = _toIndex!;
      _finishFlipAndSettle(landed);
    } else if (status == AnimationStatus.dismissed && _cancelingDrag) {
      setState(_clearFlip);
    }
  }

  void _jumpToPage(int target) {
    if (widget.itemCount == 0) return;
    final clamped = target.clamp(0, widget.itemCount - 1);
    _anim.stop();
    final changed = clamped != _committedIndex || _isFlipping;
    _commitPage(clamped);
    setState(() {
      _currentIndex = clamped;
      _clearFlip();
    });
    if (changed) {
      widget.onPageSettled?.call(clamped);
    }
  }

  Future<void> _animateToPage(
    int target, {
    required Duration duration,
    required Curve curve,
  }) async {
    if (widget.itemCount == 0) return;
    final clamped = target.clamp(0, widget.itemCount - 1);

    // If a previous turn is still mid-flight, advance to its committed landing
    // without emitting an intermediate settled event so rapid turns stay crisp.
    if (_isFlipping) {
      final settled = _cancelingDrag ? _fromIndex! : _toIndex!;
      _anim.stop();
      _currentIndex = settled;
      _clearFlip();
    }

    if (clamped == _currentIndex) return;

    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final effectiveDuration = reduceMotion
        ? const Duration(milliseconds: 160)
        : duration;

    HapticFeedback.selectionClick();
    _anim.reset();
    setState(() {
      _fromIndex = _currentIndex;
      _toIndex = clamped;
      _activeCurve = curve;
      _isDragging = false;
      _cancelingDrag = false;
    });
    _commitPage(clamped);

    _anim.duration = effectiveDuration;
    try {
      await _anim.forward(from: 0);
    } catch (_) {
      // Interrupted by a newer turn or dispose.
    }
  }

  void _onDragStart(DragStartDetails details) {
    if (widget.itemCount <= 1) return;
    if (_isFlipping) {
      final settled = _cancelingDrag ? _fromIndex! : _committedIndex;
      _anim.stop();
      _currentIndex = settled;
      _clearFlip();
    }
    _isDragging = true;
    _cancelingDrag = false;
    _dragDx = 0;
    _activeCurve = Curves.linear;
  }

  void _onDragUpdate(DragUpdateDetails details, double viewportWidth) {
    if (!_isDragging || viewportWidth <= 0) return;
    _dragDx += details.delta.dx;

    // Determine (or switch) flip direction based on drag sign relative to start.
    int? desiredTarget;
    if (_dragDx < -2 && _currentIndex < widget.itemCount - 1) {
      desiredTarget = _currentIndex + 1;
    } else if (_dragDx > 2 && _currentIndex > 0) {
      desiredTarget = _currentIndex - 1;
    }

    if (desiredTarget == null) {
      if (_isFlipping) {
        _anim.value = 0;
        setState(() {
          _fromIndex = null;
          _toIndex = null;
        });
      }
      return;
    }

    final dragSpan = math.max(160.0, viewportWidth * 0.72);
    final progress = (_dragDx.abs() / dragSpan).clamp(0.0, 1.0);

    if (_fromIndex != _currentIndex || _toIndex != desiredTarget) {
      setState(() {
        _fromIndex = _currentIndex;
        _toIndex = desiredTarget;
      });
    }
    _anim.value = progress;
  }

  void _onDragEnd(DragEndDetails details) {
    if (!_isDragging) return;
    _isDragging = false;

    if (!_isFlipping) {
      _dragDx = 0;
      return;
    }

    final from = _fromIndex!;
    final to = _toIndex!;
    final forward = to > from;
    final vx = details.primaryVelocity ?? 0;
    final progress = _anim.value;

    final shouldCommit = forward
        ? (progress >= 0.28 || vx < -320)
        : (progress >= 0.28 || vx > 320);

    _activeCurve = Curves.linear;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    if (shouldCommit) {
      HapticFeedback.selectionClick();
      _cancelingDrag = false;
      _commitPage(to);
      if (progress >= 1.0) {
        // Full-width swipe already reached 100%; settle immediately via the
        // same commit + settled path instead of waiting for an animation tick.
        _finishFlipAndSettle(to);
        return;
      }
      final remaining = (1.0 - progress).clamp(0.15, 1.0);
      _anim.duration = Duration(
        milliseconds: reduceMotion
            ? 120
            : (remaining * 340).round().clamp(140, 360),
      );
      _anim.forward();
    } else {
      if (progress <= 0.0) {
        setState(_clearFlip);
        return;
      }
      _cancelingDrag = true;
      final remaining = progress.clamp(0.15, 1.0);
      _anim.duration = Duration(
        milliseconds: reduceMotion
            ? 100
            : (remaining * 280).round().clamp(110, 280),
      );
      _anim.reverse();
    }
  }

  void _onDragCancel() {
    if (!_isDragging) return;
    _isDragging = false;
    if (!_isFlipping) return;
    if (_anim.value <= 0.0) {
      setState(_clearFlip);
      return;
    }
    _activeCurve = Curves.linear;
    _cancelingDrag = true;
    _anim.duration = const Duration(milliseconds: 180);
    _anim.reverse();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.itemCount == 0) return const SizedBox.shrink();

    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        if (!_isFlipping) {
          return GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: _onDragStart,
            onHorizontalDragUpdate: (d) => _onDragUpdate(d, width),
            onHorizontalDragEnd: _onDragEnd,
            onHorizontalDragCancel: _onDragCancel,
            child: widget.itemBuilder(context, _currentIndex),
          );
        }

        // Build outgoing and incoming slides once per turn and reuse across all
        // animation frames so the flip only updates transforms and shadows.
        final from = _fromIndex!;
        final to = _toIndex!;
        final forward = to > from;
        final fromSlide = RepaintBoundary(
          child: widget.itemBuilder(context, from),
        );
        final toSlide = RepaintBoundary(
          child: widget.itemBuilder(context, to),
        );

        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragStart: _onDragStart,
          onHorizontalDragUpdate: (d) => _onDragUpdate(d, width),
          onHorizontalDragEnd: _onDragEnd,
          onHorizontalDragCancel: _onDragCancel,
          child: AnimatedBuilder(
            animation: _anim,
            builder: (context, _) {
              final rawT = _anim.value.clamp(0.0, 1.0);
              final t = _activeCurve.transform(rawT).clamp(0.0, 1.0);

              if (reduceMotion) {
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    IgnorePointer(
                      child: Opacity(
                        opacity: (1.0 - t).clamp(0.0, 1.0),
                        child: fromSlide,
                      ),
                    ),
                    IgnorePointer(
                      child: Opacity(
                        opacity: t.clamp(0.0, 1.0),
                        child: toSlide,
                      ),
                    ),
                  ],
                );
              }

              if (widget.twoPageSpread) {
                return _buildTwoPageSpineFlip(
                  width: width,
                  fromSlide: fromSlide,
                  toSlide: toSlide,
                  forward: forward,
                  t: t,
                );
              }

              return _buildSinglePageSpineFlip(
                width: width,
                fromSlide: fromSlide,
                toSlide: toSlide,
                forward: forward,
                t: t,
              );
            },
          ),
        );
      },
    );
  }

  /// Open-book center-spine 3D flip for landscape two-page spreads.
  Widget _buildTwoPageSpineFlip({
    required double width,
    required Widget fromSlide,
    required Widget toSlide,
    required bool forward,
    required double t,
  }) {
    final halfWidth = math.max(160.0, width / 2);
    // Keep perspective projection bounded across phones, iPads, and desktops.
    final perspective = 0.22 / halfWidth;
    final firstHalf = t < 0.5;

    final leftBaseSlide = forward ? fromSlide : toSlide;
    final rightBaseSlide = forward ? toSlide : fromSlide;

    // Cast shadow on the stationary half that is being uncovered or covered.
    final leftShadowAlpha = forward
        ? (firstHalf ? 0.0 : ((t - 0.5) * 2) * 0.22)
        : (firstHalf ? (1.0 - t * 2) * 0.24 : 0.0);
    final rightShadowAlpha = forward
        ? (firstHalf ? (1.0 - t * 2) * 0.24 : 0.0)
        : (firstHalf ? 0.0 : ((t - 0.5) * 2) * 0.22);

    // Turning leaf: right side lifts & crosses the center spine onto the left
    // (when going forward), or left side lifts & crosses onto the right (backward).
    final bool leafOnRight;
    final Widget leafSlide;
    final double angle;

    if (forward) {
      if (firstHalf) {
        leafOnRight = true;
        leafSlide = fromSlide;
        angle = t * math.pi; // 0 -> +pi/2 (right edge lifts toward viewer)
      } else {
        leafOnRight = false;
        leafSlide = toSlide;
        angle = -(1.0 - t) * math.pi; // -pi/2 -> 0 (left edge lands from viewer)
      }
    } else {
      if (firstHalf) {
        leafOnRight = false;
        leafSlide = fromSlide;
        angle = -t * math.pi; // 0 -> -pi/2 (left edge lifts toward viewer)
      } else {
        leafOnRight = true;
        leafSlide = toSlide;
        angle = (1.0 - t) * math.pi; // +pi/2 -> 0 (right edge lands from viewer)
      }
    }

    final turnShade = math.sin(angle.abs()).clamp(0.0, 1.0) * 0.14;
    final matrix = Matrix4.identity()
      ..setEntry(3, 2, perspective)
      ..rotateY(angle);

    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Stationary book base: left half + right half.
          Row(
            children: [
              Expanded(
                child: _HalfPageClip(
                  isRightHalf: false,
                  shadowFromSpineAlpha: leftShadowAlpha,
                  child: leftBaseSlide,
                ),
              ),
              Expanded(
                child: _HalfPageClip(
                  isRightHalf: true,
                  shadowFromSpineAlpha: rightShadowAlpha,
                  child: rightBaseSlide,
                ),
              ),
            ],
          ),
          // 3D turning leaf hinged along the center spine.
          Row(
            children: [
              Expanded(
                child: leafOnRight
                    ? const SizedBox.shrink()
                    : Transform(
                        alignment: Alignment.centerRight,
                        transform: matrix,
                        child: _HalfPageClip(
                          isRightHalf: false,
                          surfaceShadeAlpha: turnShade,
                          child: leafSlide,
                        ),
                      ),
              ),
              Expanded(
                child: !leafOnRight
                    ? const SizedBox.shrink()
                    : Transform(
                        alignment: Alignment.centerLeft,
                        transform: matrix,
                        child: _HalfPageClip(
                          isRightHalf: true,
                          surfaceShadeAlpha: turnShade,
                          child: leafSlide,
                        ),
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Single-page left-hinged 3D flip for portrait / compact layouts.
  Widget _buildSinglePageSpineFlip({
    required double width,
    required Widget fromSlide,
    required Widget toSlide,
    required bool forward,
    required double t,
  }) {
    final effectiveWidth = math.max(220.0, width);
    final perspective = 0.22 / effectiveWidth;

    // Turning sheet rotates cleanly between 0 and ~89° around the left spine.
    final leafSlide = forward ? fromSlide : toSlide;
    final underSlide = forward ? toSlide : fromSlide;
    final leafProgress = forward ? t : (1.0 - t); // 0 = flat, 1 = lifted at spine
    final angle = leafProgress * (math.pi * 0.495);

    // Smoothly fade the turning leaf only right as it goes edge-on at the spine.
    final leafOpacity = leafProgress <= 0.76
        ? 1.0
        : (1.0 - (leafProgress - 0.76) / 0.24).clamp(0.0, 1.0);
    final underShadowAlpha = (1.0 - leafProgress).clamp(0.0, 1.0) * 0.18;
    final underScale = 0.985 + 0.015 * leafProgress;
    final leafShadeAlpha = math.sin(angle).clamp(0.0, 1.0) * 0.14;

    final matrix = Matrix4.identity()
      ..setEntry(3, 2, perspective)
      ..rotateY(angle);

    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Underlying page nestled beneath the lifting sheet.
          Transform.scale(
            scale: underScale,
            child: Stack(
              fit: StackFit.expand,
              children: [
                underSlide,
                if (underShadowAlpha > 0.005)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [
                          Colors.black.withValues(alpha: underShadowAlpha),
                          Colors.black.withValues(
                            alpha: underShadowAlpha * 0.35,
                          ),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          // Lifting / landing sheet hinged at the left spine.
          if (leafOpacity > 0.01)
            Opacity(
              opacity: leafOpacity,
              child: Transform(
                alignment: Alignment.centerLeft,
                transform: matrix,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    leafSlide,
                    if (leafShadeAlpha > 0.005)
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.centerLeft,
                            end: Alignment.centerRight,
                            colors: [
                              Colors.black.withValues(
                                alpha: leafShadeAlpha * 0.35,
                              ),
                              Colors.black.withValues(alpha: leafShadeAlpha),
                            ],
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

/// Clips a full slide to either its left or right half without changing the
/// slide's internal layout constraints, plus optional spine shadow / shading.
class _HalfPageClip extends StatelessWidget {
  const _HalfPageClip({
    required this.isRightHalf,
    required this.child,
    this.shadowFromSpineAlpha = 0,
    this.surfaceShadeAlpha = 0,
  });

  final bool isRightHalf;
  final Widget child;
  final double shadowFromSpineAlpha;
  final double surfaceShadeAlpha;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          FractionallySizedBox(
            alignment: isRightHalf
                ? Alignment.centerRight
                : Alignment.centerLeft,
            widthFactor: 2.0,
            child: child,
          ),
          if (shadowFromSpineAlpha > 0.005)
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: isRightHalf
                      ? Alignment.centerLeft
                      : Alignment.centerRight,
                  end: isRightHalf
                      ? Alignment.centerRight
                      : Alignment.centerLeft,
                  stops: const [0.0, 0.28, 0.72, 1.0],
                  colors: [
                    Colors.black.withValues(alpha: shadowFromSpineAlpha),
                    Colors.black.withValues(alpha: shadowFromSpineAlpha * 0.45),
                    Colors.black.withValues(alpha: shadowFromSpineAlpha * 0.10),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          if (surfaceShadeAlpha > 0.005)
            ColoredBox(
              color: Colors.black.withValues(alpha: surfaceShadeAlpha),
            ),
        ],
      ),
    );
  }
}

/// Visual kind of physical book page rendered by [BookPageSurface].
enum BookSurfaceKind {
  frontCover,
  twoPageSpread,
  singlePage,
  backCover,
}

/// Tactile picture-book paper surface with a soft binding/spine gutter and
/// subtle stacked page edges reflecting how far through the book you are.
class BookPageSurface extends StatelessWidget {
  const BookPageSurface({
    super.key,
    required this.child,
    required this.kind,
    this.padding = const EdgeInsets.all(22),
    this.leftStackDepth = 0,
    this.rightStackDepth = 0,
  });

  final Widget child;
  final BookSurfaceKind kind;
  final EdgeInsetsGeometry padding;

  /// Number of visible stacked paper edges on the left (0..3).
  final int leftStackDepth;

  /// Number of visible stacked paper edges on the right (0..3).
  final int rightStackDepth;

  static const _paperSurface = Color(0xFFFFFDF9);
  static const _edgePaper = Color(0xFFF6ECDD);
  static const _edgeLine = Color(0xFFE3D5C0);

  @override
  Widget build(BuildContext context) {
    final leftLayers = leftStackDepth.clamp(0, 3);
    final rightLayers = rightStackDepth.clamp(0, 3);
    const step = 3.0;
    final leftInset = leftLayers * step;
    final rightInset = rightLayers * step;

    final radius = switch (kind) {
      BookSurfaceKind.frontCover => const BorderRadius.only(
        topLeft: Radius.circular(8),
        bottomLeft: Radius.circular(8),
        topRight: Radius.circular(SpRadii.lg),
        bottomRight: Radius.circular(SpRadii.lg),
      ),
      BookSurfaceKind.backCover => const BorderRadius.only(
        topLeft: Radius.circular(SpRadii.lg),
        bottomLeft: Radius.circular(SpRadii.lg),
        topRight: Radius.circular(8),
        bottomRight: Radius.circular(8),
      ),
      BookSurfaceKind.singlePage => const BorderRadius.only(
        topLeft: Radius.circular(8),
        bottomLeft: Radius.circular(8),
        topRight: Radius.circular(SpRadii.lg),
        bottomRight: Radius.circular(SpRadii.lg),
      ),
      BookSurfaceKind.twoPageSpread => BorderRadius.circular(SpRadii.lg),
    };

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // Subtle stacked page sheets peeking out behind the active spread/page.
        for (var layer = math.max(leftLayers, rightLayers); layer >= 1; layer--)
          Positioned.fill(
            left: layer <= leftLayers ? (leftLayers - layer) * step : leftInset,
            right: layer <= rightLayers
                ? (rightLayers - layer) * step
                : rightInset,
            top: layer * 1.5,
            bottom: layer * 1.5,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Color.lerp(_edgePaper, _paperSurface, 0.35 / layer),
                borderRadius: radius,
                border: Border.all(color: _edgeLine, width: 1.1),
              ),
            ),
          ),
        // Active open book page / cover.
        Padding(
          padding: EdgeInsets.only(left: leftInset, right: rightInset),
          child: Container(
            decoration: BoxDecoration(
              color: _paperSurface,
              borderRadius: radius,
              border: Border.all(
                color: kind == BookSurfaceKind.frontCover
                    ? const Color(0xFFDCC9AE)
                    : SpColors.line,
                width: kind == BookSurfaceKind.frontCover ? 2 : 1.5,
              ),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x182B2350),
                  offset: Offset(0, 4),
                  blurRadius: 0,
                ),
                ...SpShadows.soft,
              ],
            ),
            child: ClipRRect(
              borderRadius: radius,
              child: Stack(
                children: [
                  Padding(padding: padding, child: child),
                  // Center spine crease for two-page open spreads.
                  if (kind == BookSurfaceKind.twoPageSpread)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: Center(
                          child: Container(
                            width: 30,
                            decoration: const BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.centerLeft,
                                end: Alignment.centerRight,
                                stops: [0.0, 0.38, 0.50, 0.62, 1.0],
                                colors: [
                                  Color(0x002B2350),
                                  Color(0x102B2350),
                                  Color(0x222B2350),
                                  Color(0x0E2B2350),
                                  Color(0x002B2350),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  // Left binding hinge crease for front cover & portrait pages.
                  if (kind == BookSurfaceKind.frontCover ||
                      kind == BookSurfaceKind.singlePage)
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      width: kind == BookSurfaceKind.frontCover ? 18 : 14,
                      child: const IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.centerLeft,
                              end: Alignment.centerRight,
                              stops: [0.0, 0.35, 0.55, 1.0],
                              colors: [
                                Color(0x202B2350),
                                Color(0x0C2B2350),
                                Color(0x16FFFFFF),
                                Color(0x002B2350),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  // Right binding crease for back cover.
                  if (kind == BookSurfaceKind.backCover)
                    const Positioned(
                      right: 0,
                      top: 0,
                      bottom: 0,
                      width: 18,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.centerRight,
                              end: Alignment.centerLeft,
                              stops: [0.0, 0.35, 0.55, 1.0],
                              colors: [
                                Color(0x202B2350),
                                Color(0x0C2B2350),
                                Color(0x16FFFFFF),
                                Color(0x002B2350),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
