import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/sci/engine/sci_game_engine.dart';
import 'package:flutter_agigame/sci/engine/sci_window_manager.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/ui/models/sci_window_overlay.dart';

/// Regression: SCI dialog buttons (DButton::track in the system
/// scripts) only activate on mouse RELEASE. The engine used to
/// post mousePress only, so buttons in game menus (e.g. Conquests
/// of Camelot's opening "Camelot Game Options" dialog) highlighted
/// but never took effect.
void main() {
  group('SCI dialog buttons', () {
    test(
        'Camelot Start New Game activates on mouse release, not press',
        () {
      final dir = Directory('reference_games/conquests-of-camelot');
      if (!dir.existsSync()) {
        markTestSkipped('Conquests of Camelot reference game missing');
        return;
      }
      final engine = SciGameEngine(
        volumeManager: SciVolumeManager.fromDirectory(dir.path),
      );
      addTearDown(engine.dispose);
      engine.initializeGame();
      engine.start();
      void pump(int n) {
        for (var i = 0; i < n; i++) {
          engine.tick();
        }
      }

      SciButtonControl? startButton() {
        final ws = engine.kernel.windowManager.windowStack;
        if (ws.isEmpty) return null;
        for (final c in ws.last.controls.whereType<SciButtonControl>()) {
          if (c.text.contains('Start New Game')) return c;
        }
        return null;
      }

      // Boot to the title, then advance to the options dialog.
      pump(800);
      for (var round = 0; round < 6 && startButton() == null; round++) {
        engine.handleKeyPress(13, ascii: 13);
        engine.handleMouseClick(const ui.Offset(160, 100));
        pump(200);
      }
      final button = startButton();
      expect(button, isNotNull,
          reason: 'Camelot options dialog with Start New Game never appeared');
      final window = engine.kernel.windowManager.windowStack.last;
      final r = button!.rect;
      final center = ui.Offset(
        window.dims.left + window.contentOffset.dx + r.left + r.width / 2,
        window.dims.top + window.contentOffset.dy + r.top + r.height / 2,
      );
      final titlePic = engine.kernel.currentPic?.picNumber;

      // Press alone must NOT activate (track waits for release).
      engine.handleMouseDown(center);
      pump(30);
      expect(startButton(), isNotNull,
          reason: 'dialog must still be open while the button is held');
      expect(engine.kernel.currentPic?.picNumber, titlePic);

      // Release inside the button activates it: game starts (pic 1).
      engine.handleMouseUp(center);
      pump(120);
      expect(engine.kernel.currentPic?.picNumber, 1,
          reason: 'Start New Game should enter Camelot (pic 1)');
      expect(startButton(), isNull,
          reason: 'options dialog should be gone after starting');
    });
  });
}
