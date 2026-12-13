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
// Pure-Dart port of munt libmt32emu 2.8.4 (Synth tests).
//
// ROM-gated tests skip (never fail) when MT32EMU_ROM_DIR is unset or
// the ROM files are absent, mirroring the oracle harness tests.

import 'dart:io';
import 'dart:typed_data';

import 'package:mt32emu_dart/src/enumerations.dart';
import 'package:mt32emu_dart/src/rom_info.dart';
import 'package:mt32emu_dart/src/synth.dart';
import 'package:test/test.dart';

RomInfo _fakeInfo(RomType type, String shortName) {
  return RomInfo(
    fileSize: 0,
    sha1Digest: '',
    type: type,
    shortName: shortName,
    description: 'synthetic test ROM',
    pairType: RomPairType.full,
  );
}

({String controlRom, String pcmRom})? _findRoms() {
  final romDir = Platform.environment['MT32EMU_ROM_DIR'];
  if (romDir == null) return null;
  final dir = Directory(romDir);
  if (!dir.existsSync()) return null;
  String? find(String wanted) {
    for (final f in dir.listSync().whereType<File>()) {
      if (f.uri.pathSegments.last.toUpperCase() == wanted) return f.path;
    }
    return null;
  }

  for (final prefix in ['CM32L', 'MT32']) {
    final control = find('${prefix}_CONTROL.ROM');
    final pcm = find('${prefix}_PCM.ROM');
    if (control != null && pcm != null) {
      return (controlRom: control, pcmRom: pcm);
    }
  }
  return null;
}

Synth _openedSynth(
  ({String controlRom, String pcmRom}) roms, {
  AnalogOutputMode analogOutputMode = AnalogOutputMode.digitalOnly,
  RendererType? rendererType,
}) {
  final synth = Synth();
  if (rendererType != null) synth.selectRendererType(rendererType);
  final control = RomImage.fromBytes(
    Uint8List.fromList(File(roms.controlRom).readAsBytesSync()),
  );
  final pcm = RomImage.fromBytes(
    Uint8List.fromList(File(roms.pcmRom).readAsBytesSync()),
  );
  expect(synth.open(control, pcm, analogOutputMode: analogOutputMode), isTrue);
  return synth;
}

int _peak(Int16List samples) {
  var peak = 0;
  for (final s in samples) {
    final a = s.abs();
    if (a > peak) peak = a;
  }
  return peak;
}

double _peakFloat(Float32List samples) {
  var peak = 0.0;
  for (final s in samples) {
    final a = s.abs();
    if (a > peak) peak = a;
  }
  return peak;
}

void main() {
  final roms = _findRoms();
  final skipReason = roms != null
      ? false
      : 'ROMs unavailable (set MT32EMU_ROM_DIR to user-supplied ROMs)';

  group('closed synth', () {
    test('renders silence and getters are safe', () {
      final synth = Synth();
      expect(synth.isOpen(), isFalse);
      final stream = Int16List(200)..fillRange(0, 200, 12345);
      synth.render(stream, 100);
      expect(stream.every((s) => s == 0), isTrue);
      final floatStream = Float32List(200)..fillRange(0, 200, 0.5);
      synth.renderFloat(floatStream, 100);
      expect(floatStream.every((s) => s == 0.0), isTrue);
      // Unopened render does not advance the sample counter (upstream).
      expect(synth.getRenderedSampleCount(), 0);
      expect(synth.getStereoOutputSampleRate(), 32000);
      expect(synth.getActualStereoOutputSamplerate(), 32000);
      expect(synth.hasActivePartials(), isFalse);
      expect(synth.isActive(), isFalse);
      expect(synth.getPartStates(), 0);
      expect(synth.getPlayingNotes(0), isEmpty);
      expect(synth.getPatchName(0), isNull);
      final display = synth.getDisplayState();
      expect(display.ledOn, isFalse);
      expect(display.text.length, 20);
      synth.close(); // Idempotent when never opened.
      synth.close();
    });

    test('open() with synthetic unidentified ROM bytes returns false', () {
      final synth = Synth();
      final control = RomImage(
        data: Uint8List(64 * 1024),
        info: _fakeInfo(RomType.control, 'ctrl_unknown_xyz'),
      );
      final pcm = RomImage(
        data: Uint8List(512 * 1024),
        info: _fakeInfo(RomType.pcm, 'pcm_unknown_xyz'),
      );
      expect(synth.open(control, pcm), isFalse);
      expect(synth.isOpen(), isFalse);
    });

    test('setMIDIEventQueueSize returns effective (power-of-two) size', () {
      final synth = Synth();
      expect(synth.setMIDIEventQueueSize(1000), 1024);
      expect(synth.setMIDIEventQueueSize(1024), 1024);
      expect(synth.setMIDIEventQueueSize(37), 64);
      expect(synth.setMIDIEventQueueSize(1), 1);
    });

    test('renderer selection and sample-rate helpers', () {
      final synth = Synth();
      // Selecting the float renderer pre-open no longer throws; it
      // takes effect at open (upstream selectRendererType).
      synth.selectRendererType(RendererType.float);
      expect(synth.getSelectedRendererType(), RendererType.float);
      synth.selectRendererType(RendererType.bit16s);
      expect(synth.getSelectedRendererType(), RendererType.bit16s);
      // SAMPLE_RATES table: {32000, 32000, 48000, 96000}.
      expect(
        Synth.stereoOutputSampleRateForMode(AnalogOutputMode.digitalOnly),
        32000,
      );
      expect(
        Synth.stereoOutputSampleRateForMode(AnalogOutputMode.coarse),
        32000,
      );
      expect(
        Synth.stereoOutputSampleRateForMode(AnalogOutputMode.accurate),
        48000,
      );
      expect(
        Synth.stereoOutputSampleRateForMode(AnalogOutputMode.oversampled),
        96000,
      );
      expect(
        Synth.getStereoOutputSampleRateForMode(AnalogOutputMode.accurate),
        48000,
      );
      // Synth.convertSample (Synth.h), both directions.
      expect(Synth.convertSampleToFloat(16384), 0.5);
      expect(Synth.convertSampleToFloat(-32768), -1.0);
      expect(Synth.convertSampleToInt(0.5), 16384);
      expect(Synth.convertSampleToInt(-1.0), -32768);
      expect(Synth.convertSampleToInt(2.0), 32767);
    });

    test('clipSampleEx and checksum helpers', () {
      expect(clipSampleEx(40000), 32767);
      expect(clipSampleEx(-40000), -32768);
      expect(clipSampleEx(123), 123);
      final data = Uint8List.fromList([0x10, 0x11, 0x12]);
      // (-(0x10+0x11+0x12)) & 0x7F == 127 - 0x32 == 0x4D.
      expect(Synth.calcSysexChecksum(data, 3), 0x4D);
    });
  });

  group('with real ROMs', () {
    test('open succeeds, native rate, deterministic render, close', () {
      final synth = _openedSynth(roms!);
      expect(synth.isOpen(), isTrue);
      expect(synth.getStereoOutputSampleRate(), 32000);
      // Second open while open fails upstream.
      final control = RomImage.fromBytes(
        Uint8List.fromList(File(roms.controlRom).readAsBytesSync()),
      );
      final pcm = RomImage.fromBytes(
        Uint8List.fromList(File(roms.pcmRom).readAsBytesSync()),
      );
      expect(synth.open(control, pcm), isFalse);

      synth.setMIDIDelayMode(MidiDelayMode.immediate);
      final frames = 16000;
      Int16List renderOnce() {
        final s = Synth();
        expect(s.open(control, pcm), isTrue);
        s.setMIDIDelayMode(MidiDelayMode.immediate);
        // NoteOn MIDI channel 2, key 60, velocity 100. Factory MT-32/
        // CM-32L assigns parts to channels 2..9, so channel 1 is silent.
        expect(s.playMsg(0x91 | (60 << 8) | (100 << 16)), isTrue);
        final out = Int16List(frames * 2);
        s.render(out, frames);
        s.close();
        return out;
      }

      final a = renderOnce();
      final b = renderOnce();
      expect(_peak(a), greaterThan(500));
      // Two fresh Dart synths with the default TVP jitter seed are
      // byte-identical (documented deviation from libc rand()).
      expect(a, b);
      expect(synth.getRenderedSampleCount(), greaterThanOrEqualTo(0));
      synth.close();
      synth.close();
      expect(synth.isOpen(), isFalse);
    }, skip: skipReason);

    test('sysex master volume affects peak', () {
      int peakFor(int vol) {
        final s = _openedSynth(roms!);
        s.setMIDIDelayMode(MidiDelayMode.immediate);
        final body = <int>[0xF0, 0x41, 0x10, 0x16, 0x12, 0x10, 0x00, 0x16, vol];
        var sum = 0;
        for (final byte in body.sublist(5)) {
          sum += byte;
        }
        body.add((-sum) & 0x7F);
        body.add(0xF7);
        s.playMsg(0x91 | (60 << 8) | (100 << 16));
        s.playSysexNow(Uint8List.fromList(body));
        final out = Int16List(16000 * 2);
        s.render(out, 16000);
        final peak = _peak(out);
        s.close();
        return peak;
      }

      final loud = peakFor(100);
      final quiet = peakFor(5);
      expect(loud, greaterThan(500));
      expect(quiet, lessThan(loud));
    }, skip: skipReason);

    test('analog output modes open at their output rates', () {
      const expected = {
        AnalogOutputMode.digitalOnly: 32000,
        AnalogOutputMode.coarse: 32000,
        AnalogOutputMode.accurate: 48000,
        AnalogOutputMode.oversampled: 96000,
      };
      expected.forEach((mode, rate) {
        final s = _openedSynth(roms!, analogOutputMode: mode);
        expect(s.getStereoOutputSampleRate(), rate, reason: '$mode');
        expect(s.getActualStereoOutputSamplerate(), rate, reason: '$mode');
        expect(s.getAnalogOutputMode(), mode);
        s.setMIDIDelayMode(MidiDelayMode.immediate);
        expect(s.playMsg(0x91 | (60 << 8) | (100 << 16)), isTrue);
        // 0.5 s at the mode's output rate.
        final frames = rate ~/ 2;
        final out = Int16List(frames * 2);
        s.render(out, frames);
        expect(_peak(out), greaterThan(100), reason: '$mode render');
        s.close();
      });
    }, skip: skipReason);

    test('float renderer: renderFloat and int render are non-silent', () {
      const frames = 16000;
      double renderFloatPeak() {
        final s = _openedSynth(roms!, rendererType: RendererType.float);
        s.setMIDIDelayMode(MidiDelayMode.immediate);
        expect(s.playMsg(0x91 | (60 << 8) | (100 << 16)), isTrue);
        final out = Float32List(frames * 2);
        s.renderFloat(out, frames);
        final peak = _peakFloat(out);
        s.close();
        return peak;
      }

      int renderIntPeakOnFloatSynth() {
        final s = _openedSynth(roms!, rendererType: RendererType.float);
        s.setMIDIDelayMode(MidiDelayMode.immediate);
        expect(s.playMsg(0x91 | (60 << 8) | (100 << 16)), isTrue);
        final out = Int16List(frames * 2);
        s.render(out, frames);
        final peak = _peak(out);
        s.close();
        return peak;
      }

      double renderFloatPeakOnIntSynth() {
        final s = _openedSynth(roms!);
        s.setMIDIDelayMode(MidiDelayMode.immediate);
        expect(s.playMsg(0x91 | (60 << 8) | (100 << 16)), isTrue);
        final out = Float32List(frames * 2);
        s.renderFloat(out, frames);
        final peak = _peakFloat(out);
        s.close();
        return peak;
      }

      expect(renderFloatPeak(), greaterThan(0.001));
      expect(renderIntPeakOnFloatSynth(), greaterThan(100));
      expect(renderFloatPeakOnIntSynth(), greaterThan(0.001));
    }, skip: skipReason);
  });
}
