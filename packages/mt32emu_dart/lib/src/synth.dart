// Copyright (C) 2003, 2004, 2005, 2006, 2008, 2009 Dean Beeler, Jerome Fisher
// Copyright (C) 2011-2026 Dean Beeler, Jerome Fisher, Sergey V. Mikayev
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Lesser General Public License as published by
// the Free Software Foundation, either version 2.1 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU Lesser General Public License for more details.
//
// You should have received a copy of the GNU Lesser General Public License
// along with this program.  If not, see <http://www.gnu.org/licenses/>.
//
// Pure-Dart port of Synth.h / Synth.cpp from munt libmt32emu 2.8.4.
// Integer and float renderers and every AnalogOutputMode are wired
// through the Analog port; sample-rate conversion lives in
// SampleRateConverter (upstream Synth has no output-samplerate
// setter). The upstream Extensions class becomes plain Synth
// fields. dumpSysexBank/loadSysexFile are DEFERRED (not stubbed): the
// bit-exact SysexBankBuilder is a separate follow-up. NO parseStream
// (separate file). NO VersionTagging (printInfo omitted). Monitor
// printDebug bodies are omitted (monitor macros are 0 upstream).
// Dart int is 64-bit: Bit32u values are masked with & 0xFFFFFFFF and
// Bit32s values use toSigned(32) where upstream widths matter; each
// such site is commented.

import 'dart:math' show Random;
import 'dart:typed_data';

import 'analog.dart';
import 'breverb_model.dart';
import 'display.dart';
import 'enumerations.dart';
import 'memory_region.dart';
import 'midi_event_queue.dart';
import 'part.dart';
import 'partial_context.dart';
import 'partial_manager.dart';
import 'poly.dart';
import 'report_handler.dart';
import 'rom_info.dart';
import 'structures.dart';

/// Port of `SYSEX_MANUFACTURER_ROLAND`.
const int sysexManufacturerRoland = 0x41;

/// Port of `SYSEX_MDL_MT32`.
const int sysexMdlMt32 = 0x16;

/// Port of `SYSEX_MDL_D50`.
const int sysexMdlD50 = 0x14;

/// Port of `SYSEX_CMD_RQ1`.
const int sysexCmdRq1 = 0x11;

/// Port of `SYSEX_CMD_DT1`.
const int sysexCmdDt1 = 0x12;

/// Port of `SYSEX_CMD_WSD`.
const int sysexCmdWsd = 0x40;

/// Port of `SYSEX_CMD_RQD`.
const int sysexCmdRqd = 0x41;

/// Port of `SYSEX_CMD_DAT`.
const int sysexCmdDat = 0x42;

/// Port of `SYSEX_CMD_ACK`.
const int sysexCmdAck = 0x43;

/// Port of `SYSEX_CMD_EOD`.
const int sysexCmdEod = 0x45;

/// Port of `SYSEX_CMD_ERR`.
const int sysexCmdErr = 0x4E;

/// Port of `SYSEX_CMD_RJC`.
const int sysexCmdRjc = 0x4F;

/// Port of `CONTROL_ROM_SIZE`. The new-gen MT-32 control ROMs are
/// twice as big upstream, but the higher half only contains demo
/// songs, so 64 KiB remains the internal size.
const int controlRomSize = 64 * 1024;

// MIDI interface data transfer rate in samples (Synth.cpp).
const double _midiDataTransferRate = 32000.0 / 31250.0 * 8.0;

const int _defaultMasterVolume = 100; // DEFAULT_MASTER_VOLUME, confirmed

/// Port of `OLD_MT32_ELDER` (Synth.cpp).
final ControlROMFeatureSet _oldMt32Elder = ControlROMFeatureSet(
  quirkBasePitchOverflow: true,
  quirkPitchEnvelopeOverflow: true,
  quirkRingModulationNoMix: true,
  quirkTVAZeroEnvLevels: true,
  quirkPanMult: true,
  quirkKeyShift: true,
  quirkTVFBaseCutoffLimit: true,
  quirkFastPitchChanges: false,
  quirkDisplayCustomMessagePriority: true,
  oldMT32DisplayFeatures: true,
  newGenNoteCancellation: false,
  defaultReverbMT32Compatible: true,
  oldMT32AnalogLPF: true,
);

/// Port of `OLD_MT32_LATER` (Synth.cpp).
final ControlROMFeatureSet _oldMt32Later = ControlROMFeatureSet(
  quirkBasePitchOverflow: true,
  quirkPitchEnvelopeOverflow: true,
  quirkRingModulationNoMix: true,
  quirkTVAZeroEnvLevels: true,
  quirkPanMult: true,
  quirkKeyShift: true,
  quirkTVFBaseCutoffLimit: true,
  quirkFastPitchChanges: false,
  quirkDisplayCustomMessagePriority: false,
  oldMT32DisplayFeatures: true,
  newGenNoteCancellation: false,
  defaultReverbMT32Compatible: true,
  oldMT32AnalogLPF: true,
);

/// Port of `NEW_MT32_COMPATIBLE` (Synth.cpp).
final ControlROMFeatureSet _newMt32Compatible = ControlROMFeatureSet(
  quirkBasePitchOverflow: false,
  quirkPitchEnvelopeOverflow: false,
  quirkRingModulationNoMix: false,
  quirkTVAZeroEnvLevels: false,
  quirkPanMult: false,
  quirkKeyShift: false,
  quirkTVFBaseCutoffLimit: false,
  quirkFastPitchChanges: false,
  quirkDisplayCustomMessagePriority: false,
  oldMT32DisplayFeatures: false,
  newGenNoteCancellation: true,
  defaultReverbMT32Compatible: false,
  oldMT32AnalogLPF: false,
);

/// Port of `CM32LN_COMPATIBLE` (Synth.cpp).
final ControlROMFeatureSet _cm32LnCompatible = ControlROMFeatureSet(
  quirkBasePitchOverflow: false,
  quirkPitchEnvelopeOverflow: false,
  quirkRingModulationNoMix: false,
  quirkTVAZeroEnvLevels: false,
  quirkPanMult: false,
  quirkKeyShift: false,
  quirkTVFBaseCutoffLimit: false,
  quirkFastPitchChanges: true,
  quirkDisplayCustomMessagePriority: false,
  oldMT32DisplayFeatures: false,
  newGenNoteCancellation: true,
  defaultReverbMT32Compatible: false,
  oldMT32AnalogLPF: false,
);

ControlROMMap _romMap(
  String shortName,
  ControlROMFeatureSet features,
  int pcmTable,
  int pcmCount,
  int timbreAMap,
  int timbreAOffset,
  bool timbreACompressed,
  int timbreBMap,
  int timbreBOffset,
  bool timbreBCompressed,
  int timbreRMap,
  int timbreRCount,
  int rhythmSettings,
  int rhythmSettingsCount,
  int reserveSettings,
  int panSettings,
  int programSettings,
  int rhythmMaxTable,
  int patchMaxTable,
  int systemMaxTable,
  int timbreMaxTable,
  int soundGroupsTable,
  int soundGroupsCount,
  int startupMessage,
  int sysexErrorMessage,
) {
  return ControlROMMap(
    shortName: shortName,
    featureSet: features,
    pcmTable: pcmTable,
    pcmCount: pcmCount,
    timbreAMap: timbreAMap,
    timbreAOffset: timbreAOffset,
    timbreACompressed: timbreACompressed,
    timbreBMap: timbreBMap,
    timbreBOffset: timbreBOffset,
    timbreBCompressed: timbreBCompressed,
    timbreRMap: timbreRMap,
    timbreRCount: timbreRCount,
    rhythmSettings: rhythmSettings,
    rhythmSettingsCount: rhythmSettingsCount,
    reserveSettings: reserveSettings,
    panSettings: panSettings,
    programSettings: programSettings,
    rhythmMaxTable: rhythmMaxTable,
    patchMaxTable: patchMaxTable,
    systemMaxTable: systemMaxTable,
    timbreMaxTable: timbreMaxTable,
    soundGroupsTable: soundGroupsTable,
    soundGroupsCount: soundGroupsCount,
    startupMessage: startupMessage,
    sysexErrorMessage: sysexErrorMessage,
  );
}

/// Port of the `ControlROMMaps` table (Synth.cpp top).
final List<ControlROMMap> controlRomMaps = <ControlROMMap>[
  _romMap(
    'ctrl_mt32_1_04',
    _oldMt32Elder,
    0x3000,
    128,
    0x8000,
    0x0000,
    false,
    0xC000,
    0x4000,
    false,
    0x3200,
    30,
    0x73A6,
    85,
    0x57C7,
    0x57E2,
    0x57D0,
    0x5252,
    0x525E,
    0x526E,
    0x520A,
    0x7064,
    19,
    0x217A,
    0x4BB6,
  ),
  _romMap(
    'ctrl_mt32_1_05',
    _oldMt32Elder,
    0x3000,
    128,
    0x8000,
    0x0000,
    false,
    0xC000,
    0x4000,
    false,
    0x3200,
    30,
    0x7414,
    85,
    0x57C7,
    0x57E2,
    0x57D0,
    0x5252,
    0x525E,
    0x526E,
    0x520A,
    0x70CA,
    19,
    0x217A,
    0x4BB6,
  ),
  _romMap(
    'ctrl_mt32_1_06',
    _oldMt32Later,
    0x3000,
    128,
    0x8000,
    0x0000,
    false,
    0xC000,
    0x4000,
    false,
    0x3200,
    30,
    0x7414,
    85,
    0x57D9,
    0x57F4,
    0x57E2,
    0x5264,
    0x5270,
    0x5280,
    0x521C,
    0x70CA,
    19,
    0x217A,
    0x4BBA,
  ),
  _romMap(
    'ctrl_mt32_1_07',
    _oldMt32Later,
    0x3000,
    128,
    0x8000,
    0x0000,
    false,
    0xC000,
    0x4000,
    false,
    0x3200,
    30,
    0x73fe,
    85,
    0x57B1,
    0x57CC,
    0x57BA,
    0x523C,
    0x5248,
    0x5258,
    0x51F4,
    0x70B0,
    19,
    0x217A,
    0x4B92,
  ),
  _romMap(
    'ctrl_mt32_bluer',
    _oldMt32Later,
    0x3000,
    128,
    0x8000,
    0x0000,
    false,
    0xC000,
    0x4000,
    false,
    0x3200,
    30,
    0x741C,
    85,
    0x57E5,
    0x5800,
    0x57EE,
    0x5270,
    0x527C,
    0x528C,
    0x5228,
    0x70CE,
    19,
    0x217A,
    0x4BC6,
  ),
  _romMap(
    'ctrl_mt32_2_03',
    _newMt32Compatible,
    0x8100,
    128,
    0x8000,
    0x8000,
    true,
    0x8080,
    0x8000,
    true,
    0x8500,
    64,
    0x8580,
    85,
    0x4F49,
    0x4F64,
    0x4F52,
    0x4885,
    0x4889,
    0x48A2,
    0x48B9,
    0x5A44,
    19,
    0x1EF0,
    0x4066,
  ),
  _romMap(
    'ctrl_mt32_2_04',
    _newMt32Compatible,
    0x8100,
    128,
    0x8000,
    0x8000,
    true,
    0x8080,
    0x8000,
    true,
    0x8500,
    64,
    0x8580,
    85,
    0x4F5D,
    0x4F78,
    0x4F66,
    0x4899,
    0x489D,
    0x48B6,
    0x48CD,
    0x5A58,
    19,
    0x1EF0,
    0x406D,
  ),
  _romMap(
    'ctrl_mt32_2_06',
    _newMt32Compatible,
    0x8100,
    128,
    0x8000,
    0x8000,
    true,
    0x8080,
    0x8000,
    true,
    0x8500,
    64,
    0x8580,
    85,
    0x4F69,
    0x4F84,
    0x4F72,
    0x48A5,
    0x48A9,
    0x48C2,
    0x48D9,
    0x5A64,
    19,
    0x1EF0,
    0x4021,
  ),
  _romMap(
    'ctrl_mt32_2_07',
    _newMt32Compatible,
    0x8100,
    128,
    0x8000,
    0x8000,
    true,
    0x8080,
    0x8000,
    true,
    0x8500,
    64,
    0x8580,
    85,
    0x4F81,
    0x4F9C,
    0x4F8A,
    0x48B9,
    0x48BD,
    0x48D6,
    0x48ED,
    0x5A78,
    19,
    0x1EE7,
    0x4035,
  ),
  _romMap(
    'ctrl_cm32l_1_00',
    _newMt32Compatible,
    0x8100,
    256,
    0x8000,
    0x8000,
    true,
    0x8080,
    0x8000,
    true,
    0x8500,
    64,
    0x8580,
    85,
    0x4F65,
    0x4F80,
    0x4F6E,
    0x48A1,
    0x48A5,
    0x48BE,
    0x48D5,
    0x5A6C,
    19,
    0x1EF0,
    0x401D,
  ),
  _romMap(
    'ctrl_cm32l_1_02',
    _newMt32Compatible,
    0x8100,
    256,
    0x8000,
    0x8000,
    true,
    0x8080,
    0x8000,
    true,
    0x8500,
    64,
    0x8580,
    85,
    0x4F93,
    0x4FAE,
    0x4F9C,
    0x48CB,
    0x48CF,
    0x48E8,
    0x48FF,
    0x5A96,
    19,
    0x1EE7,
    0x4047,
  ),
  _romMap(
    'ctrl_cm32ln_1_00',
    _cm32LnCompatible,
    0x8100,
    256,
    0x8000,
    0x8000,
    true,
    0x8080,
    0x8000,
    true,
    0x8500,
    64,
    0x8580,
    85,
    0x4EC7,
    0x4EE2,
    0x4ED0,
    0x47FF,
    0x4803,
    0x481C,
    0x4833,
    0x55A2,
    19,
    0x1F59,
    0x3F7C,
  ),
];

/// Port of `getControlROMMap` (Synth.cpp).
ControlROMMap? getControlROMMap(String shortName) {
  for (final map in controlRomMaps) {
    if (map.shortName == shortName) return map;
  }
  return null;
}

/// Port of `PARTIAL_PHASE_TO_STATE` (Synth.cpp).
const List<PartialState> _partialPhaseToState = <PartialState>[
  PartialState.attack,
  PartialState.attack,
  PartialState.attack,
  PartialState.attack,
  PartialState.sustain,
  PartialState.sustain,
  PartialState.release,
  PartialState.inactive,
];

PartialState _getPartialState(PartialManager partialManager, int partialNum) {
  final partial = partialManager.getPartial(partialNum);
  return partial.isActive()
      ? _partialPhaseToState[partial.getTVA().getPhase() & 7]
      : PartialState.inactive;
}

/// Port of `Synth::clipSampleEx(Bit32s)` (Synth.h), integer path only.
/// Bit16s result: clamp to [-32768, 32767].
int clipSampleEx(int sampleEx) {
  // Dart int is 64-bit; upstream Bit32s input is truncated to 32 bits
  // first so the >> 31 sign test matches.
  final s = sampleEx.toSigned(32);
  return ((-0x8000 <= s) && (s <= 0x7FFF)) ? s : ((s >> 31) ^ 0x7FFF);
}

/// Port of `Synth::muteSampleBuffer` for integer buffers (Synth.h).
void muteSampleBuffer(Int16List? buffer, int len, [int offset = 0]) {
  if (buffer == null) return;
  for (var i = 0; i < len; i++) {
    buffer[offset + i] = 0;
  }
}

/// Port of `Synth::muteSampleBuffer` for float buffers (Synth.h).
void muteFloatSampleBuffer(Float32List? buffer, int len, [int offset = 0]) {
  if (buffer == null) return;
  for (var i = 0; i < len; i++) {
    buffer[offset + i] = 0.0;
  }
}

/// Port of `DACOutputStreams<Bit16s>` (Synth.h). Fields are nullable
/// Int16Lists; null means "skip this stream".
class DacOutputStreams {
  Int16List? nonReverbLeft;
  Int16List? nonReverbRight;
  Int16List? reverbDryLeft;
  Int16List? reverbDryRight;
  Int16List? reverbWetLeft;
  Int16List? reverbWetRight;

  DacOutputStreams({
    this.nonReverbLeft,
    this.nonReverbRight,
    this.reverbDryLeft,
    this.reverbDryRight,
    this.reverbWetLeft,
    this.reverbWetRight,
  });
}

/// One currently playing note (key + velocity) on a part. Upstream
/// returns these through parallel arrays in `getPlayingNotes`; the
/// Dart port bundles them. Defined here because structures.dart has
/// no such type.
final class NoteVelocityStruct {
  final int key;
  final int velocity;
  const NoteVelocityStruct(this.key, this.velocity);

  @override
  String toString() => 'NoteVelocityStruct(key: $key, velocity: $velocity)';
}

/// Port of upstream `Synth` (Synth.h / Synth.cpp). Upstream's
/// `Extensions` helper becomes plain fields on this class.
class Synth implements SynthContext {
  // ----- Implementation fields (Synth.h) -----

  PatchTempMemoryRegion? _patchTempMemoryRegion;
  RhythmTempMemoryRegion? _rhythmTempMemoryRegion;
  TimbreTempMemoryRegion? _timbreTempMemoryRegion;
  PatchesMemoryRegion? _patchesMemoryRegion;
  TimbresMemoryRegion? _timbresMemoryRegion;
  SystemMemoryRegion? _systemMemoryRegion;
  DisplayMemoryRegion? _displayMemoryRegion;
  ResetMemoryRegion? _resetMemoryRegion;

  Uint8List? _paddedTimbreMaxTable;

  List<PCMWaveEntry>? _pcmWaves;
  ControlROMFeatureSet? _controlROMFeatures;
  ControlROMMap? _controlROMMap;
  final Uint8List _controlROMData = Uint8List(controlRomSize);
  Int16List? _pcmROMData;
  int _pcmROMSize = 0; // In 16-bit samples.

  final Uint8List _soundGroupIx = Uint8List(128);
  List<String>? _soundGroupNames;

  int _partialCount = defaultMaxPartials; // Bit32u upstream

  MidiEventQueue? _midiQueue;
  int _lastReceivedMIDIEventTimestamp = 0; // Bit32u upstream
  int _renderedSampleCount = 0; // Bit32u upstream

  final MemParams _mt32ram;
  final MemParams _mt32default;

  final List<BReverbModel?> _reverbModels = List<BReverbModel?>.filled(4, null);
  BReverbModel? _reverbModel;
  bool _reverbOverridden = false;

  MidiDelayMode _midiDelayMode = MidiDelayMode.delayShortMessagesOnly;
  DacInputMode _dacInputMode = DacInputMode.nice;

  double _outputGain = 1.0;
  double _reverbOutputGain = 1.0;

  bool _reversedStereoEnabled = false;

  bool _opened = false;
  bool _activated = false;

  ReportHandler _reportHandler;

  PartialManager? _partialManager;

  // Live list object shared with PartialManager (which captures
  // synth.parts at construction, upstream parts[] is created after
  // the manager). Mutated in place by open()/dispose().
  final List<Part> _partsLive = <Part>[];
  final List<Part?> _parts = List<Part?>.filled(9, null);

  @override
  Poly? abortingPoly;

  _Renderer? _renderer;

  // Analog stage created by open() (upstream `analog`); null while
  // closed. Gains set before open() are re-applied at open().
  Analog? _analog;

  // Renderer type actually in effect since open() (upstream picks
  // RendererImpl<IntSample|FloatSample> at open from the selected
  // type; selectRendererType after open takes effect at next open).
  RendererType _activeRendererType = RendererType.bit16s;

  // ----- Extensions fields (upstream class Extensions) -----
  RendererType _selectedRendererType = RendererType.bit16s;
  int _masterTunePitchDelta = 0; // Bit32s upstream
  int _masterVolumeOverride = 255; // Bit8u upstream
  bool _niceAmpRamp = true;
  bool _nicePanning = false;
  bool _nicePartialMixing = false;
  // chantable[16][9], Bit8u; values > 8 mean unassigned.
  final List<List<int>> _chantable = List<List<int>>.generate(
    16,
    (_) => List<int>.filled(9, 0xFF),
  );
  int _abortingPartIx = 0; // Bit32u upstream
  bool _preallocatedReverbMemory = false;
  int _midiEventQueueSize = defaultMidiEventQueueSize; // Bit32u
  int _midiEventQueueSysexStorageBufferSize = 0; // Bit32u
  Display? _display;
  bool _oldMT32DisplayFeatures = false;
  final ReportHandler _defaultReportHandler = ReportHandler();

  // 2.8-era override values (255 = no override, Bit8u upstream style).
  // Master volume override is the upstream _masterVolumeOverride
  // above; the rest mirror it: when <= their valid max they replace
  // the corresponding system value in the refresh helpers.
  int _masterTuneOverride = 255;
  int _reverbModeOverride = 255;
  int _reverbTimeOverride = 255;
  int _reverbLevelOverride = 255;
  int _fineTuneOverride = 255;

  AnalogOutputMode _analogOutputMode = AnalogOutputMode.digitalOnly;

  final Random _tvpJitterRandom;

  /// Port of `Synth::Synth(ReportHandler*)` (Synth.cpp). The optional
  /// [tvpJitterSeed] seeds the per-instance TVP jitter PRNG (upstream
  /// uses libc rand()); default seed 1 is deterministic per instance.
  Synth([ReportHandler? reportHandler, int tvpJitterSeed = 1])
    : _mt32ram = MemParams(Uint8List(MemParams.size), 0),
      _mt32default = MemParams(Uint8List(MemParams.size), 0),
      _reportHandler = reportHandler ?? ReportHandler(),
      _tvpJitterRandom = Random(tvpJitterSeed) {
    _preallocatedReverbMemory = false;
    setDACInputMode(DacInputMode.nice);
    setMIDIDelayMode(MidiDelayMode.delayShortMessagesOnly);
    setOutputGain(1.0);
    setReverbOutputGain(1.0);
    setReversedStereoEnabled(false);
    setMasterVolumeOverride(255);
    setNiceAmpRampEnabled(true);
    setNicePanningEnabled(false);
    setNicePartialMixingEnabled(false);
    selectRendererType(RendererType.bit16s);
  }

  // ----- SynthContext -----
  @override
  SystemParam get system => _mt32ram.system;

  @override
  MemParams get mt32ram => _mt32ram;

  @override
  MemParams get mt32default => _mt32default;

  @override
  ControlROMFeatureSet get controlROMFeatures =>
      _controlROMFeatures ?? ControlROMFeatureSet();

  @override
  ControlROMMap get controlROMMap => _controlROMMap ?? ControlROMMap();

  @override
  List<PCMWaveEntry> get pcmWaves => _pcmWaves ?? const <PCMWaveEntry>[];

  @override
  Int16List get pcmROMData => _pcmROMData ?? Int16List(0);

  @override
  PartialManager get partialManager {
    final pm = _partialManager;
    if (pm == null) throw StateError('Synth is not open');
    return pm;
  }

  @override
  List<Part> get parts => _partsLive;

  /// Control ROM bytes (upstream `controlROMData`); Display reads
  /// the startup and sysex-error messages from here.
  Uint8List get controlROMData => _controlROMData;

  @override
  Part getPart(int partNum) {
    if (partNum > 8 || partNum < 0) {
      throw RangeError.range(partNum, 0, 8, 'partNum');
    }
    final part = _parts[partNum];
    if (part == null) throw StateError('Synth is not open');
    return part;
  }

  // abortingPoly field satisfies the SynthContext getter/setter.
  @override
  bool isAbortingPoly() => abortingPoly != null;

  @override
  int getPartialCount() => _partialCount;

  @override
  bool isNiceAmpRampEnabled() => _niceAmpRamp;

  @override
  bool isNicePanningEnabled() => _nicePanning;

  @override
  bool isNicePartialMixingEnabled() => _nicePartialMixing;

  @override
  bool get reversedStereoEnabled => _reversedStereoEnabled;

  @override
  ReportHandler get reportHandler => _reportHandler;

  /// Upstream `setReportHandler2`: installs [handler] (also as the
  /// handler3 slot). Null restores the default handler.
  void setReportHandler2(ReportHandler? handler) {
    _reportHandler = handler ?? _defaultReportHandler;
  }

  /// Upstream `setReportHandler3`.
  void setReportHandler3(ReportHandler? handler) {
    _reportHandler = handler ?? _defaultReportHandler;
  }

  @override
  void rhythmNotePlayed() {
    _display?.rhythmNotePlayed();
  }

  @override
  void voicePartStateChanged(int partNum, bool activated) {
    _display?.voicePartStateChanged(partNum & 0xFF, activated); // Bit8u
  }

  @override
  void newTimbreSet(int partNum) {
    if (partNum < 0 || partNum > 8) return;
    final part = _parts[partNum];
    if (part == null) return;
    _reportHandler.onProgramChanged(
      partNum & 0xFF, // Bit8u
      getSoundGroupNameForPart(part),
      part.getCurrentInstr(),
    );
  }

  @override
  int getMasterTunePitchDelta() => _masterTunePitchDelta;

  @override
  int nextTvpJitter() => _tvpJitterRandom.nextInt(4) & 3;

  // ----- Static helpers (Synth.h) -----

  static int getLibraryVersionInt() => 0x00020400; // 2.8.4: 0x00MMmmpp

  static String getLibraryVersionString() => '2.8.4';

  static int getShortMessageLength(int msg) {
    msg &= 0xFFFFFFFF; // Bit32u upstream
    if ((msg & 0xF0) == 0xF0) {
      switch (msg & 0xFF) {
        case 0xF1:
        case 0xF3:
          return 2;
        case 0xF2:
          return 3;
        default:
          return 1;
      }
    }
    return ((msg & 0xE0) == 0xC0) ? 2 : 3;
  }

  static int calcSysexChecksum(
    Uint8List data,
    int len, [
    int initChecksum = 0,
  ]) {
    var checksum = (-initChecksum) & 0xFFFFFFFF; // unsigned int upstream
    for (var i = 0; i < len; i++) {
      checksum = (checksum - data[i]) & 0xFFFFFFFF;
    }
    return checksum & 0x7F; // Bit8u truncation
  }

  /// Port of `Synth::convertSample(float)` (Synth.h): float output
  /// samples are normalised to unity, so scale by 32768 and clip.
  /// The `Bit32s(sample * 32768.0f)` cast truncates toward zero.
  static int convertSampleToInt(double sample) =>
      clipSampleEx((sample * 32768.0).toInt());

  /// Port of `Synth::convertSample(Bit16s)` (Synth.h).
  static double convertSampleToFloat(int sample) => sample / 32768.0;

  /// Port of `Synth::getStereoOutputSampleRate(AnalogOutputMode)`
  /// (Synth.cpp `SAMPLE_RATES` table): {32000, 32000, 48000, 96000}
  /// in [AnalogOutputMode] declaration order.
  static int stereoOutputSampleRateForMode(AnalogOutputMode mode) {
    switch (mode) {
      case AnalogOutputMode.digitalOnly:
      case AnalogOutputMode.coarse:
        return mt32emuSampleRate;
      case AnalogOutputMode.accurate:
        return mt32emuSampleRate * 3 ~/ 2;
      case AnalogOutputMode.oversampled:
        return mt32emuSampleRate * 3;
    }
  }

  /// Alias of [stereoOutputSampleRateForMode] under the upstream
  /// `getStereoOutputSampleRate(mode)` spelling.
  static int getStereoOutputSampleRateForMode(AnalogOutputMode mode) =>
      stereoOutputSampleRateForMode(mode);

  /// Port of `Synth::getStereoOutputSampleRate()` (Synth.cpp):
  /// the analog stage rate once open, else the native rate.
  int getStereoOutputSampleRate() =>
      _analog?.getOutputSampleRate() ?? mt32emuSampleRate;

  // ----- Property setters/getters (Synth.h / Synth.cpp) -----

  void setReverbEnabled(bool newReverbEnabled) {
    if (!_opened) return;
    if (isReverbEnabled() == newReverbEnabled) return;
    if (newReverbEnabled) {
      final oldReverbOverridden = _reverbOverridden;
      _reverbOverridden = false;
      _refreshSystemReverbParameters();
      _reverbOverridden = oldReverbOverridden;
    } else {
      if (!_preallocatedReverbMemory) {
        _reverbModel?.close();
      }
      _reverbModel = null;
    }
  }

  bool isReverbEnabled() => _reverbModel != null;

  void setReverbOverridden(bool newReverbOverridden) {
    _reverbOverridden = newReverbOverridden;
  }

  bool isReverbOverridden() => _reverbOverridden;

  void setReverbCompatibilityMode(bool mt32CompatibleMode) {
    if (!_opened || (isMT32ReverbCompatibilityMode() == mt32CompatibleMode)) {
      return;
    }
    final oldReverbEnabled = isReverbEnabled();
    setReverbEnabled(false);
    for (var i = 0; i <= 3; i++) {
      _reverbModels[i] = null;
    }
    _initReverbModels(mt32CompatibleMode);
    setReverbEnabled(oldReverbEnabled);
    setReverbOutputGain(_reverbOutputGain);
  }

  bool isMT32ReverbCompatibilityMode() {
    final room = _opened ? _reverbModels[0] : null;
    return _opened && room != null && room.isMT32Compatible(ReverbMode.room);
  }

  bool isDefaultReverbMT32Compatible() {
    return _opened &&
        (_controlROMFeatures?.defaultReverbMT32Compatible ?? false);
  }

  void preallocateReverbMemory(bool enabled) {
    if (_preallocatedReverbMemory == enabled) return;
    _preallocatedReverbMemory = enabled;
    if (!_opened) return;
    for (var i = 0; i <= 3; i++) {
      final model = _reverbModels[i];
      if (model == null) continue;
      if (enabled) {
        model.open();
      } else if (!identical(_reverbModel, model)) {
        model.close();
      }
    }
  }

  bool isReverbMemoryPreallocated() => _preallocatedReverbMemory;

  void setDACInputMode(DacInputMode mode) {
    _dacInputMode = mode;
  }

  DacInputMode getDACInputMode() => _dacInputMode;

  void setMIDIDelayMode(MidiDelayMode mode) {
    _midiDelayMode = mode;
  }

  MidiDelayMode getMIDIDelayMode() => _midiDelayMode;

  void setOutputGain(double newOutputGain) {
    if (newOutputGain < 0.0) newOutputGain = -newOutputGain;
    _outputGain = newOutputGain;
    _analog?.setSynthOutputGain(newOutputGain);
  }

  double getOutputGain() => _outputGain;

  void setReverbOutputGain(double newReverbOutputGain) {
    if (newReverbOutputGain < 0.0) newReverbOutputGain = -newReverbOutputGain;
    _reverbOutputGain = newReverbOutputGain;
    _analog?.setReverbOutputGain(
      newReverbOutputGain,
      isMT32ReverbCompatibilityMode(),
    );
  }

  double getReverbOutputGain() => _reverbOutputGain;

  void setMasterVolumeOverride(int volumeOverride) {
    _masterVolumeOverride = volumeOverride & 0xFF; // Bit8u
    if (_opened && _masterVolumeOverride <= _defaultMasterVolume) {
      _mt32ram.system.masterVol = _masterVolumeOverride;
      _refreshSystemMasterVol();
    }
  }

  int getMasterVolumeOverride() => _masterVolumeOverride;

  void setPartVolumeOverride(int partNumber, int volumeOverride) {
    if (_opened && partNumber < 9 && partNumber >= 0) {
      _parts[partNumber]?.setVolumeOverride(volumeOverride);
    }
  }

  int getPartVolumeOverride(int partNumber) {
    if (!_opened || partNumber > 8 || partNumber < 0) return 255;
    return _parts[partNumber]?.getVolumeOverride() ?? 255;
  }

  // Master tune / reverb / fine-tune overrides (255 = none).
  void setMasterTuneOverride(int v) {
    _masterTuneOverride = v & 0xFF;
    if (_opened && _masterTuneOverride <= 127) _refreshSystemMasterTune();
  }

  int getMasterTuneOverride() => _masterTuneOverride;

  void setReverbModeOverride(int v) {
    _reverbModeOverride = v & 0xFF;
    if (_opened && _reverbModeOverride <= 3) _refreshSystemReverbParameters();
  }

  int getReverbModeOverride() => _reverbModeOverride;

  void setReverbTimeOverride(int v) {
    _reverbTimeOverride = v & 0xFF;
    if (_opened && _reverbTimeOverride <= 7) _refreshSystemReverbParameters();
  }

  int getReverbTimeOverride() => _reverbTimeOverride;

  void setReverbLevelOverride(int v) {
    _reverbLevelOverride = v & 0xFF;
    if (_opened && _reverbLevelOverride <= 7) _refreshSystemReverbParameters();
  }

  int getReverbLevelOverride() => _reverbLevelOverride;

  void setFineTuneOverride(int v) {
    _fineTuneOverride = v & 0xFF;
  }

  int getFineTuneOverride() => _fineTuneOverride;

  void setReversedStereoEnabled(bool enabled) {
    _reversedStereoEnabled = enabled;
  }

  bool isReversedStereoEnabled() => _reversedStereoEnabled;

  void setNiceAmpRampEnabled(bool enabled) {
    _niceAmpRamp = enabled;
  }

  void setNicePanningEnabled(bool enabled) {
    _nicePanning = enabled;
  }

  void setNicePartialMixingEnabled(bool enabled) {
    _nicePartialMixing = enabled;
  }

  /// Port of `Synth::selectRendererType` (Synth.cpp): records the
  /// selection only; it takes effect at the next [open] (upstream
  /// constructs the partials, analog stage and renderer there).
  void selectRendererType(RendererType newRendererType) {
    _selectedRendererType = newRendererType;
  }

  @override
  RendererType getSelectedRendererType() => _selectedRendererType;

  // NOTE: upstream Synth has no setStereoOutputSamplerate and no
  // setSamplerateConversionQuality (the conversion quality is a
  // SampleRateConverter constructor parameter), so the Phase 3
  // stored-only stubs were removed. Rate conversion lives in
  // SampleRateConverter.

  /// Actual stereo output rate: the analog stage rate when open,
  /// else the native rate (upstream `getStereoOutputSampleRate`).
  int getActualStereoOutputSamplerate() => getStereoOutputSampleRate();

  AnalogOutputMode getAnalogOutputMode() => _analogOutputMode;

  // ----- ROM loading / open / close (Synth.cpp) -----

  bool _loadControlROM(RomImage controlROMImage) {
    final info = controlROMImage.info;
    if (info.type != RomType.control || info.pairType != RomPairType.full) {
      return false;
    }
    final data = controlROMImage.data;
    final len = data.length < controlRomSize ? data.length : controlRomSize;
    _controlROMData.setRange(0, len, data);
    if (len < controlRomSize) {
      _controlROMData.fillRange(len, controlRomSize, 0);
    }
    final map = getControlROMMap(info.shortName);
    if (map == null) {
      _controlROMFeatures = null;
      _controlROMMap = null;
      return false;
    }
    _controlROMMap = map;
    _controlROMFeatures = map.featureSet;
    return true;
  }

  bool _loadPCMROM(RomImage pcmROMImage) {
    final info = pcmROMImage.info;
    if (info.type != RomType.pcm || info.pairType != RomPairType.full) {
      return false;
    }
    final fileData = pcmROMImage.data;
    if (fileData.length != 2 * _pcmROMSize) return false;
    final pcmData = _pcmROMData!;
    const order = <int>[0, 9, 1, 2, 3, 4, 5, 6, 7, 10, 11, 12, 13, 14, 15, 8];
    var p = 0;
    for (var i = 0; i < _pcmROMSize; i++) {
      final s = fileData[p++];
      final c = fileData[p++];
      var log = 0;
      for (var u = 0; u < 16; u++) {
        final int bit;
        if (order[u] < 8) {
          bit = (s >> (7 - order[u])) & 0x1;
        } else {
          bit = (c >> (7 - (order[u] - 8))) & 0x1;
        }
        log |= bit << (15 - u);
      }
      // Bit16s truncation (Dart int is 64-bit).
      pcmData[i] = log.toSigned(16);
    }
    return true;
  }

  bool _initPCMList(int mapAddress, int count) {
    final waves = _pcmWaves!;
    for (var i = 0; i < count; i++) {
      final base = mapAddress + i * 4;
      final tps = ControlROMPCMStruct(
        pos: _controlROMData[base],
        len: _controlROMData[base + 1],
        pitchLSB: _controlROMData[base + 2],
        pitchMSB: _controlROMData[base + 3],
      );
      final rAddr = (tps.pos * 0x800) & 0xFFFFFFFF; // Bit32u
      final rLenExp = (tps.len & 0x70) >> 4;
      final rLen = 0x800 << rLenExp;
      if (rAddr + rLen > _pcmROMSize) {
        return false;
      }
      waves[i].addr = rAddr;
      waves[i].len = rLen;
      waves[i].loop = (tps.len & 0x80) != 0;
      waves[i].controlROMPCMStruct = tps;
    }
    return false; // Upstream quirk: returns false even on success.
  }

  bool _initCompressedTimbre(
    TimbresMemoryRegion tempRegion,
    int absTimbreNum,
    Uint8List src,
    int srcBase,
    int srcLen,
  ) {
    if (srcLen < CommonParam.size) return false;
    final timbre = _mt32ram.timbres(absTimbreNum).timbre;
    final timbreNum = absTimbreNum & 0x3F;
    tempRegion.write(
      timbreNum,
      0,
      src,
      CommonParam.size,
      srcBase: srcBase,
      init: true,
    );
    var srcPos = CommonParam.size;
    var memPos = CommonParam.size;
    for (var t = 0; t < 4; t++) {
      if (t != 0 && ((timbre.common.partialMute >> t) & 0x1) == 0x00) {
        srcPos -= PartialParam.size;
      } else if (srcPos + PartialParam.size >= srcLen) {
        return false;
      }
      tempRegion.write(
        timbreNum,
        memPos,
        src,
        PartialParam.size,
        srcBase: srcBase + srcPos,
      );
      srcPos += PartialParam.size;
      memPos += PartialParam.size;
    }
    return true;
  }

  bool _initTimbres(
    int mapAddress,
    int offset,
    int count,
    int startTimbre,
    bool compressed,
  ) {
    final tempRegion = TimbresMemoryRegion(
      _mt32ram.mem,
      _paddedTimbreMaxTable,
      realMemoryBase:
          _mt32ram.base +
          MemParams.timbresOffset +
          startTimbre * PaddedTimbre.size,
      maxTableBase: 0,
    );
    var timbreNum = 0;
    for (var i = 0; i < count * 2; i += 2) {
      final absTimbreNum = startTimbre + timbreNum;
      var address =
          (_controlROMData[mapAddress + i + 1] << 8) |
          _controlROMData[mapAddress + i];
      if (!compressed &&
          (address + offset + TimbreParam.size > controlRomSize)) {
        return false;
      }
      address += offset;
      if (address < 0 || address >= _controlROMData.length) return false;
      if (compressed) {
        if (!_initCompressedTimbre(
          tempRegion,
          absTimbreNum,
          _controlROMData,
          address,
          controlRomSize - address,
        )) {
          return false;
        }
      } else {
        tempRegion.write(
          timbreNum,
          0,
          _controlROMData,
          TimbreParam.size,
          srcBase: address,
          init: true,
        );
      }
      timbreNum++;
    }
    return true;
  }

  void _initReverbModels(bool mt32CompatibleMode) {
    for (var mode = 0; mode <= 3; mode++) {
      // Upstream instantiates BReverbModelImpl<FloatSample> for the
      // float renderer and the int impl otherwise.
      final model = _activeRendererType == RendererType.float
          ? BReverbModel.createBReverbModelFloat(
              ReverbMode.values[mode],
              mt32CompatibleMode,
            )
          : BReverbModel.createBReverbModel(
              ReverbMode.values[mode],
              mt32CompatibleMode,
            );
      _reverbModels[mode] = model;
      if (_preallocatedReverbMemory) model.open();
    }
  }

  void _initSoundGroups() {
    final map = _controlROMMap!;
    _soundGroupIx.setRange(0, 128, _controlROMData, map.soundGroupsTable - 128);
    final names = List<String>.filled(map.soundGroupsCount, '');
    for (var i = 0; i < map.soundGroupsCount; i++) {
      final base = map.soundGroupsTable + i * SoundGroup.size + 3;
      final buf = StringBuffer();
      for (var j = 0; j < SoundGroup.nameLength; j++) {
        final b = _controlROMData[base + j];
        if (b == 0) break;
        buf.writeCharCode(b);
      }
      names[i] = buf.toString();
    }
    _soundGroupNames = names;
  }

  /// Port of `Synth::open` (Synth.cpp). Every [AnalogOutputMode] and
  /// the renderer selected via [selectRendererType] are honoured:
  /// the analog stage and renderer are created from the selected
  /// type here, exactly as upstream.
  bool open(
    RomImage controlROMImage,
    RomImage pcmROMImage, {
    int usePartialCount = defaultMaxPartials,
    AnalogOutputMode analogOutputMode = AnalogOutputMode.digitalOnly,
  }) {
    if (_opened) return false;
    _activeRendererType = _selectedRendererType;
    _analogOutputMode = analogOutputMode;
    _partialCount = usePartialCount & 0xFFFFFFFF; // Bit32u
    abortingPoly = null;
    _abortingPartIx = 0;

    // Detect bugs: fill live RAM with '?'.
    _mt32ram.mem.fillRange(_mt32ram.base, _mt32ram.base + MemParams.size, 0x3F);

    if (!_loadControlROM(controlROMImage)) {
      _reportHandler.onErrorControlROM();
      _dispose();
      return false;
    }

    _initMemoryRegions();

    _pcmROMSize = _controlROMMap!.pcmCount == 256 ? 512 * 1024 : 256 * 1024;
    _pcmROMData = Int16List(_pcmROMSize);

    if (!_loadPCMROM(pcmROMImage)) {
      _reportHandler.onErrorPCMROM();
      _dispose();
      return false;
    }

    final mt32CompatibleReverb =
        _controlROMFeatures!.defaultReverbMT32Compatible;
    _initReverbModels(mt32CompatibleReverb);

    final map = _controlROMMap!;
    if (!_initTimbres(
      map.timbreAMap,
      map.timbreAOffset,
      0x40,
      0,
      map.timbreACompressed,
    )) {
      _dispose();
      return false;
    }
    if (!_initTimbres(
      map.timbreBMap,
      map.timbreBOffset,
      0x40,
      64,
      map.timbreBCompressed,
    )) {
      _dispose();
      return false;
    }
    if (!_initTimbres(map.timbreRMap, 0, map.timbreRCount, 192, true)) {
      _dispose();
      return false;
    }

    if (map.timbreRCount == 30) {
      final mem = _mt32ram.mem;
      final src =
          _mt32ram.base + MemParams.timbresOffset + 192 * PaddedTimbre.size;
      final dst =
          _mt32ram.base + MemParams.timbresOffset + 222 * PaddedTimbre.size;
      mem.setRange(dst, dst + 30 * PaddedTimbre.size, mem, src);
      final last =
          _mt32ram.base + MemParams.timbresOffset + 252 * PaddedTimbre.size;
      mem.fillRange(last, last + 4 * PaddedTimbre.size, 0);
    }

    // Bank M zeroed.
    final bankM =
        _mt32ram.base + MemParams.timbresOffset + 128 * PaddedTimbre.size;
    _mt32ram.mem.fillRange(bankM, bankM + 64 * PaddedTimbre.size, 0);

    _partialManager = PartialManager(this);

    _pcmWaves = List<PCMWaveEntry>.generate(
      map.pcmCount,
      (_) => PCMWaveEntry(),
    );
    // Upstream ignores initPCMList's (always false) return value.
    _initPCMList(map.pcmTable, map.pcmCount);

    _mt32ram.mem.setRange(
      _mt32ram.base + MemParams.rhythmTempOffset,
      _mt32ram.base + MemParams.rhythmTempOffset + map.rhythmSettingsCount * 4,
      _controlROMData,
      map.rhythmSettings,
    );

    for (var i = 0; i < 128; i++) {
      final patch = _mt32ram.patches(i);
      patch.timbreGroup = i ~/ 64;
      patch.timbreNum = i % 64;
      patch.keyShift = 24;
      patch.fineTune = 50;
      patch.benderRange = 12;
      patch.assignMode = 0;
      patch.reverbSwitch = 1;
      patch.dummy = 0;
    }

    final system = _mt32ram.system;
    system.masterTune = 0x4A;
    system.reverbMode = 0;
    system.reverbTime = 5;
    system.reverbLevel = 3;
    for (var i = 0; i < 9; i++) {
      system.setReserveSettings(i, _controlROMData[map.reserveSettings + i]);
      system.setChanAssign(i, i + 1);
    }
    system.masterVol = _defaultMasterVolume;

    final oldReverbOverridden = _reverbOverridden;
    _reverbOverridden = false;
    _refreshSystem();
    _resetMasterTunePitchDelta();
    _reverbOverridden = oldReverbOverridden;

    _initSoundGroups();

    _partsLive.clear();
    for (var i = 0; i < 9; i++) {
      final patchTemp = _mt32ram.patchTemp(i);
      patchTemp.patch.timbreGroup = 0;
      patchTemp.patch.timbreNum = 0;
      patchTemp.patch.keyShift = 24;
      patchTemp.patch.fineTune = 50;
      patchTemp.patch.benderRange = 12;
      patchTemp.patch.assignMode = 0;
      patchTemp.patch.reverbSwitch = 1;
      patchTemp.patch.dummy = 0;
      patchTemp.outputLevel = 80;
      patchTemp.panpot = _controlROMData[map.panSettings + i];
      for (var j = 0; j < PatchTemp.dummyvLength; j++) {
        patchTemp.setDummyv(j, 0);
      }
      patchTemp.setDummyv(1, 127);

      final Part part;
      if (i < 8) {
        part = Part(this, i);
      } else {
        part = RhythmPart(this, i);
      }
      _parts[i] = part;
      _partsLive.add(part);
      if (i < 8) {
        part.setProgram(_controlROMData[map.programSettings + i]);
      }
    }

    _mt32default.mem.setRange(
      _mt32default.base,
      _mt32default.base + MemParams.size,
      _mt32ram.mem,
      _mt32ram.base,
    );

    _midiQueue = MidiEventQueue(
      _midiEventQueueSize,
      _midiEventQueueSysexStorageBufferSize,
    );

    _analog = Analog.create(
      analogOutputMode,
      _controlROMFeatures!.oldMT32AnalogLPF,
      getSelectedRendererType(),
    );
    setOutputGain(_outputGain);
    setReverbOutputGain(_reverbOutputGain);

    if (_masterVolumeOverride < _defaultMasterVolume) {
      _mt32ram.system.masterVol = _masterVolumeOverride;
      _refreshSystemMasterVol();
    }

    _renderer = _Renderer(this);

    _display = Display(this);
    _oldMT32DisplayFeatures = _controlROMFeatures!.oldMT32DisplayFeatures;

    _opened = true;
    _activated = false;
    return true;
  }

  void _dispose() {
    _opened = false;
    _display = null;
    _midiQueue = null;
    _analog = null;
    _renderer = null;
    _partialManager = null;
    for (var i = 0; i < 9; i++) {
      _parts[i] = null;
    }
    _partsLive.clear();
    _soundGroupNames = null;
    _pcmWaves = null;
    _pcmROMData = null;
    _pcmROMSize = 0;
    _deleteMemoryRegions();
    for (var i = 0; i <= 3; i++) {
      _reverbModels[i] = null;
    }
    _reverbModel = null;
    abortingPoly = null;
    _controlROMFeatures = null;
    _controlROMMap = null;
  }

  void close() {
    if (_opened) _dispose();
  }

  bool isOpen() => _opened;

  // ----- Memory regions (Synth.cpp) -----

  void _initMemoryRegions() {
    final map = _controlROMMap!;
    final table = Uint8List(PaddedTimbre.size);
    final commonSize = CommonParam.size;
    final partialSize = PartialParam.size;
    table.setRange(
      0,
      commonSize + partialSize,
      _controlROMData,
      map.timbreMaxTable,
    );
    var pos = commonSize + partialSize;
    for (var i = 0; i < 3; i++) {
      table.setRange(
        pos,
        pos + partialSize,
        _controlROMData,
        map.timbreMaxTable + commonSize,
      );
      pos += partialSize;
    }
    // Padding bytes stay 0 (memset 10 upstream).
    _paddedTimbreMaxTable = table;

    _patchTempMemoryRegion = PatchTempMemoryRegion(
      _mt32ram.mem,
      _controlROMData,
      realMemoryBase: _mt32ram.base + MemParams.patchTempOffset,
      maxTableBase: map.patchMaxTable,
    );
    _rhythmTempMemoryRegion = RhythmTempMemoryRegion(
      _mt32ram.mem,
      _controlROMData,
      realMemoryBase: _mt32ram.base + MemParams.rhythmTempOffset,
      maxTableBase: map.rhythmMaxTable,
    );
    _timbreTempMemoryRegion = TimbreTempMemoryRegion(
      _mt32ram.mem,
      _paddedTimbreMaxTable,
      realMemoryBase: _mt32ram.base + MemParams.timbreTempOffset,
      maxTableBase: 0,
    );
    _patchesMemoryRegion = PatchesMemoryRegion(
      _mt32ram.mem,
      _controlROMData,
      realMemoryBase: _mt32ram.base + MemParams.patchesOffset,
      maxTableBase: map.patchMaxTable,
    );
    _timbresMemoryRegion = TimbresMemoryRegion(
      _mt32ram.mem,
      _paddedTimbreMaxTable,
      realMemoryBase:
          _mt32ram.base + MemParams.timbresOffset + 128 * PaddedTimbre.size,
      maxTableBase: 0,
    );
    _systemMemoryRegion = SystemMemoryRegion(
      _mt32ram.mem,
      _controlROMData,
      realMemoryBase: _mt32ram.base + MemParams.systemOffset,
      maxTableBase: map.systemMaxTable,
    );
    _displayMemoryRegion = DisplayMemoryRegion();
    _resetMemoryRegion = ResetMemoryRegion();
  }

  void _deleteMemoryRegions() {
    _patchTempMemoryRegion = null;
    _rhythmTempMemoryRegion = null;
    _timbreTempMemoryRegion = null;
    _patchesMemoryRegion = null;
    _timbresMemoryRegion = null;
    _systemMemoryRegion = null;
    _displayMemoryRegion = null;
    _resetMemoryRegion = null;
    _paddedTimbreMaxTable = null;
  }

  MemoryRegion? _findMemoryRegion(int addr) {
    final regions = <MemoryRegion?>[
      _patchTempMemoryRegion,
      _rhythmTempMemoryRegion,
      _timbreTempMemoryRegion,
      _patchesMemoryRegion,
      _timbresMemoryRegion,
      _systemMemoryRegion,
      _displayMemoryRegion,
      _resetMemoryRegion,
    ];
    for (final region in regions) {
      if (region != null && region.contains(addr)) return region;
    }
    return null;
  }

  void _readMemoryRegion(
    MemoryRegion region,
    int addr,
    int len,
    Uint8List data,
  ) {
    final first = region.firstTouched(addr);
    final off = region.firstTouchedOffset(addr);
    final clamped = region.getClampedLen(addr, len);
    if (region.isReadable()) {
      region.read(first, off, data, clamped);
    } else {
      for (var m = 0; m < clamped; m += 2) {
        data[m] = 0xFF;
        if (m + 1 < clamped) {
          // Bit8u truncation of the region type value.
          data[m + 1] = region.type.index & 0xFF;
        }
      }
    }
  }

  void readMemory(int addr, int len, Uint8List data) {
    if (!_opened) return;
    addr &= 0xFFFFFFFF; // Bit32u
    len &= 0xFFFFFFFF;
    final region = _findMemoryRegion(addr);
    if (region != null) _readMemoryRegion(region, addr, len, data);
  }

  // ----- writeMemoryRegion / writeSysex (Synth.cpp) -----

  void _writeMemoryRegion(
    MemoryRegion region,
    int addr,
    int len,
    Uint8List data,
    int srcBase,
  ) {
    final first = region.firstTouched(addr);
    final last = region.lastTouched(addr, len);
    final off = region.firstTouchedOffset(addr);
    switch (region.type) {
      case MemoryRegionType.patchTemp:
        region.write(first, off, data, len, srcBase: srcBase);
        for (var i = first; i <= last; i++) {
          final part = _parts[i];
          if (part != null) {
            if (i != 8) {
              if (!(i == first && off > 2)) {
                part.resetTimbre();
              }
            }
            part.refresh();
          }
        }
        break;
      case MemoryRegionType.rhythmTemp:
        region.write(first, off, data, len, srcBase: srcBase);
        _parts[8]?.refresh();
        break;
      case MemoryRegionType.timbreTemp:
        region.write(first, off, data, len, srcBase: srcBase);
        for (var i = first; i <= last; i++) {
          _parts[i]?.refresh();
        }
        break;
      case MemoryRegionType.patches:
        region.write(first, off, data, len, srcBase: srcBase);
        break;
      case MemoryRegionType.timbres:
        region.write(first, off, data, len, srcBase: srcBase);
        for (var i = first; i <= last; i++) {
          // TimbresMemoryRegion is based at bank M (128); refreshTimbre
          // takes the absolute timbre number (bank M entries are 128+).
          final absTimbreNum = i + 128;
          for (var p = 0; p < 9; p++) {
            _parts[p]?.refreshTimbre(absTimbreNum);
          }
        }
        break;
      case MemoryRegionType.system:
        region.write(0, off, data, len, srcBase: srcBase);
        _reportHandler.onDeviceReconfig();
        if (off <= systemMasterTuneOff && off + len > systemMasterTuneOff) {
          _refreshSystemMasterTune();
        }
        if (off <= systemReverbLevelOff && off + len > systemReverbModeOff) {
          _refreshSystemReverbParameters();
        }
        if (off <= systemReserveSettingsEndOff &&
            off + len > systemReserveSettingsStartOff) {
          _refreshSystemReserveSettings();
        }
        if (off <= systemChanAssignEndOff &&
            off + len > systemChanAssignStartOff) {
          var firstPart = off - systemChanAssignStartOff;
          if (firstPart < 0) firstPart = 0;
          var lastPart = off + len - systemChanAssignStartOff;
          if (lastPart > 8) lastPart = 8;
          _refreshSystemChanAssign(firstPart, lastPart);
        }
        if (off <= systemMasterVolOff && off + len > systemMasterVolOff) {
          if (_masterVolumeOverride <= _defaultMasterVolume) {
            _mt32ram.system.masterVol = _masterVolumeOverride;
          } else {
            _refreshSystemMasterVol();
          }
        }
        break;
      case MemoryRegionType.display:
        var clampedLen = len;
        if (clampedLen > Display.lcdTextSize) {
          clampedLen = Display.lcdTextSize;
        }
        final view = Uint8List.sublistView(data, srcBase);
        final display = _display;
        if (display == null) break;
        if (!display.customDisplayMessageReceived(view, off, clampedLen)) {
          break;
        }
        final buf = StringBuffer();
        for (var i = 0; i < clampedLen; i++) {
          buf.writeCharCode(data[srcBase + i]);
        }
        _reportHandler.showLCDMessage(buf.toString());
        break;
      case MemoryRegionType.reset:
        _reset();
        break;
    }
  }

  void _writeSysexGlobal(int addr, Uint8List sysex, int off, int len) {
    var curAddr = addr;
    var curOff = off;
    var curLen = len;
    for (;;) {
      final region = _findMemoryRegion(curAddr);
      if (region == null) break;
      _writeMemoryRegion(
        region,
        curAddr,
        region.getClampedLen(curAddr, curLen),
        sysex,
        curOff,
      );
      final next = region.next(curAddr, curLen);
      if (next == 0) break;
      curAddr += next;
      curOff += next;
      curLen -= next;
    }
  }

  /// Port of `Synth::writeSysex` (Synth.cpp). [sysex] is the DT1 body
  /// (address + data, checksum already stripped by the caller path).
  void writeSysex(int device, Uint8List sysex) {
    _writeSysex(device, sysex, 0, sysex.length);
  }

  void _writeSysex(int device, Uint8List sysex, int off, int len) {
    if (!_opened || len < 1) return;
    if (sysex[off] == 0x7F) {
      if (!isDisplayOldMT32Compatible()) _display?.midiMessagePlayed();
      _reset();
      return;
    }
    _display?.midiMessagePlayed();
    _reportHandler.onMIDIMessagePlayed();

    if (len < 3) {
      if (sysex[off] == 0x20) {
        _display?.displayControlMessageReceived(
          Uint8List.sublistView(sysex, off),
          len,
        );
        return;
      }
      return;
    }

    var addr = memAddr(
      (sysex[off] << 16) | (sysex[off + 1] << 8) | sysex[off + 2],
    );
    final dataOff = off + 3;
    final dataLen = len - 3;

    if (device < 0x10) {
      if (addr < memAddr(0x010000)) {
        addr += memAddr(0x030000);
        final chanParts = _chantable[device & 0xF];
        if (chanParts[0] <= 8) {
          for (var partIx = 0; partIx <= 8; partIx++) {
            final chanPart = chanParts[partIx];
            if (chanPart > 8) break;
            final offset = chanPart == 8 ? 0 : chanPart * PatchTemp.size;
            _writeSysexGlobal(addr + offset, sysex, dataOff, dataLen);
          }
          return;
        }
      } else if (addr < memAddr(0x020000)) {
        addr += memAddr(0x030110) - memAddr(0x010000);
      } else if (addr < memAddr(0x030000)) {
        addr += memAddr(0x040000) - memAddr(0x020000);
        final chanParts = _chantable[device & 0xF];
        if (chanParts[0] <= 8) {
          for (var partIx = 0; partIx <= 8; partIx++) {
            final chanPart = chanParts[partIx];
            if (chanPart > 8) break;
            final offset = chanPart == 8 ? 0 : chanPart * TimbreParam.size;
            _writeSysexGlobal(addr + offset, sysex, dataOff, dataLen);
          }
          return;
        }
      } else {
        return;
      }
    }
    _writeSysexGlobal(addr, sysex, dataOff, dataLen);
  }

  /// Port of `Synth::readSysex`: NYI upstream (empty).
  void _readSysex(int device, Uint8List sysex, int off, int len) {}

  // ----- System refresh / reset (Synth.cpp) -----

  int get _effectiveMasterTune => _masterTuneOverride <= 127
      ? _masterTuneOverride
      : _mt32ram.system.masterTune;
  int get _effectiveReverbMode => _reverbModeOverride <= 3
      ? _reverbModeOverride
      : _mt32ram.system.reverbMode;
  int get _effectiveReverbTime => _reverbTimeOverride <= 7
      ? _reverbTimeOverride
      : _mt32ram.system.reverbTime;
  int get _effectiveReverbLevel => _reverbLevelOverride <= 7
      ? _reverbLevelOverride
      : _mt32ram.system.reverbLevel;

  void _refreshSystemMasterTune() {
    // 171 is ~half a semitone. Bit32s arithmetic shift.
    _masterTunePitchDelta = (((_effectiveMasterTune - 64) * 171) >> 6).toSigned(
      32,
    );
  }

  void _refreshSystemReverbParameters() {
    if (_reverbOverridden) return;
    final mode = _effectiveReverbMode;
    final time = _effectiveReverbTime;
    final level = _effectiveReverbLevel;
    _reportHandler.onNewReverbMode(mode & 0xFF);
    _reportHandler.onNewReverbTime(time & 0xFF);
    _reportHandler.onNewReverbLevel(level & 0xFF);

    final oldReverbModel = _reverbModel;
    if (time == 0 && level == 0) {
      _reverbModel = null;
    } else {
      _reverbModel = _reverbModels[mode & 3];
    }
    if (!identical(_reverbModel, oldReverbModel)) {
      if (_preallocatedReverbMemory) {
        if (isReverbEnabled()) _reverbModel!.mute();
      } else {
        oldReverbModel?.close();
        if (isReverbEnabled()) _reverbModel!.open();
      }
    }
    if (isReverbEnabled()) {
      _reverbModel!.setParameters(time, level);
    }
  }

  void _refreshSystemReserveSettings() {
    final rset = Uint8List(9);
    final system = _mt32ram.system;
    for (var i = 0; i < 9; i++) {
      rset[i] = system.reserveSettings(i);
    }
    _partialManager?.setReserve(rset);
  }

  void _refreshSystemChanAssign(int firstPart, int lastPart) {
    for (var c = 0; c < 16; c++) {
      _chantable[c].fillRange(0, 9, 0xFF);
    }
    for (var i = 0; i <= 8; i++) {
      final part = _parts[i];
      if (part != null && i >= firstPart && i <= lastPart) {
        part.allSoundOff();
        part.resetAllControllers();
      }
      final chan = _mt32ram.system.chanAssign(i);
      if (chan > 15) continue;
      final chanParts = _chantable[chan];
      for (var j = 0; j <= 8; j++) {
        if (chanParts[j] > 8) {
          chanParts[j] = i & 0xFF; // Bit8u
          break;
        }
      }
    }
  }

  void _refreshSystemMasterVol() {
    if (_opened) _display?.masterVolumeChanged();
  }

  void _refreshSystem() {
    _refreshSystemMasterTune();
    _refreshSystemReverbParameters();
    _refreshSystemReserveSettings();
    _refreshSystemChanAssign(0, 8);
    _refreshSystemMasterVol();
  }

  void _reset() {
    if (!_opened) return;
    _reportHandler.onDeviceReset();
    _partialManager?.deactivateAll();
    _mt32ram.mem.setRange(
      _mt32ram.base,
      _mt32ram.base + MemParams.size,
      _mt32default.mem,
      _mt32default.base,
    );
    for (var i = 0; i < 9; i++) {
      final part = _parts[i];
      if (part == null) continue;
      part.reset();
      if (i != 8) {
        part.setProgram(_controlROMData[_controlROMMap!.programSettings + i]);
      } else {
        part.refresh();
      }
    }
    if (_masterVolumeOverride < _defaultMasterVolume) {
      _mt32ram.system.masterVol = _masterVolumeOverride;
    }
    _refreshSystem();
    _resetMasterTunePitchDelta();
    isActive();
  }

  void _resetMasterTunePitchDelta() {
    _masterTunePitchDelta = 0;
  }

  // ----- Display state (Synth.cpp) -----

  ({bool ledOn, String text}) getDisplayState({bool narrowLCD = false}) {
    if (!_opened || _display == null) {
      return (ledOn: false, text: ' ' * Display.lcdTextSize);
    }
    return _display!.getDisplayState(narrowLCD: narrowLCD);
  }

  // Compatibility name mirroring upstream bool+buffer return.
  bool getDisplayStateLed({bool narrowLCD = false}) =>
      getDisplayState(narrowLCD: narrowLCD).ledOn;

  void setMainDisplayMode() {
    if (_opened) _display?.setMainDisplayMode();
  }

  void setDisplayCompatibility(bool oldMT32CompatibilityEnabled) {
    _oldMT32DisplayFeatures = oldMT32CompatibilityEnabled;
  }

  bool isDisplayOldMT32Compatible() => _oldMT32DisplayFeatures;

  bool isDefaultDisplayOldMT32Compatible() {
    return _opened && (_controlROMFeatures?.oldMT32DisplayFeatures ?? false);
  }

  // ----- MIDI queue / playback (Synth.cpp) -----

  void flushMIDIQueue() {
    final queue = _midiQueue;
    if (queue == null) return;
    for (;;) {
      final event = queue.peekMidiEvent();
      if (event == null) break;
      if (!event.isSysex) {
        playMsgNow(event.shortMessageData);
      } else {
        playSysexNow(event.sysexData!);
      }
      queue.dropMidiEvent();
    }
    _lastReceivedMIDIEventTimestamp = _renderedSampleCount & 0xFFFFFFFF;
  }

  int setMIDIEventQueueSize(int useSize) {
    const maxQueueSize = 1 << 24;
    useSize &= 0xFFFFFFFF; // Bit32u
    if (_midiEventQueueSize == useSize) return useSize;
    var binarySize = 1;
    if (useSize < maxQueueSize) {
      while (binarySize < useSize) {
        binarySize <<= 1;
      }
    } else {
      binarySize = maxQueueSize;
    }
    _midiEventQueueSize = binarySize;
    if (_midiQueue != null) {
      flushMIDIQueue();
      _midiQueue = MidiEventQueue(
        binarySize,
        _midiEventQueueSysexStorageBufferSize,
      );
    }
    return binarySize;
  }

  void setMIDIEventQueueSysexStorageBufferSize(int size) {
    configureMIDIEventQueueSysexStorage(size);
  }

  void configureMIDIEventQueueSysexStorage(int storageBufferSize) {
    storageBufferSize &= 0xFFFFFFFF; // Bit32u
    if (_midiEventQueueSysexStorageBufferSize == storageBufferSize) return;
    _midiEventQueueSysexStorageBufferSize = storageBufferSize;
    if (_midiQueue != null) {
      flushMIDIQueue();
      _midiQueue = MidiEventQueue(_midiEventQueueSize, storageBufferSize);
    }
  }

  int _addMIDIInterfaceDelay(int len, int timestamp) {
    final transferTime =
        (len.toDouble() * _midiDataTransferRate).toInt() & 0xFFFFFFFF;
    // Dealing with wrapping: Bit32s difference sign test.
    final diff = (timestamp - _lastReceivedMIDIEventTimestamp) & 0xFFFFFFFF;
    if (diff.toSigned(32) < 0) {
      timestamp = _lastReceivedMIDIEventTimestamp;
    }
    timestamp = (timestamp + transferTime) & 0xFFFFFFFF;
    _lastReceivedMIDIEventTimestamp = timestamp;
    return timestamp;
  }

  int getInternalRenderedSampleCount() =>
      _renderedSampleCount & 0xFFFFFFFF; // Bit32u

  int getRenderedSampleCount() => getInternalRenderedSampleCount();

  bool playMsg(int msg) => playMsgAt(msg, _renderedSampleCount);

  bool playMsgAt(int msg, int timestamp) {
    msg &= 0xFFFFFFFF; // Bit32u
    timestamp &= 0xFFFFFFFF;
    if ((msg & 0xF8) == 0xF8) {
      _reportHandler.onMIDISystemRealtime(msg & 0xFF); // Bit8u
      return true;
    }
    final queue = _midiQueue;
    if (queue == null) return false;
    if (_midiDelayMode != MidiDelayMode.immediate) {
      timestamp = _addMIDIInterfaceDelay(getShortMessageLength(msg), timestamp);
    }
    if (!_activated) _activated = true;
    do {
      if (queue.pushShortMessage(msg, timestamp)) return true;
    } while (_reportHandler.onMIDIQueueOverflow());
    return false;
  }

  bool playSysex(Uint8List sysex) => playSysexAt(sysex, _renderedSampleCount);

  bool playSysexAt(Uint8List sysex, int timestamp) {
    timestamp &= 0xFFFFFFFF; // Bit32u
    final queue = _midiQueue;
    if (queue == null) return false;
    if (_midiDelayMode == MidiDelayMode.delayAll) {
      timestamp = _addMIDIInterfaceDelay(sysex.length, timestamp);
    }
    if (!_activated) _activated = true;
    do {
      if (queue.pushSysex(sysex, sysex.length, timestamp)) return true;
    } while (_reportHandler.onMIDIQueueOverflow());
    return false;
  }

  // Packed short-event helpers (brief API): status byte is the high
  // byte of the packed upstream word (bits 0..7 = status in the
  // upstream packing used by playMsgNow: chan in low nibble).
  void playShortEvent(int status, int data1) {
    playShortEvent3(status, data1, 0);
  }

  void playShortEvent3(int status, int data1, int data2) {
    final msg =
        ((data2 & 0xFF) << 16) | ((data1 & 0xFF) << 8) | (status & 0xFF);
    playMsg(msg);
  }

  void playMsgNow(int msg) {
    if (!_opened) return;
    msg &= 0xFFFFFFFF; // Bit32u
    final command = ((msg & 0xF0) >> 4) & 0xFF; // Bit8u
    if (command == 0x0F) return;
    if (command < 8) return;
    final chan = msg & 0xF; // Bit8u
    final data1 = ((msg & 0xFF00) >> 8) & 0xFF; // Bit8u
    final data2 = ((command & 0x0E) == 0x0C)
        ? 0
        : ((msg & 0xFF0000) >> 16) & 0xFF;
    if (data1 > 127 || data2 > 127) return;
    final chanParts = _chantable[chan & 0xF];
    if (chanParts[0] > 8) return;
    for (var i = _abortingPartIx; i <= 8; i++) {
      final partNum = chanParts[i];
      if (partNum > 8) break;
      _playUnpackedShortMessage(partNum, command, data1, data2);
      if (isAbortingPoly()) {
        _abortingPartIx = i;
        break;
      } else if (_abortingPartIx != 0) {
        _abortingPartIx = 0;
      }
    }
  }

  void playMsgOnPart(int partNum, int command, int data1, int data2) {
    if (!_opened) return;
    if (partNum > 8 || partNum < 0 || data1 > 127 || data2 > 127) return;
    _playUnpackedShortMessage(
      partNum,
      command & 0xFF,
      data1 & 0xFF,
      data2 & 0xFF,
    );
  }

  void _playUnpackedShortMessage(
    int partNum,
    int command,
    int data1,
    int data2,
  ) {
    if (!_activated) _activated = true;
    final part = _parts[partNum];
    if (part == null) return;
    switch (command) {
      case 0x8:
        part.noteOff(data1);
        break;
      case 0x9:
        if (data2 == 0) {
          part.noteOff(data1);
        } else if (part.getVolumeOverride() > 0) {
          part.noteOn(data1, data2);
        }
        break;
      case 0xB:
        switch (data1) {
          case 0x01:
            part.setModulation(data2);
            break;
          case 0x06:
            part.setDataEntryMSB(data2);
            break;
          case 0x07:
            part.setVolume(data2);
            break;
          case 0x0A:
            part.setPan(data2);
            break;
          case 0x0B:
            part.setExpression(data2);
            break;
          case 0x40:
            part.setHoldPedal(data2 >= 64);
            break;
          case 0x62:
          case 0x63:
            part.setNRPN();
            break;
          case 0x64:
            part.setRPNLSB(data2);
            break;
          case 0x65:
            part.setRPNMSB(data2);
            break;
          case 0x79:
            part.resetAllControllers();
            break;
          case 0x7B:
            part.allNotesOff();
            break;
          case 0x7C:
          case 0x7D:
          case 0x7E:
          case 0x7F:
            part.setHoldPedal(false);
            part.allNotesOff();
            break;
          default:
            return;
        }
        _display?.midiMessagePlayed();
        break;
      case 0xC:
        part.setProgram(data1);
        if (partNum < 8) {
          _display?.midiMessagePlayed();
          _display?.programChanged(partNum & 0xFF); // Bit8u
        }
        break;
      case 0xE:
        part.setBend(((data2 << 7) | data1) & 0xFFFFFFFF);
        _display?.midiMessagePlayed();
        break;
      default:
        return;
    }
    _reportHandler.onMIDIMessagePlayed();
  }

  void playSysexNow(Uint8List sysex) {
    final len = sysex.length;
    if (len < 2) return;
    if (sysex[0] != 0xF0) return;
    var endPos = 1;
    for (; endPos < len; endPos++) {
      if (sysex[endPos] == 0xF7) break;
    }
    if (endPos == len) return;
    _playSysexWithoutFraming(sysex, 1, endPos - 1);
  }

  void _playSysexWithoutFraming(Uint8List sysex, int off, int len) {
    if (len < 4) return;
    if (sysex[off] != sysexManufacturerRoland) return;
    if (sysex[off + 2] == sysexMdlD50) return;
    if (sysex[off + 2] != sysexMdlMt32) return;
    _playSysexWithoutHeader(
      sysex[off + 1],
      sysex[off + 3],
      sysex,
      off + 4,
      len - 4,
    );
  }

  void _playSysexWithoutHeader(
    int device,
    int command,
    Uint8List sysex,
    int off,
    int len,
  ) {
    if (device > 0x10) return;
    if (len < 2) return;
    var checksum = (-0) & 0xFFFFFFFF;
    for (var i = 0; i < len - 1; i++) {
      checksum = (checksum - sysex[off + i]) & 0xFFFFFFFF;
    }
    checksum &= 0x7F;
    if (checksum != sysex[off + len - 1]) {
      if (_opened) _display?.checksumErrorOccurred();
      return;
    }
    len -= 1; // Exclude checksum
    switch (command) {
      case sysexCmdEod:
        return;
      case sysexCmdWsd:
        break;
      case sysexCmdDat:
      case sysexCmdDt1:
        _writeSysex(device, sysex, off, len);
        break;
      case sysexCmdRqd:
        if (_hasActivePartialsInternal()) break;
        // Fall-through (Dart switch has no fall-through; handled below)
        _readSysex(device, sysex, off, len);
        break;
      case sysexCmdRq1:
        _readSysex(device, sysex, off, len);
        break;
      default:
        return;
    }
  }

  // ----- State queries / rendering (Synth.cpp) -----

  bool _hasActivePartialsInternal() {
    if (!_opened) return false;
    final pm = _partialManager;
    if (pm == null) return false;
    for (var i = 0; i < getPartialCount(); i++) {
      if (pm.getPartial(i).isActive()) return true;
    }
    return false;
  }

  bool hasActivePartials() => _hasActivePartialsInternal();

  bool isActive() {
    if (!_opened) return false;
    final queue = _midiQueue;
    if ((queue != null && !queue.isEmpty) || hasActivePartials()) {
      return true;
    }
    if (isReverbEnabled() && _reverbModel!.isActive()) return true;
    _activated = false;
    return false;
  }

  List<bool> getPartStatesList() {
    final states = List<bool>.filled(9, false);
    if (!_opened) return states;
    for (var i = 0; i < 9; i++) {
      final part = _parts[i];
      states[i] = part != null && part.getActiveNonReleasingPartialCount() > 0;
    }
    return states;
  }

  int getPartStates() {
    if (!_opened) return 0;
    final states = getPartStatesList();
    var bitSet = 0;
    for (var i = 8; i >= 0; i--) {
      bitSet = (bitSet << 1) | (states[i] ? 1 : 0);
    }
    return bitSet & 0xFFFFFFFF; // Bit32u
  }

  List<PartialState> getPartialStates() {
    final count = getPartialCount();
    final states = List<PartialState>.filled(count, PartialState.inactive);
    if (!_opened) return states;
    final pm = _partialManager!;
    for (var i = 0; i < count; i++) {
      states[i] = _getPartialState(pm, i);
    }
    return states;
  }

  Uint8List getPackedPartialStates() {
    final count = getPartialCount();
    final packed = Uint8List((count + 3) >> 2);
    if (!_opened) return packed;
    final pm = _partialManager!;
    for (var quart = 0; 4 * quart < count; quart++) {
      var value = 0;
      for (var i = 0; i < 4; i++) {
        final partialNum = 4 * quart + i;
        if (count <= partialNum) break;
        final state = _getPartialState(pm, partialNum);
        value |= (state.index & 3) << (2 * i);
      }
      packed[quart] = value & 0xFF; // Bit8u
    }
    return packed;
  }

  List<NoteVelocityStruct> getPlayingNoteStates(int partNumber) {
    final result = <NoteVelocityStruct>[];
    if (!_opened || partNumber < 0 || partNumber > 8) return result;
    final part = _parts[partNumber];
    if (part == null) return result;
    var poly = part.getFirstActivePoly();
    while (poly != null) {
      result.add(
        NoteVelocityStruct(poly.getKey() & 0xFF, poly.getVelocity() & 0xFF),
      ); // Bit8u
      poly = poly.getNext();
    }
    return result;
  }

  List<int> getPlayingNotes(int partNumber) {
    return getPlayingNoteStates(partNumber).map((n) => n.key).toList();
  }

  NoteVelocityStruct? getNoteVelocityState(int partNumber, int index) {
    final notes = getPlayingNoteStates(partNumber);
    if (index < 0 || index >= notes.length) return null;
    return notes[index];
  }

  String? getPatchName(int partNumber) {
    if (!_opened || partNumber < 0 || partNumber > 8) return null;
    return _parts[partNumber]?.getCurrentInstr();
  }

  String getSoundGroupNameForPart(Part part) {
    final patch = part.getPatchTemp().patch;
    return getSoundGroupName(patch.timbreGroup, patch.timbreNum) ?? '';
  }

  String? getSoundGroupName(int timbreGroup, int timbreNumber) {
    final names = _soundGroupNames;
    final map = _controlROMMap;
    if (names == null || map == null) return null;
    // Upstream case 1 falls through to case 0 with timbreNumber += 64.
    if (timbreGroup == 1) timbreNumber += 64;
    switch (timbreGroup) {
      case 1:
      case 0:
        final ix = _soundGroupIx[timbreNumber & 0x7F];
        if (ix >= names.length) return null;
        return names[ix];
      case 2:
        return names[map.soundGroupsCount - 2];
      case 3:
        return names[map.soundGroupsCount - 1];
      default:
        return null;
    }
  }

  bool tryGetSoundGroupName(
    int timbreGroup,
    int timbreNumber,
    List<String> out,
  ) {
    if (!_opened || timbreNumber < 0 || timbreNumber > 63) return false;
    final name = getSoundGroupName(timbreGroup, timbreNumber);
    if (name == null) return false;
    out.add(name.length > 7 ? name.substring(0, 7) : name);
    return true;
  }

  String? getSoundName(int timbreGroup, int timbreNumber) {
    if (!_opened || timbreGroup < 0 || timbreGroup > 3) return null;
    final map = _controlROMMap!;
    final inGroup = timbreGroup == 3 ? map.timbreRCount : 64;
    if (timbreNumber < 0 || timbreNumber >= inGroup) return null;
    final common = _mt32ram
        .timbres(timbreGroup * 64 + timbreNumber)
        .timbre
        .common;
    if (common.partialMute == 0) return null;
    return common.name;
  }

  // ----- Rendering -----

  void render(Int16List stream, int frames) {
    if (frames <= 0) return;
    if (_opened) {
      _renderer?._renderStereoInt(stream, frames);
    } else {
      muteSampleBuffer(stream, frames << 1);
    }
  }

  /// Port of upstream `Synth::render(float*, Bit32u)`: float
  /// (normalised unity-scale) interleaved stereo output. On an
  /// integer-selected synth the int render is converted per sample
  /// (upstream `RendererImpl<IntSample>::render(FloatSample*)`).
  void renderFloat(Float32List stream, int frames) {
    if (frames <= 0) return;
    if (_opened) {
      _renderer?._renderStereoFloat(stream, frames);
    } else {
      muteFloatSampleBuffer(stream, frames << 1);
    }
  }

  void renderStreams(DacOutputStreams streams, int frames) {
    if (frames <= 0) return;
    if (_opened) {
      _renderer?._renderStreams(streams, frames);
    } else {
      muteSampleBuffer(streams.nonReverbLeft, frames);
      muteSampleBuffer(streams.nonReverbRight, frames);
      muteSampleBuffer(streams.reverbDryLeft, frames);
      muteSampleBuffer(streams.reverbDryRight, frames);
      muteSampleBuffer(streams.reverbWetLeft, frames);
      muteSampleBuffer(streams.reverbWetRight, frames);
    }
  }

  void renderStreams6(
    Int16List? nonReverbLeft,
    Int16List? nonReverbRight,
    Int16List? reverbDryLeft,
    Int16List? reverbDryRight,
    Int16List? reverbWetLeft,
    Int16List? reverbWetRight,
    int frames,
  ) {
    renderStreams(
      DacOutputStreams(
        nonReverbLeft: nonReverbLeft,
        nonReverbRight: nonReverbRight,
        reverbDryLeft: reverbDryLeft,
        reverbDryRight: reverbDryRight,
        reverbWetLeft: reverbWetLeft,
        reverbWetRight: reverbWetRight,
      ),
      frames,
    );
  }
}

/// Port of upstream `RendererImpl<Sample>` (Synth.cpp) for both
/// sample types. DAC streams are produced in event-sized chunks
/// into the tmp buffers, then mixed down through the analog stage
/// in passes of at most [maxSamplesPerRun] output frames (upstream
/// `doRender`: `doRenderStreams(tmp, analog.getDACStreamsLength(
/// passLen))` followed by `analog.process(..., passLen)`).
class _Renderer {
  final Synth _synth;

  final Int16List _tmpNonReverbLeft = Int16List(maxSamplesPerRun);
  final Int16List _tmpNonReverbRight = Int16List(maxSamplesPerRun);
  final Int16List _tmpReverbDryLeft = Int16List(maxSamplesPerRun);
  final Int16List _tmpReverbDryRight = Int16List(maxSamplesPerRun);
  final Int16List _tmpReverbWetLeft = Int16List(maxSamplesPerRun);
  final Int16List _tmpReverbWetRight = Int16List(maxSamplesPerRun);

  final Float32List _tmpFloatNonReverbLeft = Float32List(maxSamplesPerRun);
  final Float32List _tmpFloatNonReverbRight = Float32List(maxSamplesPerRun);
  final Float32List _tmpFloatReverbDryLeft = Float32List(maxSamplesPerRun);
  final Float32List _tmpFloatReverbDryRight = Float32List(maxSamplesPerRun);
  final Float32List _tmpFloatReverbWetLeft = Float32List(maxSamplesPerRun);
  final Float32List _tmpFloatReverbWetRight = Float32List(maxSamplesPerRun);

  // Conversion scratch for doRenderAndConvert passes.
  final Int16List _cnvInt = Int16List(maxSamplesPerRun << 1);
  final Float32List _cnvFloat = Float32List(maxSamplesPerRun << 1);

  _Renderer(this._synth);

  bool get _isFloat => _synth._activeRendererType == RendererType.float;

  void _updateDisplayState() {
    final display = _synth._display;
    if (display == null) return;
    final state = display.checkDisplayStateUpdated();
    final handler = _synth._reportHandler;
    if (state.ledUpdated) {
      handler.onMidiMessageLEDStateUpdated(state.ledState);
    }
    if (state.lcdUpdated) handler.onLCDStateUpdated();
  }

  void _produceLA32Output(Int16List buffer, int len) {
    switch (_synth._dacInputMode) {
      case DacInputMode.generation2:
        for (var i = 0; i < len; i++) {
          // Bit16s bit manipulation on the unsigned 16-bit pattern.
          final v = buffer[i] & 0xFFFF;
          buffer[i] = ((v & 0x8000) | ((v << 1) & 0x7FFE) | ((v >> 14) & 0x1))
              .toSigned(16);
        }
        break;
      case DacInputMode.nice:
        for (var i = 0; i < len; i++) {
          buffer[i] = clipSampleEx(buffer[i] << 1);
        }
        break;
      default:
        break;
    }
  }

  void _convertSamplesToOutput(Int16List buffer, int len) {
    if (_synth._dacInputMode == DacInputMode.generation1) {
      for (var i = 0; i < len; i++) {
        final v = buffer[i] & 0xFFFF;
        buffer[i] = ((v & 0x8000) | ((v << 1) & 0x7FFE)).toSigned(16);
      }
    }
  }

  // Port of upstream `produceDistortedSample` (Synth.cpp).
  static double _produceDistortedSample(double sample) {
    if (sample < -1.0) return sample + 2.0;
    if (1.0 < sample) return sample - 2.0;
    return sample;
  }

  /// Port of `RendererImpl<FloatSample>::produceLA32Output`.
  void _produceLA32OutputFloat(Float32List buffer, int len) {
    switch (_synth._dacInputMode) {
      case DacInputMode.nice:
        for (var i = 0; i < len; i++) {
          buffer[i] = buffer[i] * 2.0;
        }
        break;
      case DacInputMode.generation2:
        for (var i = 0; i < len; i++) {
          buffer[i] = _produceDistortedSample(2.0 * buffer[i]);
        }
        break;
      default:
        break;
    }
  }

  /// Port of `RendererImpl<FloatSample>::convertSamplesToOutput`.
  void _convertSamplesToOutputFloat(Float32List buffer, int len) {
    if (_synth._dacInputMode == DacInputMode.generation1) {
      for (var i = 0; i < len; i++) {
        buffer[i] = _produceDistortedSample(2.0 * buffer[i]);
      }
    }
  }

  /// Port of `RendererImpl<IntSample>::produceStreams` writing into
  /// the six tmp buffers at [offset] (upstream advances stream
  /// pointers per chunk; user streams are copied out by callers).
  void _produceStreamsInt(int len, int offset) {
    final synth = _synth;
    final nonReverbLeft = Int16List.sublistView(_tmpNonReverbLeft, offset);
    final nonReverbRight = Int16List.sublistView(_tmpNonReverbRight, offset);
    final reverbDryLeft = Int16List.sublistView(_tmpReverbDryLeft, offset);
    final reverbDryRight = Int16List.sublistView(_tmpReverbDryRight, offset);
    final reverbWetLeft = Int16List.sublistView(_tmpReverbWetLeft, offset);
    final reverbWetRight = Int16List.sublistView(_tmpReverbWetRight, offset);
    if (synth._activated) {
      muteSampleBuffer(nonReverbLeft, len);
      muteSampleBuffer(nonReverbRight, len);
      muteSampleBuffer(reverbDryLeft, len);
      muteSampleBuffer(reverbDryRight, len);

      final pm = synth._partialManager!;
      for (var i = 0; i < synth.getPartialCount(); i++) {
        if (pm.shouldReverb(i)) {
          pm.produceOutput(i, reverbDryLeft, reverbDryRight, len);
        } else {
          pm.produceOutput(i, nonReverbLeft, nonReverbRight, len);
        }
      }

      _produceLA32Output(reverbDryLeft, len);
      _produceLA32Output(reverbDryRight, len);

      if (synth.isReverbEnabled()) {
        synth._reverbModel!.process(
          reverbDryLeft,
          reverbDryRight,
          reverbWetLeft,
          reverbWetRight,
          len,
        );
        _convertSamplesToOutput(reverbWetLeft, len);
        _convertSamplesToOutput(reverbWetRight, len);
      } else {
        muteSampleBuffer(reverbWetLeft, len);
        muteSampleBuffer(reverbWetRight, len);
      }

      _produceLA32Output(nonReverbLeft, len);
      _convertSamplesToOutput(nonReverbLeft, len);
      _produceLA32Output(nonReverbRight, len);
      _convertSamplesToOutput(nonReverbRight, len);
      _convertSamplesToOutput(reverbDryLeft, len);
      _convertSamplesToOutput(reverbDryRight, len);
    } else {
      muteSampleBuffer(nonReverbLeft, len);
      muteSampleBuffer(nonReverbRight, len);
      muteSampleBuffer(reverbDryLeft, len);
      muteSampleBuffer(reverbDryRight, len);
      muteSampleBuffer(reverbWetLeft, len);
      muteSampleBuffer(reverbWetRight, len);
    }

    synth._partialManager?.clearAlreadyOutputed();
    // Bit32u wrapping increment.
    synth._renderedSampleCount =
        (synth._renderedSampleCount + len) & 0xFFFFFFFF;
    _updateDisplayState();
  }

  /// Port of `RendererImpl<FloatSample>::produceStreams` writing
  /// into the six float tmp buffers at [offset].
  void _produceStreamsFloat(int len, int offset) {
    final synth = _synth;
    final nonReverbLeft = Float32List.sublistView(
      _tmpFloatNonReverbLeft,
      offset,
    );
    final nonReverbRight = Float32List.sublistView(
      _tmpFloatNonReverbRight,
      offset,
    );
    final reverbDryLeft = Float32List.sublistView(
      _tmpFloatReverbDryLeft,
      offset,
    );
    final reverbDryRight = Float32List.sublistView(
      _tmpFloatReverbDryRight,
      offset,
    );
    final reverbWetLeft = Float32List.sublistView(
      _tmpFloatReverbWetLeft,
      offset,
    );
    final reverbWetRight = Float32List.sublistView(
      _tmpFloatReverbWetRight,
      offset,
    );
    if (synth._activated) {
      muteFloatSampleBuffer(nonReverbLeft, len);
      muteFloatSampleBuffer(nonReverbRight, len);
      muteFloatSampleBuffer(reverbDryLeft, len);
      muteFloatSampleBuffer(reverbDryRight, len);

      final pm = synth._partialManager!;
      for (var i = 0; i < synth.getPartialCount(); i++) {
        if (pm.shouldReverb(i)) {
          pm.produceOutputFloat(i, reverbDryLeft, reverbDryRight, len);
        } else {
          pm.produceOutputFloat(i, nonReverbLeft, nonReverbRight, len);
        }
      }

      _produceLA32OutputFloat(reverbDryLeft, len);
      _produceLA32OutputFloat(reverbDryRight, len);

      if (synth.isReverbEnabled()) {
        synth._reverbModel!.processFloat(
          reverbDryLeft,
          reverbDryRight,
          reverbWetLeft,
          reverbWetRight,
          len,
        );
        _convertSamplesToOutputFloat(reverbWetLeft, len);
        _convertSamplesToOutputFloat(reverbWetRight, len);
      } else {
        muteFloatSampleBuffer(reverbWetLeft, len);
        muteFloatSampleBuffer(reverbWetRight, len);
      }

      _produceLA32OutputFloat(nonReverbLeft, len);
      _convertSamplesToOutputFloat(nonReverbLeft, len);
      _produceLA32OutputFloat(nonReverbRight, len);
      _convertSamplesToOutputFloat(nonReverbRight, len);
      _convertSamplesToOutputFloat(reverbDryLeft, len);
      _convertSamplesToOutputFloat(reverbDryRight, len);
    } else {
      muteFloatSampleBuffer(nonReverbLeft, len);
      muteFloatSampleBuffer(nonReverbRight, len);
      muteFloatSampleBuffer(reverbDryLeft, len);
      muteFloatSampleBuffer(reverbDryRight, len);
      muteFloatSampleBuffer(reverbWetLeft, len);
      muteFloatSampleBuffer(reverbWetRight, len);
    }

    synth._partialManager?.clearAlreadyOutputed();
    synth._renderedSampleCount =
        (synth._renderedSampleCount + len) & 0xFFFFFFFF;
    _updateDisplayState();
  }

  /// Port of `RendererImpl::doRenderStreams` event loop over
  /// [frames] DAC frames; [consume] produces and consumes each
  /// chunk (via `_produceStreamsInt`/`_produceStreamsFloat`).
  void _produceWithEvents(int frames, void Function(int len) consume) {
    final synth = _synth;
    final queue = synth._midiQueue!;
    var remaining = frames;
    while (remaining > 0) {
      var thisLen = 1;
      if (!synth.isAbortingPoly()) {
        final nextEvent = queue.peekMidiEvent();
        // Bit32s wrapping difference.
        var samplesToNextEvent = nextEvent != null
            ? ((nextEvent.timestamp - synth._renderedSampleCount) & 0xFFFFFFFF)
                  .toSigned(32)
            : maxSamplesPerRun;
        if (samplesToNextEvent > 0) {
          thisLen = remaining > maxSamplesPerRun ? maxSamplesPerRun : remaining;
          if (thisLen > samplesToNextEvent) thisLen = samplesToNextEvent;
        } else {
          if (!nextEvent!.isSysex) {
            synth.playMsgNow(nextEvent.shortMessageData);
            if (!synth.isAbortingPoly()) queue.dropMidiEvent();
          } else {
            synth.playSysexNow(nextEvent.sysexData!);
            queue.dropMidiEvent();
          }
        }
      }
      consume(thisLen);
      remaining -= thisLen;
    }
  }

  void _copySegment(
    Int16List? dst,
    int dstFrameOffset,
    Int16List src,
    int len,
  ) {
    if (dst == null) return;
    dst.setRange(dstFrameOffset, dstFrameOffset + len, src, 0);
  }

  void _copySegmentFloat(
    Int16List? dst,
    int dstFrameOffset,
    Float32List src,
    int len,
  ) {
    if (dst == null) return;
    for (var i = 0; i < len; i++) {
      dst[dstFrameOffset + i] = Synth.convertSampleToInt(src[i]);
    }
  }

  void _renderStreams(DacOutputStreams streams, int frames) {
    var offset = 0;
    if (_isFloat) {
      // Upstream doRenderAndConvertStreams: produce DAC streams in
      // the renderer's own sample type, then convert per sample.
      _produceWithEvents(frames, (len) {
        _produceStreamsFloat(len, 0);
        _copySegmentFloat(
          streams.nonReverbLeft,
          offset,
          _tmpFloatNonReverbLeft,
          len,
        );
        _copySegmentFloat(
          streams.nonReverbRight,
          offset,
          _tmpFloatNonReverbRight,
          len,
        );
        _copySegmentFloat(
          streams.reverbDryLeft,
          offset,
          _tmpFloatReverbDryLeft,
          len,
        );
        _copySegmentFloat(
          streams.reverbDryRight,
          offset,
          _tmpFloatReverbDryRight,
          len,
        );
        _copySegmentFloat(
          streams.reverbWetLeft,
          offset,
          _tmpFloatReverbWetLeft,
          len,
        );
        _copySegmentFloat(
          streams.reverbWetRight,
          offset,
          _tmpFloatReverbWetRight,
          len,
        );
        offset += len;
      });
      return;
    }
    _produceWithEvents(frames, (len) {
      _produceStreamsInt(len, 0);
      _copySegment(streams.nonReverbLeft, offset, _tmpNonReverbLeft, len);
      _copySegment(streams.nonReverbRight, offset, _tmpNonReverbRight, len);
      _copySegment(streams.reverbDryLeft, offset, _tmpReverbDryLeft, len);
      _copySegment(streams.reverbDryRight, offset, _tmpReverbDryRight, len);
      _copySegment(streams.reverbWetLeft, offset, _tmpReverbWetLeft, len);
      _copySegment(streams.reverbWetRight, offset, _tmpReverbWetRight, len);
      offset += len;
    });
  }

  /// Port of `RendererImpl::doRender` (int): DAC streams are
  /// produced for `analog.getDACStreamsLength(passLen)` frames per
  /// pass, then mixed down by `Analog.processInt`.
  void _doRenderInt(Int16List stream, int frames) {
    final synth = _synth;
    final analog = synth._analog!;
    if (!synth._activated) {
      synth._renderedSampleCount =
          (synth._renderedSampleCount + analog.getDACStreamsLength(frames)) &
          0xFFFFFFFF;
      analog.processInt(null, null, null, null, null, null, null, frames);
      muteSampleBuffer(stream, frames << 1);
      _updateDisplayState();
      return;
    }
    var offset = 0;
    var remaining = frames;
    while (remaining > 0) {
      final passLen = remaining > maxSamplesPerRun
          ? maxSamplesPerRun
          : remaining;
      final dacLen = analog.getDACStreamsLength(passLen);
      var fill = 0;
      _produceWithEvents(dacLen, (len) {
        _produceStreamsInt(len, fill);
        fill += len;
      });
      analog.processInt(
        Int16List.sublistView(stream, offset << 1),
        _tmpNonReverbLeft,
        _tmpNonReverbRight,
        _tmpReverbDryLeft,
        _tmpReverbDryRight,
        _tmpReverbWetLeft,
        _tmpReverbWetRight,
        passLen,
      );
      offset += passLen;
      remaining -= passLen;
    }
  }

  /// Port of `RendererImpl::doRender` (float), via
  /// `Analog.processFloat`.
  void _doRenderFloat(Float32List stream, int frames) {
    final synth = _synth;
    final analog = synth._analog!;
    if (!synth._activated) {
      synth._renderedSampleCount =
          (synth._renderedSampleCount + analog.getDACStreamsLength(frames)) &
          0xFFFFFFFF;
      analog.processFloat(null, null, null, null, null, null, null, frames);
      muteFloatSampleBuffer(stream, frames << 1);
      _updateDisplayState();
      return;
    }
    var offset = 0;
    var remaining = frames;
    while (remaining > 0) {
      final passLen = remaining > maxSamplesPerRun
          ? maxSamplesPerRun
          : remaining;
      final dacLen = analog.getDACStreamsLength(passLen);
      var fill = 0;
      _produceWithEvents(dacLen, (len) {
        _produceStreamsFloat(len, fill);
        fill += len;
      });
      analog.processFloat(
        Float32List.sublistView(stream, offset << 1),
        _tmpFloatNonReverbLeft,
        _tmpFloatNonReverbRight,
        _tmpFloatReverbDryLeft,
        _tmpFloatReverbDryRight,
        _tmpFloatReverbWetLeft,
        _tmpFloatReverbWetRight,
        passLen,
      );
      offset += passLen;
      remaining -= passLen;
    }
  }

  /// `RendererImpl<Sample>::render(IntSample*)`: direct on an int
  /// synth, `doRenderAndConvert` on a float synth.
  void _renderStereoInt(Int16List stream, int frames) {
    if (!_isFloat) {
      _doRenderInt(stream, frames);
      return;
    }
    var offset = 0;
    var remaining = frames;
    while (remaining > 0) {
      final passLen = remaining > maxSamplesPerRun
          ? maxSamplesPerRun
          : remaining;
      _doRenderFloat(_cnvFloat, passLen);
      for (var i = 0; i < passLen << 1; i++) {
        stream[(offset << 1) + i] = Synth.convertSampleToInt(_cnvFloat[i]);
      }
      offset += passLen;
      remaining -= passLen;
    }
  }

  /// `RendererImpl<Sample>::render(FloatSample*)`: direct on a
  /// float synth, `doRenderAndConvert` on an int synth.
  void _renderStereoFloat(Float32List stream, int frames) {
    if (_isFloat) {
      _doRenderFloat(stream, frames);
      return;
    }
    var offset = 0;
    var remaining = frames;
    while (remaining > 0) {
      final passLen = remaining > maxSamplesPerRun
          ? maxSamplesPerRun
          : remaining;
      _doRenderInt(_cnvInt, passLen);
      for (var i = 0; i < passLen << 1; i++) {
        stream[(offset << 1) + i] = Synth.convertSampleToFloat(_cnvInt[i]);
      }
      offset += passLen;
      remaining -= passLen;
    }
  }
}
