import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:relay_mobile/app/tabs.dart';
import 'package:relay_mobile/features/board/board_prefs.dart';
import 'package:relay_mobile/features/board/board_stage_memory.dart';
import 'package:relay_mobile/features/board/last_place.dart';

ProviderContainer containerWith({
  required BoardStageStore stages,
  BoardPrefs? prefs,
  LastPlaceStore? lastPlace,
}) {
  final c = ProviderContainer(
    overrides: [
      boardStageStoreProvider.overrideWithValue(stages),
      boardPrefsProvider.overrideWithValue(prefs ?? InMemoryBoardPrefs()),
      lastPlaceStoreProvider.overrideWithValue(
        lastPlace ?? InMemoryLastPlaceStore(),
      ),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

/// Holds the launch-time read until the test releases it with the map to
/// return — the only way to make a record land *before* the Keychain answers.
class _HeldStore extends InMemoryBoardStageStore {
  final gate = Completer<Map<String, BoardStageEntry>>();

  @override
  Future<Map<String, BoardStageEntry>> read() => gate.future;
}

/// The RE452 place that still carries a stage.
const _legacyPlace = LastPlace(
  tab: AppTab.board,
  cardRef: 'RE1',
  legacyStage: (stageId: 5, stageName: 'Spec'),
);

void main() {
  group('BoardStageMemory', () {
    Future<(ProviderContainer, InMemoryBoardStageStore)> restored() async {
      final store = InMemoryBoardStageStore({
        'relay': (stageId: 12, stageName: 'Spec'),
      });
      final c = containerWith(
        stages: store,
        prefs: InMemoryBoardPrefs('relay'),
      );
      await c.read(boardStageMemoryProvider.notifier).ready;
      return (c, store);
    }

    test('1 · restores each board\'s remembered stage', () async {
      final (c, _) = await restored();

      final state = c.read(boardStageMemoryProvider);
      expect(state.restored, isTrue);
      expect(state.forBoard('relay'), (stageId: 12, stageName: 'Spec'));
      expect(state.forBoard('mkt'), isNull);
    });

    test('2 · recording a new board adds its entry', () async {
      final (c, store) = await restored();

      await c.read(boardStageMemoryProvider.notifier).record('mkt', 7, 'Doing');

      const expected = {
        'relay': (stageId: 12, stageName: 'Spec'),
        'mkt': (stageId: 7, stageName: 'Doing'),
      };
      expect(c.read(boardStageMemoryProvider).stages, expected);
      expect(store.stages, expected);
    });

    test('3 · recording a known board replaces only its entry', () async {
      final (c, _) = await restored();
      final memory = c.read(boardStageMemoryProvider.notifier);
      await memory.record('mkt', 7, 'Doing');

      await memory.record('relay', 30, 'Code');

      final state = c.read(boardStageMemoryProvider);
      expect(state.forBoard('relay'), (stageId: 30, stageName: 'Code'));
      expect(state.forBoard('mkt'), (stageId: 7, stageName: 'Doing'));
    });

    test('4 · clear forgets every board', () async {
      final (c, store) = await restored();
      final memory = c.read(boardStageMemoryProvider.notifier);
      await memory.record('mkt', 7, 'Doing');

      await memory.clear();

      final state = c.read(boardStageMemoryProvider);
      expect(state.stages, isEmpty);
      expect(state.restored, isTrue);
      expect(store.stages, isEmpty);
    });

    test('5 · a record made before the launch read lands wins, and the rest '
        'merge in', () async {
      final store = _HeldStore();
      final c = containerWith(
        stages: store,
        prefs: InMemoryBoardPrefs('relay'),
      );
      final memory = c.read(boardStageMemoryProvider.notifier);

      await memory.record('relay', 5, 'Spec');
      store.gate.complete({
        'relay': (stageId: 9, stageName: 'Code'),
        'mkt': (stageId: 7, stageName: 'Doing'),
      });
      await pumpEventQueue();

      const expected = {
        'relay': (stageId: 5, stageName: 'Spec'),
        'mkt': (stageId: 7, stageName: 'Doing'),
      };
      expect(c.read(boardStageMemoryProvider).stages, expected);
      expect(c.read(boardStageMemoryProvider).restored, isTrue);
      expect(store.stages, expected);
    });
  });

  group('decode / encode', () {
    test('6 · anything unreadable decodes to nothing, a bad entry is '
        'skipped', () {
      expect(BoardStageMemory.decode(null), <String, BoardStageEntry>{});
      expect(BoardStageMemory.decode('not json'), <String, BoardStageEntry>{});
      expect(BoardStageMemory.decode('[1,2]'), <String, BoardStageEntry>{});
      expect(
        BoardStageMemory.decode(
          '{"relay":{"stage_id":"x","stage_name":"Spec"},'
          '"mkt":{"stage_id":7,"stage_name":"Doing"}}',
        ),
        {'mkt': (stageId: 7, stageName: 'Doing')},
      );
    });

    test('6 · round-trips through the Keychain JSON shape', () {
      const m = {'relay': (stageId: 12, stageName: 'Spec')};

      expect(
        BoardStageMemory.encode(m),
        '{"relay":{"stage_id":12,"stage_name":"Spec"}}',
      );
      expect(BoardStageMemory.decode(BoardStageMemory.encode(m)), m);
    });
  });

  test('SecureBoardStageStore degrades to nothing when the platform is '
      'unavailable', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // `flutter test` has no Keychain platform channel: every method must
    // swallow the error, or the router's splash hold never ends.
    final store = SecureBoardStageStore();

    await store.write({'relay': (stageId: 1, stageName: 'Spec')});
    expect(await store.read(), <String, BoardStageEntry>{});
    await store.clear();
  });

  group('the RE452 migration', () {
    test('7 · adopts the legacy stage for the current board, once, and drops '
        'it from the last place', () async {
      final stages = InMemoryBoardStageStore();
      final lastPlace = InMemoryLastPlaceStore(_legacyPlace);
      final c = containerWith(
        stages: stages,
        prefs: InMemoryBoardPrefs('relay'),
        lastPlace: lastPlace,
      );

      await c.read(boardStageMemoryProvider.notifier).ready;

      expect(c.read(boardStageMemoryProvider).forBoard('relay'), (
        stageId: 5,
        stageName: 'Spec',
      ));
      expect(stages.stages, {'relay': (stageId: 5, stageName: 'Spec')});
      expect(
        lastPlace.place,
        const LastPlace(tab: AppTab.board, cardRef: 'RE1'),
      );
      expect(c.read(lastPlaceProvider.notifier).takeLegacyStage(), isNull);
    });

    test('8 · never overwrites the board\'s own entry', () async {
      final c = containerWith(
        stages: InMemoryBoardStageStore({
          'relay': (stageId: 9, stageName: 'Code'),
        }),
        prefs: InMemoryBoardPrefs('relay'),
        lastPlace: InMemoryLastPlaceStore(_legacyPlace),
      );

      await c.read(boardStageMemoryProvider.notifier).ready;

      expect(c.read(boardStageMemoryProvider).forBoard('relay'), (
        stageId: 9,
        stageName: 'Code',
      ));
    });

    test('9 · with no board, adopts nothing but still drops the legacy '
        'stage', () async {
      final lastPlace = InMemoryLastPlaceStore(_legacyPlace);
      final c = containerWith(
        stages: InMemoryBoardStageStore(),
        prefs: InMemoryBoardPrefs(),
        lastPlace: lastPlace,
      );

      await c.read(boardStageMemoryProvider.notifier).ready;

      expect(c.read(boardStageMemoryProvider).stages, isEmpty);
      expect(lastPlace.place, isNotNull);
      expect(lastPlace.place!.legacyStage, isNull);
    });
  });
}
