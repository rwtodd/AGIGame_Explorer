// Diagnostic probe: prints are the deliverable, so avoid_print is silenced.
// ignore_for_file: avoid_print
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/sci/engine/sci_game_engine.dart';
import 'package:flutter_agigame/sci/engine/sci_kernel.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import '../support/reference_games.dart';

const _qfg2Path = 'reference_games/quest-for-glory-2';

String _topStubHits(SciKernel kernel) {
  final hits = kernel.topStubHits(15);
  if (hits.isEmpty) return '(none)';
  return hits
      .map((h) => '0x${h.id.toRadixString(16)} ${h.name} x${h.hits}')
      .join(', ');
}

String _firstFrames(StackTrace st, [int n = 8]) =>
    st.toString().split('\n').take(n).join('\n');

void main() {
  group('QFG2 boot diagnostic', () {
    test('TEST 1 decompress sweep: every resource in QFG2 map decompresses',
        () {
      if (skipIfPathMissing(_qfg2Path)) return;

      final vm = SciVolumeManager.fromDirectory(_qfg2Path);
      addTearDown(vm.close);

      final map = vm.resourceMap;
      print('[QFG2-DIAG T1] usesPostSci01Compression='
          '${vm.usesPostSci01Compression} map.length=${map.length} '
          'rawRecordCount=${map.rawRecordCount} '
          'duplicateCount=${map.duplicateCount} '
          'allEntries=${map.allEntries.length}');

      final failures = <String>[];
      var decompressedCount = 0;
      for (final entry in map.allEntries) {
        try {
          final data = vm.getResourceById(entry.id);
          if (data.isEmpty) {
            failures.add('${entry.id}: empty resource (0 bytes)');
          } else {
            decompressedCount++;
          }
        } catch (e) {
          failures.add('${entry.id}: $e');
        }
      }

      print('[QFG2-DIAG T1] total=${map.allEntries.length} '
          'decompressedOk=$decompressedCount failures=${failures.length}');
      for (final f in failures.take(20)) {
        print('[QFG2-DIAG T1] FAILURE $f');
      }
      if (failures.length > 20) {
        print('[QFG2-DIAG T1] ... and ${failures.length - 20} more failures');
      }

      expect(failures, isEmpty, reason: 'QFG2 decompress failures (see '
          'prints above): ${failures.take(20).join('; ')}');
    });

    test('TEST 2 parser vocab: engine loads QFG2 word list (vocab.900)', () {
      if (skipIfPathMissing(_qfg2Path)) return;

      // QFG2 has no VOCAB.000; SCI1 keeps parser words in VOCAB.900.
      // The engine must fall back to it or every word fails Parse.
      final engine = SciGameEngine(
        volumeManager: SciVolumeManager.fromDirectory(_qfg2Path),
      );
      try {
        engine.initializeGame();
        final vocab = engine.kernel.vocab;
        print('[QFG2-DIAG T2] kernel.vocab=${vocab == null ? 'null' : 'loaded'} '
            'wordCount=${vocab?.wordCount} groupCount=${vocab?.groupCount}');
        expect(vocab, isNotNull,
            reason: 'engine loaded no parser vocab for QFG2');
        expect(vocab!.wordCount, greaterThan(100));
        // Probe representative words/groups (diagnostic visibility).
        for (final w in ['look', 'take', 'open', 'hero', 'cast', 'talk']) {
          print('[QFG2-DIAG T2] lookup($w)=${vocab.lookup(w)?.length}');
        }
        for (var g = 1; g <= 8; g++) {
          print('[QFG2-DIAG T2] group $g text=${vocab.getWordGroupText(g)}');
        }
        // At least one common verb must resolve for Parse to work.
        final anyVerb = ['look', 'take', 'open', 'cast', 'talk']
            .any((w) => vocab.lookup(w) != null);
        expect(anyVerb, isTrue,
            reason: 'no common verb resolves in the loaded vocab');
      } finally {
        engine.dispose();
      }
    });

    test('TEST 3 engine start+600 ticks boots and settles on title', () {
      if (skipIfPathMissing(_qfg2Path)) return;

      final engine = SciGameEngine(
        volumeManager: SciVolumeManager.fromDirectory(_qfg2Path),
      );

      var reachedRoom = false;
      var ticksTaken = 0;
      Object? thrown;
      StackTrace? thrownStack;

      try {
        engine.initializeGame();
        // start() sends Game.play: (tick() alone never boots); the
        // VM yields on Animate, so this returns, then ticks pump it.
        engine.start();
        final picSequence = <int>[];
        for (var t = 0; t < 600; t++) {
          engine.tick();
          ticksTaken = t + 1;
          final pic = engine.kernel.currentPic?.picNumber;
          if (pic != null && (picSequence.isEmpty || picSequence.last != pic)) {
            picSequence.add(pic);
          }
          if (pic != null) reachedRoom = true;
        }
        print('[QFG2-DIAG T3] picSequence=$picSequence');
        print('[QFG2-DIAG T3] ticksTaken=$ticksTaken reachedRoom=$reachedRoom '
            'pic=${engine.kernel.currentPic?.picNumber} '
            'sprites=${engine.kernel.currentSprites.length} '
            'spriteViews=${engine.kernel.currentSprites.map((s) => s.viewNumber).toList()} '
            'stubHitTotal=${engine.kernel.stubHitTotal} '
            'topStubHits=${_topStubHits(engine.kernel)}');
      } catch (e, st) {
        thrown = e;
        thrownStack = st;
        print('[QFG2-DIAG T3] initializeGame/tick threw: $e\n'
            '${_firstFrames(st)}');
        // Facts reachable before the throw, if any.
        try {
          print('[QFG2-DIAG T3] at throw: ticksTaken=$ticksTaken '
              'pic=${engine.kernel.currentPic?.picNumber} '
              'sprites=${engine.kernel.currentSprites.length} '
              'stubHitTotal=${engine.kernel.stubHitTotal} '
              'topStubHits=${_topStubHits(engine.kernel)}');
        } catch (_) {}
      } finally {
        try {
          engine.dispose();
        } catch (_) {}
      }

      if (thrown != null) {
        fail('QFG2 engine tick probe threw: $thrown\n'
            'ticksTaken=$ticksTaken reachedRoom=$reachedRoom\n'
            '${_firstFrames(thrownStack ?? StackTrace.current)}');
      }

      // Boot reaches the title flow's first drawn pic. Reaching a
      // walkable room additionally needs title-screen input, which
      // this probe does not synthesize yet (sprites are print-only).
      expect(reachedRoom, isTrue,
          reason: 'QFG2 should draw a pic within 600 ticks of start; '
              'ticksTaken=$ticksTaken');
    });

    test('TEST 4 title flow responds to a mouse click (sprites appear)', () {
      if (skipIfPathMissing(_qfg2Path)) return;

      final engine = SciGameEngine(
        volumeManager: SciVolumeManager.fromDirectory(_qfg2Path),
      );
      try {
        engine.initializeGame();
        engine.start();
        final pics = <int>[];
        void pump(int n) {
          for (var t = 0; t < n; t++) {
            engine.tick();
            final pic = engine.kernel.currentPic?.picNumber;
            if (pic != null && (pics.isEmpty || pics.last != pic)) {
              pics.add(pic);
            }
          }
        }

        pump(300);
        expect(pics, isNotEmpty, reason: 'title pic never drew');

        // Enter, settle, then a center click: observed to advance
        // the title flow to an interactive screen with cast
        // sprites (pic 765, view-765 cast).
        engine.handleKeyPress(13, ascii: 13);
        pump(300);
        engine.handleMouseClick(const ui.Offset(160, 100));
        pump(300);
        print('[QFG2-DIAG T4] pics=$pics '
            'sprites=${engine.kernel.currentSprites.length} '
            'views=${engine.kernel.currentSprites.map((s) => s.viewNumber).toList()} '
            'stubHitTotal=${engine.kernel.stubHitTotal} '
            'topStubHits=${_topStubHits(engine.kernel)}');
        expect(pics.length, greaterThan(1),
            reason: 'click did not advance past the title pic');
        expect(engine.kernel.currentSprites, isNotEmpty,
            reason: 'no cast sprites on the post-title screen');
      } finally {
        engine.dispose();
      }
    });
  });
}
