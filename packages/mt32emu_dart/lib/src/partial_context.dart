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

import 'structures.dart';
import 'tva.dart';

/// The slice of upstream `Synth` the envelope classes touch.
abstract class SynthContext {
  /// Live system parameters (upstream `mt32ram.system`).
  SystemParam get system;

  /// Active control-ROM quirk/feature set.
  ControlROMFeatureSet get controlROMFeatures;

  bool isNiceAmpRampEnabled();

  /// Bit32s upstream (`Synth::getMasterTunePitchDelta`).
  int getMasterTunePitchDelta();

  /// TVP timer jitter in range 0..3. Upstream calls libc `rand()`
  /// (global, unseeded); the port's synth returns values from a
  /// per-instance seeded PRNG instead (recorded deviation, see
  /// doc/mt32_opl_dart_libraries_plan.md Phase 2 finding).
  int nextTvpJitter();
}

/// The slice of upstream `Poly` the envelope classes touch.
abstract class PolyContext {
  int getKey();
  int getVelocity();
  bool canSustain();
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
