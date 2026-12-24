// RE534: every board remembers its own stage. One Keychain item maps each
// board's slug to the stage page its Board tab last settled on, so the Board
// tab, the board switcher and a cold launch each reopen a board where the user
// left it. Cleared with the rest of the session on sign-out. Replaces RE452's
// single remembered stage on LastPlace, which is migrated in once.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../boards/current_board.dart';
import 'last_place.dart';

/// One board's remembered stage page.
typedef BoardStageEntry = ({int stageId, String stageName});

/// Every board's remembered stage, persisted across launches.
abstract class BoardStageStore {
  /// The stored stages, or nothing when none are stored — or the read failed.
  Future<Map<String, BoardStageEntry>> read();
  Future<void> write(Map<String, BoardStageEntry> stages);
  Future<void> clear();
}

/// The iOS Keychain, via flutter_secure_storage — SecureLastPlaceStore's
/// options and failure posture: every method swallows platform errors and
/// [read] returns nothing on failure, so a Keychain hiccup degrades to "nothing
/// remembered", never a crash. `flutter test` has no platform channel, so this
/// also keeps the router's splash hold from waiting forever in widget tests
/// that do not override [boardStageStoreProvider].
class SecureBoardStageStore implements BoardStageStore {
  SecureBoardStageStore([FlutterSecureStorage? storage])
    : _storage = storage ?? const FlutterSecureStorage();

  static const key = 'relay_board_stages';
  static const _iosOptions = IOSOptions(
    accessibility: KeychainAccessibility.first_unlock,
  );

  final FlutterSecureStorage _storage;

  @override
  Future<Map<String, BoardStageEntry>> read() async {
    try {
      final raw = await _storage.read(key: key, iOptions: _iosOptions);
      return BoardStageMemory.decode(raw);
    } catch (e) {
      debugPrint('[board-stages] read failed: $e');
      return {};
    }
  }

  @override
  Future<void> write(Map<String, BoardStageEntry> stages) async {
    try {
      await _storage.write(
        key: key,
        value: BoardStageMemory.encode(stages),
        iOptions: _iosOptions,
      );
    } catch (e) {
      debugPrint('[board-stages] write failed: $e');
    }
  }

  @override
  Future<void> clear() async {
    try {
      await _storage.delete(key: key, iOptions: _iosOptions);
    } catch (e) {
      debugPrint('[board-stages] clear failed: $e');
    }
  }
}

/// Tests.
class InMemoryBoardStageStore implements BoardStageStore {
  InMemoryBoardStageStore([Map<String, BoardStageEntry>? stages])
    : _stages = {...?stages};

  Map<String, BoardStageEntry> _stages;

  /// The stored stages, for assertions.
  Map<String, BoardStageEntry> get stages => _stages;

  @override
  Future<Map<String, BoardStageEntry>> read() async => {..._stages};

  @override
  Future<void> write(Map<String, BoardStageEntry> stages) async {
    _stages = {...stages};
  }

  @override
  Future<void> clear() async {
    _stages = {};
  }
}

final boardStageStoreProvider = Provider<BoardStageStore>(
  (ref) => SecureBoardStageStore(),
);

/// Every board's remembered stage. [restored] is false only until the
/// launch-time Keychain read (and the RE452 migration) lands, or the first
/// explicit record/clear.
@immutable
class BoardStageMemoryState {
  const BoardStageMemoryState({this.stages = const {}, this.restored = false});

  final Map<String, BoardStageEntry> stages;
  final bool restored;

  /// [slug]'s remembered stage, or null for a board never settled on.
  BoardStageEntry? forBoard(String slug) => stages[slug];
}

/// Owns every board's remembered stage: the launch read, the one-shot RE452
/// migration, and every record and clear. The LastPlaceController shape.
class BoardStageMemory extends Notifier<BoardStageMemoryState> {
  Completer<void> _ready = Completer<void>();

  /// Set by any explicit record/clear: one made while the launch read is still
  /// in flight must survive it landing.
  bool _touched = false;

  /// Set by [clear]: a launch read that lands afterwards must not resurrect
  /// what was cleared.
  bool _cleared = false;

  @override
  BoardStageMemoryState build() {
    _ready = Completer<void>();
    _touched = false;
    _cleared = false;
    _restore();
    return const BoardStageMemoryState();
  }

  BoardStageStore get _store => ref.read(boardStageStoreProvider);

  /// Completes once the launch read (and migration) landed, or the first
  /// explicit record or clear, whichever comes first.
  Future<void> get ready => _ready.future;

  Future<void> _restore() async {
    final read = await _store.read();
    if (!ref.mounted) return;
    // The RE452 hand-off needs the last place read and the current board.
    // Neither provider reads this one, so awaiting them cannot cycle.
    await ref.read(lastPlaceProvider.notifier).ready;
    if (!ref.mounted) return;
    await ref.read(currentBoardProvider.notifier).ready;
    if (!ref.mounted) return;

    final legacy = ref.read(lastPlaceProvider.notifier).takeLegacyStage();
    if (_cleared) return _markReady();

    // A record made before the read landed wins; the rest merge in under it.
    final stages = {...read, ...state.stages};
    var dirty = _touched;
    final slug = ref.read(currentBoardProvider).slug;
    if (legacy != null && slug != null && !stages.containsKey(slug)) {
      stages[slug] = legacy;
      dirty = true;
    }
    state = BoardStageMemoryState(stages: stages, restored: true);
    _markReady();
    if (dirty) await _store.write(stages);
  }

  void _markReady() {
    if (!_ready.isCompleted) _ready.complete();
  }

  /// [slug]'s Board tab settled on [stageId]'s page.
  Future<void> record(String slug, int stageId, String stageName) async {
    _touched = true;
    final stages = {
      ...state.stages,
      slug: (stageId: stageId, stageName: stageName),
    };
    state = BoardStageMemoryState(stages: stages, restored: true);
    _markReady();
    await _store.write(stages);
  }

  /// Forget every board's stage (sign-out, dead session).
  Future<void> clear() async {
    _touched = true;
    _cleared = true;
    state = const BoardStageMemoryState(restored: true);
    _markReady();
    await _store.clear();
  }

  /// The Keychain JSON —
  /// `{"<slug>": {"stage_id": <int>, "stage_name": "<String>"}}` — as stages. Anything unreadable is nothing remembered; an
  /// entry with a wrong-typed field is skipped, the rest kept.
  static Map<String, BoardStageEntry> decode(String? raw) {
    if (raw == null) return {};
    final Object? json;
    try {
      json = jsonDecode(raw);
    } on FormatException {
      return {};
    }
    if (json is! Map) return {};
    final stages = <String, BoardStageEntry>{};
    for (final MapEntry(:key, :value) in json.entries) {
      if (key is! String || value is! Map) continue;
      final stageId = value['stage_id'];
      final stageName = value['stage_name'];
      if (stageId is! int || stageName is! String) continue;
      stages[key] = (stageId: stageId, stageName: stageName);
    }
    return stages;
  }

  /// [stages] as the Keychain JSON [decode] reads.
  static String encode(Map<String, BoardStageEntry> stages) => jsonEncode({
    for (final MapEntry(:key, :value) in stages.entries)
      key: {'stage_id': value.stageId, 'stage_name': value.stageName},
  });
}

final boardStageMemoryProvider =
    NotifierProvider<BoardStageMemory, BoardStageMemoryState>(
      BoardStageMemory.new,
    );
