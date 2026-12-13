// MT-32 timbre audition: write one 246-byte timbre record into a
// part's TEMP timbre slot via DT1 SysEx, then play a short offline
// note sequence through that part so the timbre can be heard without
// disturbing patch memory or the session's patch setup.
//
// Address derivation (packages/mt32emu_dart):
// - TimbreTempMemoryRegion (src/memory_region.dart) starts at
//   memAddr(0x040000) with entry size TimbreParam.size (246) and
//   MemParams.timbreTempCount (8) entries.
// - memAddr/sysexMemAddr (src/structures.dart) convert between the
//   compact memory address and the 7-bit-padded SysEx address:
//   sysexMemAddr(memAddr(0x040000)) == 0x040000. This matches the
//   encoding already used by sci_mt32_sysex.dart, where
//   kSciMt32AddrTimbreBase (0x080000) equals the TimbresMemoryRegion
//   base memAddr(0x080000) re-expanded through sysexMemAddr.
// - A DT1 message built by SciMt32SysExMessage carries device byte
//   0x10, so Synth._writeSysex (src/synth.dart) takes the global path
//   (device < 0x10 is false) and _writeSysexGlobal/memAddr resolves
//   the padded address straight to the TimbreTemp region; no
//   channel-addressed remapping applies.
// - Entry i therefore lives at sysexMemAddr(memAddr(0x040000) + i*246)
//   in the padded SysEx address space (part 0 is simply 0x040000).
//
// No program change is sent before the notes: a program change makes
// the part reload its timbre from patch memory (PatchTemp refresh),
// which would clobber the temp-timbre write. The notes instead go to
// the part's FACTORY MIDI channel (CM-32L factory assignment: part i
// listens on channel i+2 in 1-based terms, i.e. 0-based channel
// part+1, so part 0 uses status 0x90|0x1 = 0x91).

import 'dart:typed_data';

import 'package:flutter_agigame/audio/midi/mt32_synth_session.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_patch.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_sysex.dart';
import 'package:mt32emu_dart/mt32emu_dart.dart' show TimbreParam, memAddr, sysexMemAddr;

/// Number of temp-timbre slots (parts 0..7 are polyphonic parts).
const int kSciMt32TempTimbreCount = 8;

/// Padded SysEx (DT1) address of temp timbre slot [part].
///
/// Derived as sysexMemAddr(memAddr(0x040000) + part * TimbreParam.size);
/// see the file header for the full derivation.
int sciMt32TempTimbreAddress(int part) {
  if (part < 0 || part >= kSciMt32TempTimbreCount) {
    throw ArgumentError.value(
      part,
      'part',
      'temp timbre part must be in 0..${kSciMt32TempTimbreCount - 1}',
    );
  }
  return sysexMemAddr(memAddr(0x040000) + part * TimbreParam.size);
}

/// A DT1 SysEx message writing [timbreRecord] (exactly 246 bytes)
/// into temp timbre slot [part] (default part 0).
///
/// Throws [ArgumentError] when the record is not 246 bytes or [part]
/// is outside 0..7.
Uint8List sciMt32TempTimbreSysEx(Uint8List timbreRecord, {int part = 0}) {
  if (timbreRecord.length != kSciMt32TimbreRecordSize) {
    throw ArgumentError.value(
      timbreRecord.length,
      'timbreRecord',
      'temp timbre write needs exactly $kSciMt32TimbreRecordSize bytes',
    );
  }
  return SciMt32SysExMessage(
    sciMt32TempTimbreAddress(part),
    timbreRecord,
  ).toBytes();
}

/// Renders an offline audition of [timbreRecord] on [session] and
/// returns the interleaved stereo Int16 samples at the session's
/// native rate.
///
/// The timbre is first written to part [part]'s temp slot with
/// [sciMt32TempTimbreSysEx] via sendSysExNow. Each note in [notes] is
/// then played on the part's factory channel (0x90|(part+1), note-off
/// 0x80|(part+1)) for 0.35 s, followed by a 0.05 s gap; the final
/// note gets a 0.9 s tail after its note-off. Rendering happens in
/// 1024-frame blocks. An all-notes-off (CC 123) is sent at the end.
/// No program change is sent (see the file header).
///
/// [session] stays caller-owned: it is never disposed here.
Int16List renderSciMt32TimbreAudition(
  Mt32SynthSession session,
  Uint8List timbreRecord, {
  int part = 0,
  List<int> notes = const [60, 64, 67, 72],
  int velocity = 100,
}) {
  final sysex = sciMt32TempTimbreSysEx(timbreRecord, part: part);
  final rate = session.nativeSampleRate;
  if (rate <= 0) {
    throw ArgumentError.value(rate, 'session.nativeSampleRate', 'must be > 0');
  }
  final channel = (part + 1) & 0x0F;
  final noteOnStatus = 0x90 | channel;
  final noteOffStatus = 0x80 | channel;
  final vel = velocity.clamp(1, 127);

  session.sendSysExNow(sysex);

  final onFrames = (0.35 * rate).round();
  final gapFrames = (0.05 * rate).round();
  final tailFrames = (0.9 * rate).round();
  var totalFrames = 0;
  for (var i = 0; i < notes.length; i++) {
    totalFrames += onFrames + (i == notes.length - 1 ? tailFrames : gapFrames);
  }
  // Empty note list: no schedule, no frames (sysex + CC123 only).
  final out = Int16List(totalFrames * 2);
  final block = Int16List(1024 * 2);
  var framePos = 0;

  void renderFrames(int frames) {
    var remaining = frames;
    while (remaining > 0) {
      final chunk = remaining > 1024 ? 1024 : remaining;
      session.renderInt16(block, chunk);
      out.setRange(framePos * 2, framePos * 2 + chunk * 2, block);
      framePos += chunk;
      remaining -= chunk;
    }
  }

  for (var i = 0; i < notes.length; i++) {
    final note = notes[i].clamp(0, 127);
    session.sendShortMessage(noteOnStatus, note, vel);
    renderFrames(onFrames);
    session.sendShortMessage(noteOffStatus, note, 0);
    renderFrames(i == notes.length - 1 ? tailFrames : gapFrames);
  }
  session.sendShortMessage(0xB0 | channel, 123, 0);
  return out;
}
