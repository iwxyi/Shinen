import 'package:flutter/material.dart';

import '../theme/app_motion.dart';

/// Smooths measured progress changes while leaving the initial value accurate.
class AnimatedQueueProgress extends StatelessWidget {
  const AnimatedQueueProgress({
    super.key,
    required this.value,
    required this.builder,
  });

  final double value;
  final Widget Function(double value) builder;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return builder(value);
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: value, end: value),
      duration: AppMotion.response,
      curve: AppMotion.settle,
      builder: (context, progress, _) => builder(progress),
    );
  }
}
