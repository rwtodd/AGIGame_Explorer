import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/sci/engine/sci_game_engine.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/ui/widgets/sci_debug_inspector_dialog.dart';

void main() {
  group('SciKernel currentCast (live objects)', () {
    test('PQ2 room 1 cast regs resolve to named live objects', () {
      final pq2Dir = Directory('reference_games/police-quest-2');
      if (!pq2Dir.existsSync()) {
        markTestSkipped('PQ2 reference tree missing');
        return;
      }

      final engine = SciGameEngine(
        volumeManager: SciVolumeManager.fromDirectory(pq2Dir.path),
      );
      addTearDown(engine.dispose);
      engine.initializeGame();
      engine.restartGame();

      var inRoom = false;
      for (var t = 0; t < 120; t++) {
        engine.tick();
        if (engine.kernel.currentPic?.picNumber == 1 &&
            engine.kernel.currentCast.isNotEmpty) {
          inRoom = true;
          break;
        }
      }
      expect(inRoom, isTrue, reason: 'should reach PQ2 room 1 with a cast');
      for (var t = 0; t < 10; t++) {
        engine.tick();
      }

      final cast = engine.kernel.currentCast;
      expect(cast, isNotEmpty);
      for (final reg in cast) {
        expect(engine.segManager.getObject(reg), isNotNull,
            reason: 'cast reg $reg should resolve to a live object');
      }
      final named = cast.where((reg) {
        final name = engine.segManager.getObjectName(reg);
        return name.isNotEmpty && !name.startsWith('<unknown');
      }).toList();
      expect(named, isNotEmpty,
          reason: 'at least one cast object should have a resolved name');

      // Row-model resolution used by the inspector Objects tab.
      final model = buildSciLiveObjectRows(
        engine.segManager,
        cast,
        selectors: engine.selectors,
      );
      expect(model.castRows, isNotEmpty);
      expect(model.castRows.length, cast.length);
      expect(model.castRows.any((r) => r.tappable), isTrue,
          reason: 'cast rows should deep-link to a defining script');
      expect(model.liveCount, greaterThan(0));
      expect(model.groups, isNotEmpty);

      final filtered = buildSciLiveObjectRows(
        engine.segManager,
        cast,
        selectors: engine.selectors,
        filter: 'zzz_no_such_object_zzz',
      );
      expect(filtered.castRows, isEmpty);
      expect(filtered.groups, isEmpty);
    });
  });
}
