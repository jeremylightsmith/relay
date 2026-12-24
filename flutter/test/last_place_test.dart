import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:relay_mobile/app/tabs.dart';
import 'package:relay_mobile/features/board/last_place.dart';

ProviderContainer containerWith(LastPlaceStore store) {
  final c = ProviderContainer(
    overrides: [lastPlaceStoreProvider.overrideWithValue(store)],
  );
  addTearDown(c.dispose);
  return c;
}

/// Holds the launch-time read until the test releases it — the only way to
/// make a write land *before* the Keychain answers.
class _SlowStore extends InMemoryLastPlaceStore {
  _SlowStore(super.place);

  final gate = Completer<void>();

  @override
  Future<LastPlace?> read() async {
    final stored = place;
    await gate.future;
    return stored;
  }
}

void main() {
  group('LastPlace', () {
    test('round-trips through JSON with the exact keys', () {
      const place = LastPlace(tab: AppTab.board, cardRef: 'RE440');

      final json = place.toJson();

      expect(json, {'tab': 'board', 'card_ref': 'RE440'});
      expect(LastPlace.fromJson(json), place);
      expect(LastPlace.fromJson(json).hashCode, place.hashCode);
    });

    test('10 · fromJson reads an RE452 stage as the legacy stage, and toJson '
        'never writes it back', () {
      final place = LastPlace.fromJson({
        'tab': 'board',
        'stage_id': 5,
        'stage_name': 'Spec',
        'card_ref': 'RE1',
      });

      expect(
        place,
        const LastPlace(
          tab: AppTab.board,
          cardRef: 'RE1',
          legacyStage: (stageId: 5, stageName: 'Spec'),
        ),
      );
      expect(place!.toJson(), {'tab': 'board', 'card_ref': 'RE1'});
      expect(
        LastPlace.fromJson({'tab': 'board', 'stage_id': '5'})!.legacyStage,
        isNull,
      );
    });

    test('fromJson rejects anything without a known tab', () {
      for (final bad in <Object?>[
        null,
        'garbage',
        <String, Object?>{},
        {'tab': 'inbox'},
      ]) {
        expect(LastPlace.fromJson(bad), isNull, reason: '$bad');
      }
    });

    test('fromJson reads a wrong-typed optional field as null', () {
      expect(
        LastPlace.fromJson({'tab': 'settings', 'card_ref': 7}),
        const LastPlace(tab: AppTab.settings),
      );
    });
  });

  test(
    'SecureLastPlaceStore degrades to null when the platform is unavailable',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      // `flutter test` has no Keychain platform channel: every method must
      // swallow the error — a storage hiccup means "nothing remembered".
      final store = SecureLastPlaceStore();

      await store.write(const LastPlace(tab: AppTab.board, cardRef: 'RE1'));
      expect(await store.read(), isNull);
      await store.clear();
    },
  );

  group('LastPlaceController', () {
    test('restores the remembered place and hands the launch place out '
        'once', () async {
      final c = containerWith(
        InMemoryLastPlaceStore(const LastPlace(tab: AppTab.settings)),
      );

      expect(c.read(lastPlaceProvider).restored, isFalse);
      await c.read(lastPlaceProvider.notifier).ready;

      final s = c.read(lastPlaceProvider);
      expect(s.restored, isTrue);
      expect(s.place, const LastPlace(tab: AppTab.settings));
      final controller = c.read(lastPlaceProvider.notifier);
      expect(
        controller.takeLaunchPlace(),
        const LastPlace(tab: AppTab.settings),
      );
      expect(controller.takeLaunchPlace(), isNull);
    });

    test('11 · each mutation keeps exactly what it should', () async {
      final store = InMemoryLastPlaceStore(
        const LastPlace(tab: AppTab.board, cardRef: 'RE1'),
      );
      final c = containerWith(store);
      final controller = c.read(lastPlaceProvider.notifier);
      await controller.ready;
      LastPlace? place() => c.read(lastPlaceProvider).place;

      await controller.recordTab(AppTab.needsYou);
      expect(place(), const LastPlace(tab: AppTab.needsYou));

      await controller.recordBoardCard('RE2');
      expect(place(), const LastPlace(tab: AppTab.board, cardRef: 'RE2'));

      await controller.forgetCard();
      expect(place(), const LastPlace(tab: AppTab.board));
      expect(store.place, const LastPlace(tab: AppTab.board));

      await controller.forget();
      expect(place(), isNull);
      expect(store.place, isNull);
    });

    test('keeps an RE452 stage aside, hands it out once, and rewrites the '
        'stored place without it', () async {
      final store = InMemoryLastPlaceStore(
        const LastPlace(
          tab: AppTab.board,
          cardRef: 'RE1',
          legacyStage: (stageId: 5, stageName: 'Spec'),
        ),
      );
      final c = containerWith(store);
      final controller = c.read(lastPlaceProvider.notifier);
      await controller.ready;
      const plain = LastPlace(tab: AppTab.board, cardRef: 'RE1');

      expect(c.read(lastPlaceProvider).place, plain);
      expect(controller.takeLaunchPlace(), plain);
      expect(controller.takeLegacyStage(), (stageId: 5, stageName: 'Spec'));
      await pumpEventQueue();
      expect(store.place, plain);
      expect(controller.takeLegacyStage(), isNull);
    });

    test('forget drops the RE452 stage too', () async {
      final store = InMemoryLastPlaceStore(
        const LastPlace(
          tab: AppTab.board,
          legacyStage: (stageId: 5, stageName: 'Spec'),
        ),
      );
      final c = containerWith(store);
      final controller = c.read(lastPlaceProvider.notifier);
      await controller.ready;

      await controller.forget();

      expect(controller.takeLegacyStage(), isNull);
      expect(store.place, isNull);
    });

    test('a write made before the launch read lands wins over it, but the '
        'launch place is still what was read', () async {
      const stored = LastPlace(tab: AppTab.board, cardRef: 'RE9');
      final store = _SlowStore(stored);
      final c = containerWith(store);
      final controller = c.read(lastPlaceProvider.notifier);

      await controller.recordTab(AppTab.settings);
      store.gate.complete();
      await pumpEventQueue();

      expect(c.read(lastPlaceProvider).place!.tab, AppTab.settings);
      expect(c.read(lastPlaceProvider).restored, isTrue);
      expect(controller.takeLaunchPlace(), stored);
    });

    test(
      'forget before the launch read lands drops the launch place',
      () async {
        final store = _SlowStore(
          const LastPlace(tab: AppTab.board, cardRef: 'RE9'),
        );
        final c = containerWith(store);
        final controller = c.read(lastPlaceProvider.notifier);

        await controller.forget();
        store.gate.complete();
        await pumpEventQueue();

        expect(c.read(lastPlaceProvider).place, isNull);
        expect(controller.takeLaunchPlace(), isNull);
      },
    );
  });
}
