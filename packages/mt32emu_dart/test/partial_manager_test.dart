import 'dart:typed_data';

import 'package:mt32emu_dart/src/enumerations.dart';
import 'package:mt32emu_dart/src/partial.dart';
import 'package:mt32emu_dart/src/partial_context.dart';
import 'package:mt32emu_dart/src/partial_manager.dart';
import 'package:mt32emu_dart/src/part.dart';
import 'package:mt32emu_dart/src/poly.dart';
import 'package:mt32emu_dart/src/report_handler.dart';
import 'package:mt32emu_dart/src/structures.dart';
import 'package:test/test.dart';

/// Minimal SynthContext with a real MemParams buffer, 4 partials and
/// 9 real Parts. Mirrors the fakes in the envelope tests.
class FakeSynth extends SynthContext {
  final MemParams ram = MemParams(Uint8List(MemParams.size), 0);
  final MemParams defaults = MemParams(Uint8List(MemParams.size), 0);
  final ControlROMFeatureSet features = ControlROMFeatureSet();
  late final ControlROMMap romMap = ControlROMMap(featureSet: features);

  static const int partialCount = 4;

  List<Part> _parts = <Part>[];
  PartialManager? _manager;
  final ReportHandler _reportHandler = ReportHandler();

  @override
  Poly? abortingPoly;

  @override
  SystemParam get system => ram.system;
  @override
  MemParams get mt32ram => ram;
  @override
  MemParams get mt32default => defaults;
  @override
  ControlROMFeatureSet get controlROMFeatures => features;
  @override
  ControlROMMap get controlROMMap => romMap;
  @override
  List<PCMWaveEntry> get pcmWaves => const <PCMWaveEntry>[];
  @override
  Int16List get pcmROMData => Int16List(0);
  @override
  PartialManager get partialManager => _manager!;
  @override
  ReportHandler get reportHandler => _reportHandler;
  @override
  List<Part> get parts => _parts;
  @override
  Part? getPart(int partNum) => _parts[partNum];
  @override
  bool isAbortingPoly() => abortingPoly != null;
  @override
  int getPartialCount() => partialCount;
  @override
  bool isNiceAmpRampEnabled() => false;
  @override
  bool isNicePanningEnabled() => false;
  @override
  bool isNicePartialMixingEnabled() => false;
  @override
  bool get reversedStereoEnabled => false;
  @override
  int getMasterTunePitchDelta() => 0;
  @override
  int nextTvpJitter() => 0;
  @override
  void newTimbreSet(int partNum) {}
  @override
  void rhythmNotePlayed() {}
  @override
  void voicePartStateChanged(int partNum, bool activated) {}

  /// Builds the 9 real Parts, then the real PartialManager, and wires
  /// the manager back in (Partial.deactivate() reaches it via synth).
  PartialManager buildManager() {
    _parts = List<Part>.generate(9, (i) => Part(this, i));
    final manager = PartialManager(this);
    _manager = manager;
    return manager;
  }
}

void main() {
  group('PartialManager', () {
    late FakeSynth synth;
    late PartialManager manager;

    setUp(() {
      synth = FakeSynth();
      manager = synth.buildManager();
    });

    test('allocPartial exhausts at the partial count', () {
      expect(manager.getFreePartialCount(), 4);
      final allocated = <Partial>[];
      for (var i = 0; i < 4; i++) {
        final partial = manager.allocPartial(0);
        expect(partial, isNotNull);
        expect(partial!.isActive(), isTrue);
        expect(partial.getOwnerPart(), 0);
        allocated.add(partial);
      }
      expect(manager.getFreePartialCount(), 0);
      expect(manager.allocPartial(0), isNull);
      // All four slots are distinct Partials.
      expect(allocated.toSet().length, 4);
    });

    test('partialDeactivated returns the partial to the pool', () {
      final partial = manager.allocPartial(2)!;
      var index = -1;
      for (var i = 0; i < FakeSynth.partialCount; i++) {
        if (identical(manager.getPartial(i), partial)) index = i;
      }
      expect(index, inInclusiveRange(0, 3));
      expect(manager.getFreePartialCount(), 3);

      manager.partialDeactivated(index);
      expect(manager.getFreePartialCount(), 4);

      // The LIFO index stack hands the same partial back first.
      expect(identical(manager.allocPartial(2), partial), isTrue);
    });

    test('assignPolyToPart/polyFreed cycle', () {
      final polys = <Poly>[];
      for (var i = 0; i < 4; i++) {
        final poly = manager.assignPolyToPart(synth.parts[0]);
        expect(poly, isNotNull);
        polys.add(poly!);
      }
      expect(manager.assignPolyToPart(synth.parts[0]), isNull);

      manager.polyFreed(polys[1]);
      expect(
        identical(manager.assignPolyToPart(synth.parts[1]), polys[1]),
        isTrue,
      );
    });

    test('setReserve returns the total and usage is per part', () {
      final total = manager.setReserve(
        Uint8List.fromList([4, 4, 4, 4, 4, 4, 4, 4, 4]),
      );
      expect(total, 36);

      manager.allocPartial(0);
      manager.allocPartial(0);
      manager.allocPartial(3);
      manager.allocPartial(8);

      expect(manager.getPerPartPartialUsage(), [2, 0, 0, 1, 0, 0, 0, 0, 1]);
    });

    test('deactivateAll returns every partial to the pool', () {
      manager.allocPartial(1);
      manager.allocPartial(1);
      expect(manager.getFreePartialCount(), 2);

      manager.deactivateAll();
      expect(manager.getFreePartialCount(), 4);
      for (var i = 0; i < 4; i++) {
        expect(manager.getPartial(i).isActive(), isFalse);
      }
    });

    test('produceOutput on an inactive partial returns false', () {
      final left = Int16List(16);
      final right = Int16List(16);
      expect(manager.produceOutput(0, left, right, 16), isFalse);
      expect(manager.shouldReverb(0), isFalse);
    });

    test('clearAlreadyOutputed resets the flag on every partial', () {
      final partial = manager.allocPartial(0)!;
      partial.alreadyOutputed = true;
      manager.clearAlreadyOutputed();
      expect(partial.alreadyOutputed, isFalse);
    });

    test('getPartial throws RangeError out of range', () {
      expect(
        () => manager.getPartial(FakeSynth.partialCount),
        throwsRangeError,
      );
      expect(manager.getPartial(0), isNotNull);
    });

    test('getAbortingPoly mirrors the synth state', () {
      expect(manager.getAbortingPoly(), isNull);
      final poly = manager.assignPolyToPart(synth.parts[0])!;
      synth.abortingPoly = poly;
      expect(identical(manager.getAbortingPoly(), poly), isTrue);
      synth.abortingPoly = null;
      expect(manager.getAbortingPoly(), isNull);
    });

    test('freePartials (new gen): trivially satisfiable requests', () {
      synth.features.newGenNoteCancellation = true;
      expect(manager.freePartials(0, 0), isTrue);
      expect(manager.freePartials(2, 0), isTrue);
    });

    test('freePartials (new gen): assignMode priority gives up', () {
      synth.features.newGenNoteCancellation = true;
      synth.ram.patchTemp(1).patch.assignMode = 1;
      manager.setReserve(Uint8List(9));
      for (var i = 0; i < 4; i++) {
        manager.allocPartial(1);
      }
      expect(manager.freePartials(1, 1), isFalse);
    });

    test('freePartials (new gen): needed beyond reserve with no polys', () {
      synth.features.newGenNoteCancellation = true;
      manager.setReserve(Uint8List(9));
      for (var i = 0; i < 4; i++) {
        manager.allocPartial(2);
      }
      // No active polys exist to abort, and 1 > reserve of 0.
      expect(manager.freePartials(1, 2), isFalse);
    });

    test('freePartials (old gen): assignMode priority gives up', () {
      synth.features.newGenNoteCancellation = false;
      synth.ram.patchTemp(3).patch.assignMode = 1;
      manager.setReserve(Uint8List(9));
      for (var i = 0; i < 4; i++) {
        manager.allocPartial(3);
      }
      expect(manager.freePartials(0, 3), isTrue);
      expect(manager.freePartials(1, 3), isFalse);
    });

    test('freePartials (new gen) aborts the lowest-priority '
        'over-reserve part first (via Part.noteOn)', () {
      synth.features.newGenNoteCancellation = true;
      // Part 0 has the whole pool reserved; part 7 has none.
      manager.setReserve(Uint8List.fromList([4, 0, 0, 0, 0, 0, 0, 0, 0]));

      // Craft a 4-partial timbre and patch it onto parts 0 and 7.
      final mem = synth.ram;
      final timbre = mem.timbres(0).timbre;
      timbre.common.name = 'TestInstr';
      timbre.common.partialMute = 0x0f;
      for (var p = 0; p < 4; p++) {
        final partial = timbre.partial(p);
        partial.wg.waveform = 0;
        partial.wg.pcmWave = 0;
        partial.wg.pitchCoarse = 36;
        partial.tva.level = 80;
        partial.tva.setEnvTime(0, 0);
        partial.tva.setEnvLevel(0, 100);
        partial.tva.setEnvLevel(3, 100);
        partial.tvf.cutoff = 100;
        partial.tvf.setEnvLevel(3, 100);
      }
      for (final partNum in [0, 7]) {
        final dst = mem.timbreTemp(partNum);
        for (var i = 0; i < TimbreParam.size; i++) {
          dst.mem[dst.base + i] = timbre.mem[timbre.base + i];
        }
        final patch = mem.patchTemp(partNum).patch;
        patch.timbreGroup = 0;
        patch.timbreNum = 0;
        patch.keyShift = 24;
        patch.fineTune = 50;
        patch.benderRange = 2;
        patch.assignMode = 2;
        synth.parts[partNum].refresh();
      }

      // Part 7 (lowest priority) takes all 4 partials.
      synth.parts[7].noteOn(60, 100);
      expect(synth.parts[7].getActivePartialCount(), 4);
      expect(manager.getFreePartialCount(), 0);

      // Part 0's note cannot be satisfied without exceeding its
      // reserve being false (4 needed, 4 reserved), so new-gen
      // cancellation aborts part 7's playing poly, which is over its
      // reserve. Upstream semantics: the abort only starts the TVA
      // release ramp, freePartials returns true via isAbortingPoly,
      // and playPoly silences the new note for this call.
      final part7Poly = synth.parts[7].getFirstActivePoly();
      synth.parts[0].noteOn(60, 100);
      expect(identical(manager.getAbortingPoly(), part7Poly), isTrue);
      expect(synth.parts[0].getFirstActivePoly(), isNull);

      // Rendering runs the abort ramp to completion: part 7's
      // partials deactivate and return to the pool.
      final left = Int16List(32);
      final right = Int16List(32);
      var blocks = 0;
      while (manager.getFreePartialCount() < 4 && blocks < 20) {
        for (var i = 0; i < 4; i++) {
          manager.produceOutput(i, left, right, 32);
        }
        blocks++;
      }
      expect(manager.getFreePartialCount(), 4);
      expect(synth.parts[7].getFirstActivePoly(), isNull);
      expect(manager.getAbortingPoly(), isNull);

      // Now part 0's note plays.
      synth.parts[0].noteOn(60, 100);
      final poly = synth.parts[0].getFirstActivePoly();
      expect(poly, isNotNull);
      expect(poly!.getKey(), 60);
      expect(poly.getState(), PolyState.playing);
      expect(synth.parts[0].getActivePartialCount(), 4);
    });
  });
}
