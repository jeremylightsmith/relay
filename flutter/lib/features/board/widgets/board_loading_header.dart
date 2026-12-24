import 'package:flutter/material.dart';

import '../../boards/board_switcher.dart';

/// The native `<board> ▾` title over a board whose page isn't there yet (RE534).
/// It stands in for the page's own large-title header and, like it, opens the
/// board switcher. No Back: the switcher and the tab bar are the way out.
class BoardLoadingHeader extends StatelessWidget {
  const BoardLoadingHeader({super.key = const Key('board_loading_header')});

  static const double _fontSize = 34;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Align(
        alignment: Alignment.centerLeft,
        heightFactor: 1,
        // The web header's row height (--m-target), also a full tap target.
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          // …and its 41 px title line, so nothing moves when the page takes over.
          child: DefaultTextStyle.merge(
            style: const TextStyle(height: 41 / _fontSize),
            child: const BoardSwitcherTitle(fontSize: _fontSize),
          ),
        ),
      ),
    );
  }
}
