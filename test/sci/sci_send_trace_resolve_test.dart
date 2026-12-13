import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/sci/engine/sci_game_engine.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/ui/widgets/sci_debug_inspector_dialog.dart';

void main() {
  group('resolveSciSendImplementation (Send Trace deep link)', () {
    test('PQ2 cast doit resolves through the superclass walk; bogus selector does not',
        () {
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

      final doitId = engine.selectors.findSelector('doit');
      expect(doitId, isNotNull, reason: 'doit selector should be registered');

      final first = engine.kernel.currentCast.first;
      final resolved = resolveSciSendImplementation(
        engine.segManager,
        first,
        doitId!,
      );
      expect(resolved, isNotNull,
          reason: 'doit for first cast reg $first should resolve via its class chain');
      expect(resolved!.scriptNumber, greaterThan(0));
      expect(resolved.ownerName, isNotEmpty);

      final bogus = resolveSciSendImplementation(
        engine.segManager,
        first,
        0x7FF0,
      );
      expect(bogus, isNull,
          reason: 'bogus selector id should not resolve to any method');
    });
  });
}
