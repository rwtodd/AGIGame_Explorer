// Offline SCI MT-32 audition renderer.
//
// Renders a lossless [SciMidiTrack] through the Sierra MT-32 driver
// and a caller-supplied [Mt32SynthSession] into interleaved stereo
// PCM at a caller-chosen output rate. Mirrors the API shape of
// `sci_adlib_renderer.dart`; used by the sound browser for
// deterministic offline audition/export.
//
// Ownership: the caller passes a synth session dedicated to
// rendering and retains ownership of it. Each render creates a
// fresh [SciMt32Driver] over that session and calls
// [SciMt32Driver.open], so the patch dump (SysEx) is sent once per
// render. This renderer never disposes the synth; only the
// [SciMt32PcmSource] it creates is disposed.

import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_agigame/audio/midi/mt32_synth_session.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_driver.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_patch.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_pcm_source.dart';
import 'package:flutter_agigame/audio/wav_encoder.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';

/// Result of one offline MT-32 render: stereo PCM plus render facts.
final class SciMt32RenderResult {
  /// Interleaved stereo PCM samples at [sampleRate] Hz.
  final Int16List pcm;

  /// Output sample rate the PCM was rendered at.
  final int sampleRate;

  /// Total rendered frames: `pcm.length / 2`.
  final int totalFrames;

  const SciMt32RenderResult({
    required this.pcm,
    required this.sampleRate,
    required this.totalFrames,
  });

  /// Peak absolute sample value (0 for silence).
  int get peakAbs {
    var peak = 0;
    for (final s in pcm) {
      final a = s.abs();
      if (a > peak) peak = a;
    }
    return peak;
  }
}

/// Offline-renders [track] with [patch] through [synth] into
/// interleaved stereo PCM at [outputSampleRate] Hz.
///
/// A fresh [SciMt32Driver] is opened over [synth] per call, so the
/// patch dump runs once per render. [synth] is borrowed, never
/// disposed: the caller passes a session dedicated to rendering
/// and retains ownership of it.
///
/// Parameters: [maxSeconds] (nullable) caps the rendered span in
/// whole seconds, [masterVolume] (default 15) is the SCI master
/// volume 0..15, and [tailTicks] (default 30 = 0.5 s) is the
/// release tail after the track ends.
SciMt32RenderResult sciMt32RenderTrack(
  SciMidiTrack track,
  SciMt32Patch patch,
  Mt32SynthSession synth, {
  int outputSampleRate = 44100,
  int? maxSeconds,
  int masterVolume = 15,
  int tailTicks = 30,
}) {
  final driver = SciMt32Driver(patch: patch, sink: synth)..open();
  final source = SciMt32PcmSource(
    track,
    driver: driver,
    synth: synth,
    outputSampleRate: outputSampleRate,
    masterVolume: masterVolume,
    tailTicks: tailTicks,
  );
  try {
    final total = source.totalFrames!;
    final frames = min(
      total,
      maxSeconds == null ? total : maxSeconds * outputSampleRate,
    );
    final out = Int16List(frames * 2);
    var done = 0;
    while (done < frames) {
      final view = Int16List.sublistView(out, done * 2);
      final rendered = source.renderInto(view, frames - done);
      if (rendered <= 0) break;
      done += rendered;
    }
    return SciMt32RenderResult(
      pcm: out,
      sampleRate: outputSampleRate,
      totalFrames: frames,
    );
  } finally {
    source.dispose();
  }
}

/// Encodes a render result as a WAV file (stereo).
Uint8List sciMt32RenderToWav(SciMt32RenderResult result) => WavEncoder.encode(
  samples: result.pcm,
  sampleRate: result.sampleRate,
  numChannels: 2,
);
