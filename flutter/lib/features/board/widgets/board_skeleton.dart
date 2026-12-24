import 'package:flutter/material.dart';

import '../../../app/skeleton_bar.dart';

/// The grey outline of a board on one stage, shown while its page loads (RE534):
/// the stage chips, the stage's header and three cards, as bars. It is still on
/// purpose — a shimmer would repeat for ever.
class BoardSkeleton extends StatelessWidget {
  const BoardSkeleton({super.key = const Key('board_skeleton')});

  @override
  Widget build(BuildContext context) {
    // Taller than a short screen's body: cut off there, never overflowing.
    return const SingleChildScrollView(
      physics: NeverScrollableScrollPhysics(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The strip runs off the edge of a phone, as the real one does.
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: NeverScrollableScrollPhysics(),
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              spacing: 8,
              children: [
                _ChipPill(width: 96),
                _ChipPill(width: 80),
                _ChipPill(width: 80),
                _ChipPill(width: 96),
              ],
            ),
          ),
          _StageHeader(),
          Padding(
            padding: EdgeInsets.all(12),
            child: Column(
              spacing: 8,
              children: [
                _CardRow(titleFraction: 0.92),
                _CardRow(titleFraction: 0.75),
                _CardRow(titleFraction: 0.83),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ChipPill extends StatelessWidget {
  const _ChipPill({required this.width});

  final double width;

  @override
  Widget build(BuildContext context) =>
      SkeletonBar(height: 36, width: width, radius: 18);
}

class _StageHeader extends StatelessWidget {
  const _StageHeader();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 56,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
            ),
          ),
        ),
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16),
          child: Align(
            alignment: Alignment.centerLeft,
            child: SkeletonBar(height: 20, width: 96),
          ),
        ),
      ),
    );
  }
}

/// One card: its ref and a pill, over a title [titleFraction] of the row wide.
class _CardRow extends StatelessWidget {
  const _CardRow({required this.titleFraction});

  final double titleFraction;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
        ),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        // The 1 px border, then 12.
        padding: const EdgeInsets.all(13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            const Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                SkeletonBar(height: 14, width: 56),
                SkeletonBar(height: 20, width: 36, radius: 10),
              ],
            ),
            SkeletonBar(height: 16, fraction: titleFraction),
          ],
        ),
      ),
    );
  }
}
