import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;

import '../../../core/theme/app_motion.dart';

class DiarySurfaceMotion {
  DiarySurfaceMotion(BuildContext? Function() origin, {required bool reduced})
      : this.fromBounds(visibleBounds(origin()),
            returnTo: origin, reduced: reduced);

  DiarySurfaceMotion.fromBounds(
    this.openedFrom, {
    this.returnTo,
    required this.reduced,
  });

  final Rect? openedFrom;
  final BuildContext? Function()? returnTo;
  final bool reduced;
  bool dismissedByPaging = false;
  bool _hasReturnTarget = false;
  Rect? _returnTarget;

  Rect? anchor(AnimationStatus status) {
    if (status != AnimationStatus.reverse) return openedFrom;
    if (dismissedByPaging) return null;
    if (!_hasReturnTarget) {
      _returnTarget = visibleBounds(returnTo?.call());
      _hasReturnTarget = true;
    }
    return _returnTarget;
  }

  static Rect? visibleBounds(BuildContext? context) {
    if (context == null || !context.mounted) return null;
    final box = context.findRenderObject();
    final bounds = _globalBounds(box);
    if (bounds == null) return null;
    var visible = bounds.intersect(Offset.zero & MediaQuery.sizeOf(context));
    for (var viewport = RenderAbstractViewport.maybeOf(box);
        viewport != null;
        viewport = RenderAbstractViewport.maybeOf(viewport.parent)) {
      if (_globalBounds(viewport) case final clip?) {
        visible = visible.intersect(clip);
      }
    }
    return visible.width >= 8 && visible.height >= 8 ? visible : null;
  }
}

Rect? _globalBounds(RenderObject? object) {
  if (object is! RenderBox || !object.attached || !object.hasSize) return null;
  final bounds = MatrixUtils.transformRect(
      object.getTransformTo(null), Offset.zero & object.size);
  return bounds.isFinite && !bounds.isEmpty ? bounds : null;
}

class DiarySurfaceTransition extends StatefulWidget {
  const DiarySurfaceTransition({
    super.key,
    required this.animation,
    required this.motion,
    required this.paperKey,
    required this.paperColor,
    required this.paperRadius,
    this.paperInsets = EdgeInsets.zero,
    required this.child,
  });

  final Animation<double> animation;
  final DiarySurfaceMotion motion;
  final Key paperKey;
  final Color paperColor;
  final double paperRadius;
  final EdgeInsets paperInsets;
  final Widget child;

  @override
  State<DiarySurfaceTransition> createState() => _DiarySurfaceTransitionState();
}

class _DiarySurfaceTransitionState extends State<DiarySurfaceTransition> {
  final _frameKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final animation = widget.animation;
    final reduced =
        widget.motion.reduced || MediaQuery.disableAnimationsOf(context);
    final outline = Theme.of(context).colorScheme.outlineVariant;
    return SizedBox.expand(
      key: _frameKey,
      child: AnimatedBuilder(
        animation: animation,
        child: widget.child,
        builder: (context, child) {
          final time = animation.value;
          var contentOpacity = 1.0;
          var offset = Offset.zero;
          RRect? clip;
          Rect? movingPaper;
          var paperOpacity = 0.0;
          var radius = widget.paperRadius;
          if (!reduced && !animation.isCompleted) {
            final progress = AppMotion.transform.transform(time);
            contentOpacity = progress;
            final frame =
                _globalBounds(_frameKey.currentContext?.findRenderObject());
            final source = widget.motion.anchor(animation.status);
            if (frame != null && source != null) {
              final viewport = Offset.zero & frame.size;
              final paper = widget.paperInsets.deflateRect(viewport);
              final current =
                  Rect.lerp(source.shift(-frame.topLeft), paper, progress)!;
              final reveal = Rect.fromCenter(
                center: paper.center,
                width: current.width,
                height: current.height,
              );
              final blend = const Interval(0.72, 1).transform(time);
              radius = 6 + (radius - 6) * progress;
              clip = RRect.fromRectAndRadius(
                  Rect.lerp(reveal, viewport, blend)!,
                  Radius.circular(radius * (1 - blend)));
              movingPaper = current;
              paperOpacity =
                  const Interval(0, 0.12).transform(time) * (1 - blend);
              offset = current.center - paper.center;
              contentOpacity =
                  const Interval(0.32, 0.84, curve: Curves.easeInOut)
                      .transform(time);
            }
          }

          return IgnorePointer(
            ignoring: !reduced && !animation.isCompleted,
            child: Stack(
              clipBehavior: Clip.none,
              fit: StackFit.expand,
              children: [
                if (movingPaper != null && paperOpacity > 0)
                  Positioned.fromRect(
                    rect: movingPaper,
                    child: Opacity(
                      opacity: paperOpacity,
                      child: DecoratedBox(
                        key: widget.paperKey,
                        decoration: BoxDecoration(
                          color: widget.paperColor,
                          borderRadius: BorderRadius.circular(radius),
                          border:
                              Border.all(color: outline.withValues(alpha: 0.8)),
                        ),
                      ),
                    ),
                  ),
                Positioned.fill(
                  key: const ValueKey('diary-surface-content'),
                  child: Transform.translate(
                    offset: offset,
                    child: ClipRRect(
                      clipper: clip == null ? null : _SurfaceClip(clip),
                      child: Opacity(opacity: contentOpacity, child: child),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _SurfaceClip extends CustomClipper<RRect> {
  const _SurfaceClip(this.bounds);

  final RRect bounds;

  @override
  RRect getClip(Size size) => bounds;

  @override
  bool shouldReclip(_SurfaceClip oldClipper) => bounds != oldClipper.bounds;
}
