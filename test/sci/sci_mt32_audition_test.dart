// MT-32 timbre audition: temp-timbre DT1 write shape, factory-channel
// note schedule, offline frame math (fake session), plus a ROM-gated
// real-synth test proving the temp write reaches part 0 (muting all
// partials via partialMute == 0 silences the audition).

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/audio/midi/dart_mt32_session.dart';
import 'package:flutter_agigame/audio/midi/mt32_roms.dart';
import 'package:flutter_agigame/audio/midi/mt32_synth_session.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_audition.dart';
import 'package:flutter_agigame/audio/midi/sci_mt32_patch.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:mt32emu_dart/mt32emu_dart.dart' show TimbreParam;

class _FakeSynth implements Mt32SynthSession {
  final List<Uint8List> sysExMessages = [];
  final List<(int, int, int)> shortMessages = [];
  final List<(String, int, int, int)> events = [];
  bool disposed = false;
  int renderCalls = 0;

  @override
  int get nativeSampleRate => 44100;

  @override
  int get droppedMessageCount => 0;

  @override
  void sendShortMessage(int status, int data1, int data2) {
    shortMessages.add((status, data1, data2));
    events.add(('short', status, data1, data2));
  }

  @override
  void sendSysEx(Uint8List bytes) => sendSysExNow(bytes);

  @override
  void sendSysExNow(Uint8List bytes) {
    sysExMessages.add(Uint8List.fromList(bytes));
    events.add(('sysex', bytes.length, 0, 0));
  }

  @override
  void renderInt16(Int16List out, int frames) {
    renderCalls++;
    for (var i = 0; i < frames * 2; i++) {
      out[i] = 1234;
    }
  }

  @override
  void dispose() {
    disposed = true;
  }
}

Uint8List _record(int seed) {
  final record = Uint8List(kSciMt32TimbreRecordSize);
  for (var i = 0; i < record.length; i++) {
    record[i] = (seed + i * 3) & 0x7F;
  }
  return record;
}

int _peak(Int16List samples) {
  var peak = 0;
  for (final s in samples) {
    final a = s < 0 ? -s : s;
    if (a > peak) peak = a;
  }
  return peak;
}

Mt32RomSet? _locateRoms() {
  for (final dir in <String>[
    if ((Platform.environment['MT32EMU_ROM_DIR'] ?? '').isNotEmpty)
      Platform.environment['MT32EMU_ROM_DIR']!,
    '/Users/rtodd/gog/extras',
  ]) {
    final roms = findMt32Roms(configuredDir: dir);
    if (roms != null) return roms;
  }
  return null;
}

void main() {
  test('temp timbre sysex: DT1 shape, derived address, checksum', () {
    final record = _record(5);
    final bytes = sciMt32TempTimbreSysEx(record);

    // Header F0 41 10 16 12, address bytes for 0x040000, payload, F7.
    expect(bytes[0], 0xF0);
    expect(bytes[1], 0x41);
    expect(bytes[2], 0x10);
    expect(bytes[3], 0x16);
    expect(bytes[4], 0x12);
    expect(bytes.sublist(5, 8), [0x04, 0x00, 0x00]);
    expect(bytes.length, 5 + 3 + 246 + 1 + 1);
    expect(bytes.sublist(8, 8 + 246), record);
    expect(bytes.last, 0xF7);
    // Checksum: (-(addr bytes + data bytes)) & 0x7F.
    var sum = 0x04;
    for (final b in record) {
      sum += b;
    }
    expect(bytes[bytes.length - 2], (-sum) & 0x7F);

    expect(sciMt32TempTimbreAddress(0), 0x040000);
    // Part 1: sysexMemAddr(memAddr(0x040000) + 246) == 0x040176.
    expect(sciMt32TempTimbreAddress(1), 0x040176);

    expect(
      () => sciMt32TempTimbreSysEx(Uint8List(245)),
      throwsArgumentError,
    );
    expect(
      () => sciMt32TempTimbreSysEx(record, part: 8),
      throwsArgumentError,
    );
  });

  test('audition schedule: sysex first, 0x91/0x81 notes, CC123, frames', () {
    final session = _FakeSynth();
    final record = _record(9);
    final out = renderSciMt32TimbreAudition(session, record);

    expect(session.disposed, isFalse);
    expect(session.sysExMessages.length, 1);
    expect(session.sysExMessages.single, sciMt32TempTimbreSysEx(record));

    // First event is the sysex write.
    expect(session.events.first.$1, 'sysex');

    const on = 0x91, off = 0x81;
    expect(session.shortMessages, [
      (on, 60, 100), (off, 60, 0),
      (on, 64, 100), (off, 64, 0),
      (on, 67, 100), (off, 67, 0),
      (on, 72, 100), (off, 72, 0),
      (0xB1, 123, 0),
    ]);

    // Schedule at 44100: 4*0.35 + 3*0.05 + 0.9 = 2.45 s of frames.
    final expectedFrames =
        4 * (0.35 * 44100).round() +
        3 * (0.05 * 44100).round() +
        (0.9 * 44100).round();
    expect(out.length, expectedFrames * 2);
    expect(_peak(out), 1234);
    expect(session.renderCalls, greaterThan(0));
  });

  test('ROM-gated: PQ2 timbre 0 audition peaks; muted timbre is silent',
      () {
    final roms = _locateRoms();
    final pq2 = Directory('reference_games/police-quest-2');
    if (roms == null || !pq2.existsSync()) {
      markTestSkipped('MT-32 ROMs or PQ2 reference game not found');
      return;
    }
    // Load PQ2's patch through the volume loader (patch.001 resource).
    final volumes = SciVolumeManager.fromDirectory(pq2.path);
    final loaded = sciLoadMt32Patch(volumes);
    final patch = loaded.patch;
    if (patch == null) {
      markTestSkipped('PQ2 MT-32 patch unavailable: ${loaded.reason}');
      return;
    }
    expect(patch.timbres, isNotEmpty);
    final record = patch.timbres[0];

    final session = DartMt32Session.open(
      controlRomPath: roms.controlPath,
      pcmRomPath: roms.pcmPath,
    );
    try {
      final unmuted = renderSciMt32TimbreAudition(session, record);
      final unmutedPeak = _peak(unmuted);
      expect(unmutedPeak, greaterThan(500),
          reason: 'temp timbre write must reach part 0 and sound');

      // Flush 2 s of silence so the reverb tail / ringing partials of
      // the unmuted audition cannot leak into the muted measurement.
      session.renderInt16(
        Int16List(session.nativeSampleRate * 2 * 2),
        session.nativeSampleRate * 2,
      );

      // partialMute semantics (structures.dart/part.dart): bit t == 1
      // means partial t PLAYS (playPartial = true); 0 mutes all four.
      final muted = Uint8List.fromList(record);
      TimbreParam(muted, 0).common.partialMute = 0;
      final mutedOut = renderSciMt32TimbreAudition(session, muted);
      final mutedPeak = _peak(mutedOut);
      expect(mutedPeak, lessThan(unmutedPeak * 0.05),
          reason: 'muted peak $mutedPeak vs unmuted $unmutedPeak');
    } finally {
      session.dispose();
    }
  });
}
