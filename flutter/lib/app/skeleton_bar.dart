import 'package:flutter/material.dart';

/// One grey bar of a loading outline (RE534) — daisyUI's `skeleton`, without the
/// shimmer — [width] wide, or [fraction] of the space it is in.
class SkeletonBar extends StatelessWidget {
  const SkeletonBar({
    super.key,
    required this.height,
    this.width,
    this.fraction = 1,
    this.radius = 12,
  });

  final double height;
  final double? width;
  final double fraction;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final bar = SizedBox(
      height: height,
      width: width,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(radius),
        ),
      ),
    );
    if (width != null) return bar;
    return FractionallySizedBox(
      alignment: Alignment.centerLeft,
      widthFactor: fraction,
      child: bar,
    );
  }
}
