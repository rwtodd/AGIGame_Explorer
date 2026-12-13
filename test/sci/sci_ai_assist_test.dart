import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/engine/ai/embedding_provider.dart';
import 'package:flutter_agigame/engine/ai/local_command_translator.dart';
import 'package:flutter_agigame/sci/engine/sci_game_engine.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import '../engine/fake_local_sidecar.dart';

/// Deterministic fake embedder: texts mentioning look/examine/gaze/see map
/// to basis e0, take/grab/get to e1, everything else to e2.
class _FakeEmbeddingProvider implements EmbeddingProvider {
  @override
  String get name => 'fake';

  @override
  String get model => 'fake-basis';

  Float32List _vectorFor(String text) {
    final t = text.toLowerCase();
    final v = Float32List(3);
    if (t.contains('look') ||
        t.contains('examine') ||
        t.contains('gaze') ||
        t.contains('see')) {
      v[0] = 1.0;
    } else if (t.contains('take') || t.contains('grab') || t.contains('get')) {
      v[1] = 1.0;
    } else {
      v[2] = 1.0;
    }
    return v;
  }

  @override
  Future<List<Float32List?>> embedTexts(List<String> texts) async =>
      texts.map(_vectorFor).toList();

  @override
  Future<ConnectionTestResult> checkHealth() async {
    final vec = _vectorFor('ping');
    return ConnectionTestResult(
      success: true,
      message: 'fake ok',
      dimensions: vec.length,
    );
  }
}

void main() {
  group('SciGameEngine AI assist', () {
    SciGameEngine? bootPq2Room1() {
      final pq2Dir = Directory('reference_games/police-quest-2');
      if (!pq2Dir.existsSync()) {
        markTestSkipped('PQ2 reference tree missing');
        return null;
      }
      final engine = SciGameEngine(
        volumeManager: SciVolumeManager.fromDirectory(pq2Dir.path),
      );
      engine.initializeGame();
      engine.restartGame();
      var inRoom = false;
      for (var t = 0; t < 120; t++) {
        engine.tick();
        if (engine.kernel.currentPic?.picNumber == 1 &&
            engine.kernel.currentSprites.isNotEmpty) {
          inRoom = true;
          break;
        }
      }
      expect(inRoom, isTrue, reason: 'should reach PQ2 room 1 after restart');
      for (var t = 0; t < 15; t++) {
        engine.tick();
      }
      return engine;
    }

    Future<void> pumpUntil(SciGameEngine engine, bool Function() cond) async {
      for (var i = 0; i < 100; i++) {
        if (cond()) return;
        await Future<void>.delayed(const Duration(milliseconds: 1));
        engine.tick();
      }
    }

    void injectFakes(SciGameEngine engine) {
      engine.sidecarManager = FakeSidecarManager();
      engine.commandTranslator =
          LocalCommandTranslator(provider: _FakeEmbeddingProvider());
    }

    test('natural input is rewritten via AI before SCI Parse', () async {
      final engine = bootPq2Room1();
      if (engine == null) return;
      addTearDown(engine.dispose);

      injectFakes(engine);
      engine.isAiEnabled = true;

      engine.submitCommand('examine the room carefully');
      await pumpUntil(engine, () => engine.lastAiTranslation != null);

      expect(engine.lastAiTranslation, isNotNull);
      expect(engine.debugSciAiCandidateCount, greaterThan(0));
      final translated = engine.lastAiTranslation!.translatedCommand;
      final firstWord = translated.split(RegExp(r'\s+')).first.toLowerCase();
      expect(
        ['look', 'gaze', 'examine', 'see'],
        contains(firstWord),
        reason: 'translated command should be a look-group phrase: $translated',
      );
      // Translation happened before Parse: kernel saw the rewritten text.
      expect(engine.kernel.lastParsedRaw, equals(translated));
      expect(engine.kernel.lastParsedWords, isNotEmpty);
    });

    test('failing sidecar falls back to raw input without translation',
        () async {
      final engine = bootPq2Room1();
      if (engine == null) return;
      addTearDown(engine.dispose);

      engine.sidecarManager = FailingSidecarManager();
      engine.commandTranslator =
          LocalCommandTranslator(provider: _FakeEmbeddingProvider());
      engine.isAiEnabled = true;

      engine.submitCommand('look');
      await pumpUntil(engine, () => engine.kernel.lastParsedRaw == 'look');

      expect(engine.lastAiTranslation, isNull);
      expect(engine.kernel.lastParsedRaw, equals('look'));
    });

    test('colon bypass and disabled AI dispatch directly', () async {
      final engine = bootPq2Room1();
      if (engine == null) return;
      addTearDown(engine.dispose);

      injectFakes(engine);

      engine.isAiEnabled = false;
      engine.submitCommand('look');
      expect(engine.kernel.lastParsedRaw, equals('look'));
      expect(engine.lastAiTranslation, isNull);

      engine.isAiEnabled = true;
      engine.submitCommand(':examine the room');
      // Give any (incorrectly started) AI path a chance to run.
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        engine.tick();
      }
      expect(engine.lastAiTranslation, isNull);
      expect(engine.kernel.lastParsedRaw, equals('examine the room'));
    });
  });
}
