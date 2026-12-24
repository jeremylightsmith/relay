import 'package:flutter/material.dart';

import '../../../app/skeleton_bar.dart';

/// The grey outline of a card, shown while its page loads (RE534): the stage
/// chip, the title, the tabs and the description, as bars. It is still on
/// purpose — a shimmer would repeat for ever.
class CardSkeleton extends StatelessWidget {
  const CardSkeleton({super.key = const Key('card_skeleton')});

  @override
  Widget build(BuildContext context) {
    // Taller than a short screen's body: cut off there, never overflowing.
    return const SingleChildScrollView(
      physics: NeverScrollableScrollPhysics(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(20, 20, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SkeletonBar(height: 32, width: 80, radius: 8),
                SizedBox(height: 12),
                SkeletonBar(height: 20),
                SizedBox(height: 8),
                SkeletonBar(height: 20, fraction: 0.5),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: SkeletonBar(height: 40),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(20, 8, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SkeletonBar(height: 12, width: 112),
                SizedBox(height: 12),
                SkeletonBar(height: 16),
                SizedBox(height: 12),
                SkeletonBar(height: 16, fraction: 0.75),
                SizedBox(height: 20),
                SkeletonBar(height: 16),
                SizedBox(height: 12),
                SkeletonBar(height: 16, fraction: 0.92),
                SizedBox(height: 12),
                SkeletonBar(height: 16, fraction: 0.66),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
