// MT-32 streaming PCM source (Stage M3): SCI track -> Sierra MT-32
// driver -> shared Munt session -> resampler -> pull-based PCM.
//
// Mirrors [SciAdLibPcmSource]'s proven structure: events are filtered
// by the MT-32 channel mask, skipped on channel 15 (cues are
// kernel-side), and dispatched at the native frame
// round(tick * nativeRate / 60) from the ABSOLUTE tick so rendering
// is independent of [renderInto] block splits. At the end frame the
// driver sends all-notes-off once, then tailTicks of tail.
//
// Ownership: this source does NOT own or dispose the shared
// [Mt32SynthSession] (the kernel owns that session); [dispose] only
// sends all-notes-off via the driver when the source was ever
// opened, never freeing the synth.
//
// Determinism note: rendering is split-independent per-source
// within one run (same absolute-tick dispatch + block-history
// discipline as [SciAdLibPcmSource]). Two caveats, both measured:
// (1) the synth itself is stateful and shared between sources, and
// a re-[reset] re-render carries the previous render's decaying
// tail (voice bleed on the order of 200 LSB, decaying); the
// guarantee therefore assumes no other source renders into the
// same synth concurrently, which the kernel upholds by only ever
// having one active MT-32 source. (2) Raw Munt output differs
// slightly between fresh context instances (~2% of samples off by
// up to 16 LSB on the synthetic fixtures) even for identical
// message streams, so cross-instance comparisons are only exact
// up to that bound. [reset] no longer re-dumps the patch: the
// patch dump ([SciMt32Driver.open]) happens EXACTLY ONCE per
// kernel MT-32 session (see SciKernel._ensureMt32Session), owned
// by the kernel-owned driver this source is handed. Synth timbre
// state persists across seeks/resets within a session, matching
// hardware; part assignment + reverb are re-sent per [reset] via
// [SciMt32Driver.initTrack], which restores stream-ordered state
// without touching timbres. [seekToFrame] discard-renders from the
// current position for forward seeks and resets only for backward
// seeks.
//
// Native rate comes from [Mt32EmuSynth.nativeSampleRate] (32000 with
// the M2 session pins: DIGITAL_ONLY, native render). The rate is
// NOT hardcoded here; output uses [PcmResampler] with an identity
// bypass when the rates are equal, exactly like the other SCI
// sources.

import 'dart:typed_data';

import 'package:flutter_agigame/audio/midi/mt32_synth_session.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_driver.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_patch.dart';
import 'package:flutter_agigame/audio/pcm_resampler.dart';
import 'package:flutter_agigame/audio/pcm_source.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';

int _frameForTick(int tick, int rate) => (tick * rate / 60).round();

const int _kNativeBlockFrames = 1024;

/// Buffered filtered event with precomputed native dispatch frame.
final class _FilteredEvent {
  final SciMidiEvent event;
  final int frame;
  const _FilteredEvent(this.event, this.frame);
}

class SciMt32PcmSource extends PcmSource {
  final SciMidiTrack track;

  /// Kernel-owned driver (shared across sources in one session).
  /// The patch dump ([SciMt32Driver.open]) is owned by the kernel
  /// session creation, NOT by this source; [reset] never re-dumps.
  final SciMt32Driver driver;

  final Mt32SynthSession synth;
  final int outputSampleRate;
  final int tailTicks;
  int _masterVolume;

  /// The MT-32 patch, delegated to the session [driver]'s patch.
  SciMt32Patch get patch => driver.patch;

  /// The driver, for debug/testing (mirrors the AdLib source's
  /// debugDriver).
  SciMt32Driver get debugDriver => driver;
  late final Set<int> _mask;
  late final List<_FilteredEvent> _filtered;
  late final int _endTick;
  late final int _endFrameNative;
  late final int _totalNativeFrames;
  late final int _totalFrames;
  late final int _nativeRate;

  int _position = 0;
  int _eventIdx = 0;
  bool _didAllNotesOff = false;
  bool _everOpened = false;
  int _generated = 0;
  int _bufStart = 0;
  int _bufLen = 0;
  int _prevLastLeft = 0;
  int _prevLastRight = 0;
  bool _prevValid = false;

  /// Interleaved stereo native block (left at even, right at odd
  /// samples). Preallocated: 1024 frames * 2.
  final Int16List _nativeBuf = Int16List(_kNativeBlockFrames * 2);
  Int16List _discard = Int16List(0);

  /// Measured sinc resampler; null (identity bypass) iff
  /// outputSampleRate == native rate.
  late final PcmResampler? _resampler;

  /// Kernel half-width W in native samples; 0 when identity.
  late final int _halfWidth;

  /// Last [_halfWidth] interleaved native samples before [_bufStart],
  /// per channel (same proof as the AdLib source: one previous-block
  /// tail suffices because [_halfWidth] <= [_kNativeBlockFrames]).
  late final Int16List _histLeft;
  late final Int16List _histRight;

  double get _step => _nativeRate / outputSampleRate.toDouble();

  SciMt32PcmSource(
    this.track, {
    required this.driver,
    required this.synth,
    this.outputSampleRate = 44100,
    int masterVolume = 15,
    this.tailTicks = 30,
  }) : _masterVolume = masterVolume.clamp(0, 15) {
    if (tailTicks < 0) {
      throw ArgumentError('tailTicks must be >= 0: $tailTicks');
    }
    if (outputSampleRate <= 0) {
      throw ArgumentError('outputSampleRate must be > 0: $outputSampleRate');
    }
    _nativeRate = synth.nativeSampleRate;
    if (_nativeRate <= 0) {
      throw ArgumentError('synth nativeSampleRate must be > 0: $_nativeRate');
    }
    // MT-32 owns the rhythm part: channel 9 must be selected even
    // though its play-mask byte is typically 0 (the rhythm enable
    // lives in the voices byte — PQ2 sound 1 ch9 raw [128, 0] with
    // 1533 percussion notes). Without wantsRhythm the whole
    // percussion track is silently filtered out.
    _mask = track.channelMaskFor(SciMidiDevice.mt32, wantsRhythm: true);
    _endTick = track.totalTicks;
    _filtered = <_FilteredEvent>[];
    for (final e in track.events) {
      if (e.tick > _endTick) continue;
      // Channel 15 carries cues/signals (kernel-side), never notes —
      // except SetReverb (CC 0x50), the SCI1 per-sound reverb select,
      // which must reach the driver (34 of QFG2's MT-32 renditions
      // carry one at tick 0).
      if (e.channel == 15 &&
          !(e.kind == SciMidiEventKind.controlChange &&
              e.data1 == kSciMt32CcSetReverb)) {
        continue;
      }
      if (e.channel >= 0 && e.channel != 15 && !_mask.contains(e.channel)) {
        continue;
      }
      _filtered.add(_FilteredEvent(e, _frameForTick(e.tick, _nativeRate)));
    }
    _endFrameNative = _frameForTick(_endTick, _nativeRate);
    _totalNativeFrames = _frameForTick(_endTick + tailTicks, _nativeRate);
    _totalFrames = _frameForTick(_endTick + tailTicks, outputSampleRate);
    if (outputSampleRate == _nativeRate) {
      _resampler = null;
      _halfWidth = 0;
      _histLeft = Int16List(0);
      _histRight = Int16List(0);
    } else {
      final r = PcmResampler(_nativeRate, outputSampleRate);
      _resampler = r;
      _halfWidth = r.halfWidth;
      _histLeft = Int16List(_halfWidth);
      _histRight = Int16List(_halfWidth);
    }
    reset();
  }

  @override
  int get sampleRate => outputSampleRate;

  @override
  int get channels => 2;

  @override
  int? get totalFrames => _totalFrames;

  @override
  int get positionFrames => _position;

  @override
  bool get isFinished => _position >= _totalFrames;

  @override
  void reset() {
    _position = 0;
    _eventIdx = 0;
    _didAllNotesOff = false;
    _generated = 0;
    _bufStart = 0;
    _bufLen = 0;
    _prevValid = false;
    _prevLastLeft = 0;
    _prevLastRight = 0;
    for (var i = 0; i < _histLeft.length; i++) {
      _histLeft[i] = 0;
      _histRight[i] = 0;
    }
    // No patch dump here: [driver] is the kernel session driver,
    // whose open() ran exactly once at session creation. A reset
    // (every StreamingPcmPlayer.stop -> source.reset()) only needs
    // stream-ordered state: all-notes-off, master volume, then
    // part assignment + reverb via initTrack. Timbre state persists
    // in the synth across resets within a session (hardware-like).
    driver.allNotesOff();
    driver.setMasterVolume(_masterVolume);
    driver.initTrack(track);
    _everOpened = true;
  }

  /// Forward seeks discard-render only from the current position (no
  /// reset), preserving exact continuous output; backward seeks reset
  /// and render-and-discard from frame 0.
  @override
  void seekToFrame(int frame) {
    final target = frame.clamp(0, _totalFrames);
    if (target < _position) reset();
    while (_position < target) {
      var chunk = target - _position;
      if (chunk > 4096) chunk = 4096;
      if (_discard.length < chunk * 2) {
        _discard = Int16List(chunk * 2);
      }
      renderInto(_discard, chunk);
    }
  }

  @override
  int renderInto(Int16List interleaved, int frameCount) {
    if (interleaved.length < frameCount * 2) {
      throw ArgumentError(
        'interleaved length ${interleaved.length} is less than '
        'frameCount * channels (${frameCount * 2})',
      );
    }
    if (frameCount <= 0) return 0;
    var n = frameCount;
    final remaining = _totalFrames - _position;
    if (n > remaining) n = remaining;
    if (n <= 0) return 0;
    final step = _step;
    final identity = step == 1.0;
    // Hoisted out of the per-frame loop (bound once per render block).
    int readLeft(int idx) => _readResampled(idx);
    int readRight(int idx) => _readResampled(idx, right: true);
    for (var i = 0; i < n; i++) {
      final pos = (_position + i) * step;
      final int sampleLeft;
      final int sampleRight;
      if (identity) {
        final idx = _position + i;
        _ensureAvail(idx);
        sampleLeft = _totalNativeFrames == 0 ? 0 : _readNative(idx);
        sampleRight = _totalNativeFrames == 0 ? 0 : _readNative(idx, right: true);
      } else {
        final double p = pos;
        final int i0 = p.floor();
        final r = _resampler!;
        if (_totalNativeFrames == 0) {
          sampleLeft = 0;
          sampleRight = 0;
        } else {
          _ensureAvail(
              i0 + _halfWidth < _totalNativeFrames
                  ? i0 + _halfWidth
                  : _totalNativeFrames - 1);
          sampleLeft = r.evaluateInt16(readLeft, p);
          sampleRight = r.evaluateInt16(readRight, p);
        }
      }
      interleaved[i * 2] = sampleLeft;
      interleaved[i * 2 + 1] = sampleRight;
    }
    _position += n;
    return n;
  }

  // --- native generation ---

  int _readNative(int idx, {bool right = false}) {
    if (idx < _bufStart) {
      // Previous block's last sample (or 0 for first block edge).
      if (!_prevValid) return 0;
      return right ? _prevLastRight : _prevLastLeft;
    }
    final base = (idx - _bufStart) * 2;
    return _nativeBuf[right ? base + 1 : base];
  }

  /// Random-access native read for the sinc evaluator: 0 outside
  /// [0, _totalNativeFrames). In-range reads hit the current block or
  /// [_bufStart-_halfWidth, _bufStart) history; callers must
  /// [_ensureAvail] to i0+halfWidth first (see [_halfWidth] proof).
  /// Reads at/after _generated (past-end lookahead) are 0.
  int _readResampled(int idx, {bool right = false}) {
    if (idx < 0 || idx >= _totalNativeFrames) return 0;
    if (idx >= _generated) return 0;
    if (idx >= _bufStart) {
      final base = (idx - _bufStart) * 2;
      return _nativeBuf[right ? base + 1 : base];
    }
    final h = right ? _histRight : _histLeft;
    if (h.isEmpty) return 0;
    final hi = idx - (_bufStart - _halfWidth);
    if (hi < 0 || hi >= _halfWidth) return 0;
    return h[hi];
  }

  void _ensureAvail(int idx) {
    if (_totalNativeFrames == 0) return;
    if (idx >= _generated) {
      while (_generated <= idx && _generated < _totalNativeFrames) {
        _generateNextBlock();
        if (_bufLen == 0) break;
      }
    }
  }

  void _generateNextBlock() {
    if (_generated >= _totalNativeFrames) return;
    if (_bufLen > 0) {
      _prevLastLeft = _nativeBuf[(_bufLen - 1) * 2];
      _prevLastRight = _nativeBuf[(_bufLen - 1) * 2 + 1];
      _prevValid = true;
      // Retain last [_halfWidth] samples of the outgoing block as
      // history (see [_halfWidth] proof).
      if (_halfWidth > 0) {
        if (_bufLen >= _halfWidth) {
          for (var i = 0; i < _halfWidth; i++) {
            final src = _bufLen - _halfWidth + i;
            _histLeft[i] = _nativeBuf[src * 2];
            _histRight[i] = _nativeBuf[src * 2 + 1];
          }
        } else {
          final keep = _halfWidth - _bufLen;
          for (var i = 0; i < keep; i++) {
            _histLeft[i] = _histLeft[_bufLen + i];
            _histRight[i] = _histRight[_bufLen + i];
          }
          for (var i = 0; i < _bufLen; i++) {
            _histLeft[keep + i] = _nativeBuf[i * 2];
            _histRight[keep + i] = _nativeBuf[i * 2 + 1];
          }
        }
      }
    }
    _bufStart = _generated;
    _bufLen = 0;
    final blockTarget =
        (_generated + _kNativeBlockFrames).clamp(0, _totalNativeFrames);
    while (_generated < blockTarget) {
      final int nextDispatch;
      if (_eventIdx < _filtered.length) {
        nextDispatch = _filtered[_eventIdx].frame;
      } else if (!_didAllNotesOff) {
        nextDispatch = _endFrameNative;
      } else {
        nextDispatch = _totalNativeFrames;
      }
      if (nextDispatch <= _generated) {
        if (_eventIdx < _filtered.length) {
          driver.handleEvent(_filtered[_eventIdx].event);
          _eventIdx++;
        } else {
          driver.allNotesOff();
          _didAllNotesOff = true;
        }
        continue;
      }
      final upto =
          nextDispatch < blockTarget ? nextDispatch : blockTarget;
      final n = upto - _generated;
      // n > 0 because nextDispatch > _generated and upto > _generated.
      final offset = _generated - _bufStart;
      synth.renderInt16(
        Int16List.sublistView(
            _nativeBuf, offset * 2, offset * 2 + n * 2),
        n,
      );
      _generated += n;
      _bufLen = _generated - _bufStart;
    }
  }

  void setMasterVolume(int volume) {
    _masterVolume = volume.clamp(0, 15);
    driver.setMasterVolume(_masterVolume);
  }

  /// The shared synth (owned by the kernel; this source never
  /// disposes it).
  Mt32SynthSession get debugSynth => synth;

  /// Sends all-notes-off when the source was ever opened. Does NOT
  /// dispose the shared synth. Idempotent: the kernel clears its
  /// ref on a backend switch and the player disposes again at
  /// teardown, by which time the session may already be gone.
  @override
  void dispose() {
    if (_everOpened) {
      _everOpened = false;
      driver.allNotesOff();
    }
  }
}
