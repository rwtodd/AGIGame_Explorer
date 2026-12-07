// GetSaveDir (0x68) regression: the kernel used to register it as a
// `_kStub` returning 0. Scripts that poll the returned directory
// (QFG2, KQ1-SCI at startRoom) then spin forever: hundreds of
// thousands of stub hits in a 2000-tick boot, VM frozen in place, no
// sound ever reached. ScummVM's `kGetSaveDir` returns a pointer to
// the save-directory string (`s->_segMan->getSaveDirPtr()`), so the
// kernel must return a readable string pointer instead of 0.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/sci/engine/sci_game_engine.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';

void main() {
  group('SciKernel GetSaveDir (0x68)', () {
    test('returns the game directory as a readable string pointer', () {
      final dir = Directory('reference_games/police-quest-2');
      if (!dir.existsSync()) {
        markTestSkipped('PQ2 reference tree missing');
        return;
      }
      final vol = SciVolumeManager.fromDirectory(dir.path);
      addTearDown(vol.close);
      final engine = SciGameEngine(volumeManager: vol);
      addTearDown(engine.dispose);
      engine.initializeGame();

      final vm = engine.vm;
      final first = engine.kernel.call(vm, 0x68, 0, []);
      expect(first.isPointer, isTrue,
          reason: 'GetSaveDir must return a string pointer, not 0');
      final text = engine.segManager.getString(first);
      expect(text, isNotEmpty);
      expect(text, contains('police-quest-2'));

      // Stable-buffer semantics (ScummVM's single save-dir buffer):
      // repeated calls return the same pointer.
      final second = engine.kernel.call(vm, 0x68, 0, []);
      expect(second.segment, first.segment);
      expect(second.offset, first.offset);
      expect(engine.segManager.getString(second), text);

      // 0x68 must no longer count as a stub hit.
      expect(engine.kernel.stubHitCounts.containsKey(0x68), isFalse);
    });

    test('engine boot no longer spins on GetSaveDir', () {
      final dir = Directory('reference_games/quest-for-glory-2');
      if (!dir.existsSync()) {
        markTestSkipped('QFG2 reference tree missing');
        return;
      }
      final vol = SciVolumeManager.fromDirectory(dir.path);
      addTearDown(vol.close);
      final engine = SciGameEngine(volumeManager: vol);
      addTearDown(engine.dispose);
      engine.initializeGame();
      engine.start();
      for (var i = 0; i < 30; i++) {
        engine.tick();
      }
      // Pre-fix runs accumulated >100k GetSaveDir stub hits in this
      // window; post-fix the kernel must never route 0x68 to the stub.
      expect(engine.kernel.stubHitCounts[0x68] ?? 0, 0);
    });
  });
}
