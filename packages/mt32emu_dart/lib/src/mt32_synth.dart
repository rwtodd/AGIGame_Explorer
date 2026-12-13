// Copyright (C) 2003, 2004, 2005, 2006, 2008, 2009 Dean Beeler, Jerome Fisher
// Copyright (C) 2011-2024 Dean Beeler, Jerome Fisher, Sergey V. Mikayev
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
// Pure-Dart port of the session wrapper around Synth (Synth.h / Synth.cpp)
// from munt libmt32emu 2.8.4. This class has no direct upstream counterpart:
// it packages the transliterated [Synth] the way the flutter_agigame FFI
// session (`Mt32EmuSynth` in lib/audio/midi/mt32emu_ffi.dart) packages the
// native library, so the app can swap backends behind one surface.

import 'dart:typed_data';

import 'enumerations.dart';
import 'report_handler.dart';
import 'rom_info.dart';
import 'sample_rate_converter.dart';
import 'synth.dart';

/// One open MT-32 synth session at the native 32 kHz rate.
///
/// ### Tracker / host usage
///
/// ```dart
/// final control = File('CM32L_CONTROL.ROM').readAsBytesSync();
/// final pcm = File('CM32L_PCM.ROM').readAsBytesSync();
/// final synth = Mt32Synth.fromRomBytes(
///   controlRomBytes: control,
///   pcmRomBytes: pcm,
/// );
/// addTearDown(synth.dispose);
///
/// // (After the usual DT1 init writes: partial reserve, master volume.)
/// synth.sendShort(0xC1, 0); // program change, MIDI channel 2
/// synth.sendShort(0x91, 60, 100); // note on C4
/// final out = Int16List(4096 * 2);
/// synth.render(out, 4096); // one 128 ms block, interleaved stereo
/// synth.sendShort(0x81, 60, 0); // note off
/// final voices = synth.activePartialCount; // for a tracker scope/LCD
/// ```
///
/// Semantics mirror the FFI session this replaces:
///
/// - The MIDI event queue is widened to [midiQueueSize] *before*
///   [Synth.open] (default 8192, upstream default is 1024).
/// - A queue-full result from a queued message drops the message and
///   increments [droppedMessageCount]; it never throws into the caller.
/// - Output defaults to the native [nativeSampleRate] (32000 Hz,
///   digital-only path): no analog LPF modes, no sample-rate
///   conversion. Pass [analogOutputMode] for analog LPF emulation
///   rates, [floatRenderer] for the float wave generator, and
///   [outputSampleRate] to resample output to a host rate.
/// - Any use after [dispose] throws [StateError]. [dispose] itself is
///   idempotent.
///
/// Single-isolate only, like the underlying [Synth]: create, use, and
/// dispose in one isolate/thread.
class Mt32Synth {
  final Synth _synth;
  final RomInfo _controlRomInfo;
  final RomInfo _pcmRomInfo;
  final AnalogOutputMode _analogOutputMode;
  final bool _floatRenderer;
  final double _outputSampleRate;
  final SamplerateConversionQuality _srcQuality;
  final SampleRateConverter? _converter;

  bool _disposed = false;
  int _droppedMessageCount = 0;

  Mt32Synth._(
    this._synth,
    this._controlRomInfo,
    this._pcmRomInfo, {
    required this._analogOutputMode,
    required this._floatRenderer,
    required this._outputSampleRate,
    required this._srcQuality,
    required this._converter,
  });

  /// Opens a synth from already-identified ROM images.
  ///
  /// Throws [StateError] when [Synth.open] reports failure (incompatible
  /// control/PCM pairing for the machine configuration, mostly).
  factory Mt32Synth.open({
    required RomImage controlRom,
    required RomImage pcmRom,
    int partialCount = 32,
    int midiQueueSize = 8192,
    ReportHandler? reportHandler,
    int tvpJitterSeed = 1,
    AnalogOutputMode analogOutputMode = AnalogOutputMode.digitalOnly,
    bool floatRenderer = false,
    double outputSampleRate = 0,
    SamplerateConversionQuality srcQuality = SamplerateConversionQuality.good,
  }) {
    if (outputSampleRate < 0 || outputSampleRate.isNaN) {
      throw ArgumentError.value(
        outputSampleRate,
        'outputSampleRate',
        'must be 0 (synth native rate) or positive',
      );
    }
    final synth = Synth(reportHandler, tvpJitterSeed);
    // Widen the MIDI queue before open(), matching the FFI session.
    synth.setMIDIEventQueueSize(midiQueueSize);
    if (floatRenderer) {
      // Renderer selection must happen before open() (upstream
      // creates the renderer in openSynth).
      synth.selectRendererType(RendererType.float);
    }
    final opened = synth.open(
      controlRom,
      pcmRom,
      usePartialCount: partialCount,
      analogOutputMode: analogOutputMode,
    );
    if (!opened) {
      synth.close();
      throw StateError(
        'Mt32Synth: Synth.open failed for control ROM '
        '"${controlRom.info.shortName}" and PCM ROM '
        '"${pcmRom.info.shortName}" (incompatible pairing?)',
      );
    }
    // Sample-rate conversion only when an explicit output rate
    // differs from the synth's analog stereo output rate; equal
    // rates need no converter (the converter would delegate
    // anyway), and 0 means "synth native rate, no conversion".
    SampleRateConverter? converter;
    if (outputSampleRate > 0 &&
        outputSampleRate != synth.getStereoOutputSampleRate()) {
      converter = SampleRateConverter(synth, outputSampleRate, srcQuality);
    }
    return Mt32Synth._(
      synth,
      controlRom.info,
      pcmRom.info,
      analogOutputMode: analogOutputMode,
      floatRenderer: floatRenderer,
      outputSampleRate: outputSampleRate,
      srcQuality: srcQuality,
      converter: converter,
    );
  }

  /// Identifies one ROM image from [a], or merges two half images.
  ///
  /// With only [a], this is [RomImage.fromBytes]. With [b] given, both
  /// buffers are identified first, then [RomImage.merge] is tried in
  /// both orders (the pair check in `merge` is directional). Throws
  /// [ArgumentError] when identification or merging fails.
  static RomImage _identifyMerge(Uint8List a, [Uint8List? b]) {
    if (b == null) {
      try {
        return RomImage.fromBytes(a);
      } on ArgumentError catch (e) {
        throw ArgumentError.value(
          a.length,
          'bytes',
          'ROM bytes do not match any known ROM image '
              '(size/SHA1 not in the known-ROM list): $e',
        );
      }
    }
    final RomImage imageA;
    final RomImage imageB;
    try {
      imageA = RomImage.fromBytes(a);
    } on ArgumentError catch (e) {
      throw ArgumentError.value(
        a.length,
        'bytes',
        'first ROM bytes are not a known ROM image: $e',
      );
    }
    try {
      imageB = RomImage.fromBytes(b);
    } on ArgumentError catch (e) {
      throw ArgumentError.value(
        b.length,
        'bytes',
        'second ROM bytes are not a known ROM image, so the pair '
            'cannot be merged: $e',
      );
    }
    // Upstream mergePartialROMs is directional (the pair pointer check
    // plus firstHalf/secondHalf and mux0/mux1 branches), so try both.
    final merged =
        RomImage.merge(imageA, imageB) ?? RomImage.merge(imageB, imageA);
    if (merged == null) {
      throw ArgumentError(
        'ROM images "${imageA.info.shortName}" and '
        '"${imageB.info.shortName}" do not form a known pair and '
        'cannot be merged into a full ROM image',
      );
    }
    return merged;
  }

  /// Opens a synth from ROM bytes.
  ///
  /// [controlRomPart2] / [pcmRomPart2] are the second halves for ROMs
  /// supplied as split pairs (e.g. `MT32_CONTROL_1.ROM`/`_2.ROM` mux
  /// halves, or the MT-32 PCM low/high halves); omit them for full
  /// images. Throws [ArgumentError] for unidentified bytes and
  /// [StateError] when the identified pair cannot be opened together.
  factory Mt32Synth.fromRomBytes({
    required Uint8List controlRomBytes,
    Uint8List? controlRomPart2,
    required Uint8List pcmRomBytes,
    Uint8List? pcmRomPart2,
    int partialCount = 32,
    int midiQueueSize = 8192,
    ReportHandler? reportHandler,
    int tvpJitterSeed = 1,
    AnalogOutputMode analogOutputMode = AnalogOutputMode.digitalOnly,
    bool floatRenderer = false,
    double outputSampleRate = 0,
    SamplerateConversionQuality srcQuality = SamplerateConversionQuality.good,
  }) {
    return Mt32Synth.open(
      controlRom: _identifyMerge(controlRomBytes, controlRomPart2),
      pcmRom: _identifyMerge(pcmRomBytes, pcmRomPart2),
      partialCount: partialCount,
      midiQueueSize: midiQueueSize,
      reportHandler: reportHandler,
      tvpJitterSeed: tvpJitterSeed,
      analogOutputMode: analogOutputMode,
      floatRenderer: floatRenderer,
      outputSampleRate: outputSampleRate,
      srcQuality: srcQuality,
    );
  }

  /// The underlying transliterated [Synth], for tracker extras that
  /// this wrapper does not re-export.
  Synth get synth {
    _checkUsable();
    return _synth;
  }

  /// Identified control ROM (version short name, description, size).
  RomInfo get controlRomInfo {
    _checkUsable();
    return _controlRomInfo;
  }

  /// Identified PCM ROM.
  RomInfo get pcmRomInfo {
    _checkUsable();
    return _pcmRomInfo;
  }

  /// The analog output mode the synth was opened with.
  AnalogOutputMode get analogOutputMode {
    _checkUsable();
    return _analogOutputMode;
  }

  /// Whether the float renderer was selected at open time.
  bool get floatRenderer {
    _checkUsable();
    return _floatRenderer;
  }

  /// The requested output sample rate (0 = synth native rate, no
  /// conversion), as passed at open time.
  double get outputSampleRate {
    _checkUsable();
    return _outputSampleRate;
  }

  /// The sample-rate conversion quality requested at open time.
  SamplerateConversionQuality get srcQuality {
    _checkUsable();
    return _srcQuality;
  }

  /// Synth analog stereo output sample rate (32000 for
  /// digital-only/coarse, 48000 for accurate, 96000 for
  /// oversampled). This is the rate the synth itself produces;
  /// when an output sample rate conversion is active, frames
  /// from [render] / [renderFloat] are at [actualOutputSampleRate]
  /// instead.
  int get nativeSampleRate {
    _checkUsable();
    return _synth.getStereoOutputSampleRate();
  }

  /// Sample rate of frames produced by [render] and [renderFloat]:
  /// the requested output rate when conversion is active,
  /// otherwise [nativeSampleRate].
  int get actualOutputSampleRate {
    _checkUsable();
    final converter = _converter;
    if (converter != null) {
      return converter.targetSampleRate.round();
    }
    return _synth.getStereoOutputSampleRate();
  }

  /// Global count of samples rendered since this session was opened
  /// (upstream `getInternalRenderedSampleCount`, Bit32u: the synth
  /// counter wraps at 2^32 frames).
  int get renderedSampleCount {
    _checkUsable();
    return _synth.getInternalRenderedSampleCount();
  }

  /// Messages dropped because the MIDI event queue was full.
  int get droppedMessageCount {
    _checkUsable();
    return _droppedMessageCount;
  }

  /// Queues one packed short message
  /// (`status | data1 << 8 | data2 << 16`).
  ///
  /// A full queue drops the message and increments
  /// [droppedMessageCount] instead of throwing.
  void sendShortMessage(int packed) {
    _checkUsable();
    if (!_synth.playMsg(packed & 0xFFFFFFFF)) {
      _droppedMessageCount++;
    }
  }

  /// Queues one short message from unpacked bytes.
  ///
  /// [data2] omitted (negative) sends a two-byte message by packing a
  /// 0 data2 byte, which upstream ignores for program-change and
  /// channel-pressure commands (matching the FFI session exactly).
  void sendShort(int status, int data1, [int data2 = -1]) {
    final packed =
        (status & 0xFF) |
        ((data1 & 0xFF) << 8) |
        (((data2 < 0 ? 0 : data2) & 0xFF) << 16);
    sendShortMessage(packed);
  }

  /// Queues one complete SysEx message (`F0` .. `F7`).
  ///
  /// A full queue drops the message and increments
  /// [droppedMessageCount] instead of throwing.
  void sendSysEx(Uint8List bytes) {
    _checkUsable();
    if (!_synth.playSysex(bytes)) {
      _droppedMessageCount++;
    }
  }

  /// Sends one complete SysEx message for immediate processing,
  /// bypassing the event queue (so it cannot be dropped).
  void sendSysExNow(Uint8List bytes) {
    _checkUsable();
    _synth.playSysexNow(bytes);
  }

  /// Renders [frames] interleaved stereo frames at
  /// [actualOutputSampleRate] into [out] (must hold at least
  /// `frames * 2` samples). With the defaults (no output sample
  /// rate requested) this is exactly [Synth.render] at
  /// [nativeSampleRate]; with conversion active the frames are
  /// resampled to the requested output rate.
  void render(Int16List out, int frames) {
    _checkUsable();
    if (frames < 0) {
      throw ArgumentError.value(frames, 'frames', 'must not be negative');
    }
    if (out.length < frames * 2) {
      throw ArgumentError.value(
        out.length,
        'out',
        'must hold at least frames*2 (${frames * 2}) samples',
      );
    }
    final converter = _converter;
    if (converter != null) {
      converter.getOutputSamplesInt(out, frames);
    } else {
      _synth.render(out, frames);
    }
  }

  /// Renders [frames] interleaved stereo float frames at
  /// [actualOutputSampleRate] into [out] (must hold at least
  /// `frames * 2` samples). Without conversion this delegates to
  /// [Synth.renderFloat]; with conversion active the float output
  /// is resampled to the requested output rate.
  void renderFloat(Float32List out, int frames) {
    _checkUsable();
    if (frames < 0) {
      throw ArgumentError.value(frames, 'frames', 'must not be negative');
    }
    if (out.length < frames * 2) {
      throw ArgumentError.value(
        out.length,
        'out',
        'must hold at least frames*2 (${frames * 2}) samples',
      );
    }
    final converter = _converter;
    if (converter != null) {
      converter.getOutputSamples(out, frames);
    } else {
      _synth.renderFloat(out, frames);
    }
  }

  /// Whether subsequent [render] calls may produce non-trivial output
  /// (pending MIDI events, active partials, or a reverb tail).
  bool get isActive {
    _checkUsable();
    return _synth.isActive();
  }

  /// Number of partials currently assigned to a part (0..partialCount).
  int get activePartialCount {
    _checkUsable();
    return partialStates.where((s) => s != PartialState.inactive).length;
  }

  /// Per-partial envelope states (length = partial count), upstream
  /// `Synth::getPartialStates` (Synth.cpp).
  List<PartialState> get partialStates {
    _checkUsable();
    return _synth.getPartialStates();
  }

  /// Output gain factor for all channels (upstream `setOutputGain`).
  set outputGain(double v) {
    _checkUsable();
    _synth.setOutputGain(v);
  }

  /// Enables or disables wet reverb output (upstream
  /// `setReverbEnabled`).
  set reverbEnabled(bool v) {
    _checkUsable();
    _synth.setReverbEnabled(v);
  }

  /// Sets the reverb wet output gain factor (upstream
  /// `setReverbOutputGain`).
  void setReverbOutputGain(double v) {
    _checkUsable();
    _synth.setReverbOutputGain(v);
  }

  bool get isDisposed => _disposed;

  void _checkUsable() {
    if (_disposed) throw StateError('Mt32Synth is disposed');
    if (!_synth.isOpen()) throw StateError('Mt32Synth is not open');
  }

  /// Closes the synth. Idempotent: a second call is a no-op.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _synth.close();
  }
}
