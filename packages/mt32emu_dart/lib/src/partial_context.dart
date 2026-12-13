// Copyright (C) 2026 Richard Todd
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Lesser General Public License as published by
// the Free Software Foundation, either version 2.1 of the License, or
// (at your option) any later version.
//
// Narrow internal interfaces that the envelope classes (TVA/TVF/TVP)
// use to reach their owning Partial/Poly/Part/Synth. Upstream these
// are direct C++ friend-class accesses to concrete types; in Dart
// the concrete classes (partial.dart, part.dart, poly.dart,
// synth.dart) implement these interfaces, which also lets the
// envelope classes be unit-tested against fakes before the full
// synth exists. Method names keep upstream spelling to ease
// line-by-line transliteration.

import 'dart:typed_data';

import 'enumerations.dart';
import 'part.dart';
import 'partial_manager.dart';
import 'poly.dart';
import 'report_handler.dart';
import 'structures.dart';
import 'tva.dart';

/// The slice of upstream `Synth` the synthesis classes touch.
/// The concrete `Synth` implements this; Part/Partial/Poly/
/// PartialManager and the envelope classes code against it.
abstract class SynthContext {
  // Members added for Batch C have throwing defaults so envelope-test
  // fakes stay minimal; the concrete Synth overrides every one.
  /// Live system parameters (upstream `mt32ram.system`).
  SystemParam get system;

  /// Whole live synth memory (upstream `mt32ram`).
  MemParams get mt32ram => throw UnimplementedError('mt32ram');

  /// Factory-default synth memory (upstream `mt32default`).
  MemParams get mt32default => throw UnimplementedError('mt32default');

  /// Active control-ROM quirk/feature set.
  ControlROMFeatureSet get controlROMFeatures;

  /// Active control-ROM layout map.
  ControlROMMap get controlROMMap => throw UnimplementedError('controlROMMap');

  /// PCM wave table built at open() (upstream `pcmWaves`).
  List<PCMWaveEntry> get pcmWaves => throw UnimplementedError('pcmWaves');

  /// Decoded PCM ROM samples (upstream `pcmROMData`).
  Int16List get pcmROMData => throw UnimplementedError('pcmROMData');

  PartialManager get partialManager =>
      throw UnimplementedError('partialManager');

  /// The 9 parts (0..7 = Part 1..8, 8 = Rhythm).
  List<Part> get parts => throw UnimplementedError('parts');

  Part? getPart(int partNum) => throw UnimplementedError('getPart');

  /// Poly currently being aborted to free partials, or null.
  Poly? get abortingPoly => throw UnimplementedError('abortingPoly');
  set abortingPoly(Poly? value) => throw UnimplementedError('abortingPoly');
  bool isAbortingPoly() => throw UnimplementedError('isAbortingPoly');

  int getPartialCount() => throw UnimplementedError('getPartialCount');

  /// Renderer selected before open(); Partial uses it at
  /// construction to pick its wave-generator pair.
  RendererType getSelectedRendererType() => RendererType.bit16s;

  bool isNiceAmpRampEnabled();
  bool isNicePanningEnabled() =>
      throw UnimplementedError('isNicePanningEnabled');
  bool isNicePartialMixingEnabled() =>
      throw UnimplementedError('isNicePartialMixingEnabled');
  bool get reversedStereoEnabled =>
      throw UnimplementedError('reversedStereoEnabled');

  ReportHandler get reportHandler => throw UnimplementedError('reportHandler');

  void newTimbreSet(int partNum) => throw UnimplementedError('newTimbreSet');
  void rhythmNotePlayed() => throw UnimplementedError('rhythmNotePlayed');
  void voicePartStateChanged(int partNum, bool activated) =>
      throw UnimplementedError('voicePartStateChanged');

  /// Bit32s upstream (`Synth::getMasterTunePitchDelta`).
  int getMasterTunePitchDelta();

  /// TVP timer jitter in range 0..3. Upstream calls libc `rand()`
  /// (global, unseeded); the port's synth returns values from a
  /// per-instance seeded PRNG instead (recorded deviation, see
  /// doc/mt32_opl_dart_libraries_plan.md Phase 2 finding).
  int nextTvpJitter();
}

/// The slice of upstream `Poly` other synthesis classes touch.
abstract class PolyContext {
  int getKey();
  int getVelocity();
  bool canSustain();
  PolyState getState() => throw UnimplementedError('getState');
  bool isActive() => throw UnimplementedError('isActive');
  void partialDeactivated(PartialContext partial) =>
      throw UnimplementedError('partialDeactivated');
}

/// The slice of upstream `Part` the envelope classes touch.
abstract class PartContext {
  SynthContext getSynth();

  /// Effective output level, 0..100.
  int getVolume();
  int getExpression();

  /// Bit32s upstream.
  int getPitchBend();
  int getModulation();
  PatchTemp getPatchTemp();

  /// Called by Poly when its last partial deactivates.
  void partialDeactivated(PolyContext poly) =>
      throw UnimplementedError('partialDeactivated');

  /// Called by Poly on every state transition.
  void polyStateChanged(PolyState oldState, PolyState newState) =>
      throw UnimplementedError('polyStateChanged');
}

/// The slice of upstream `Partial` the envelope classes touch.
abstract class PartialContext {
  SynthContext getSynth();
  PolyContext getPoly();
  bool isRingModulatingNoMix();
  bool isRingModulatingSlave();
  bool isPCM();
  ControlROMPCMStruct? getControlROMPCMStruct();
  TVA getTVA();
}
