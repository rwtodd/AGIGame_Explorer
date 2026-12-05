// Stage 10: SierraMidiDevice contract conformance tests.
//
// Drives SciAdLibDriver through the frozen SierraMidiDevice interface
// only and checks it reproduces the golden register trace the concrete
// driver produces (mirroring test/audio/sci_adlib_driver_test.dart
// fixtures). Also proves a second backend needs no OPL types.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/audio/midi/sierra_midi_device.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_driver.dart';
import 'package:flutter_agigame/audio/opl/sci_adlib_patch.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';

/// Recording fake [OplRegisterSink].
final class RecordingSink implements OplRegisterSink {
  final List<int> addresses = [];
  final List<int> values = [];

  @override
  void writeRegister(int address, int value) {
    addresses.add(address);
    values.add(value);
  }

  @override
  void reset() {
    addresses.clear();
    values.clear();
  }

  void clear() {
    addresses.clear();
    values.clear();
  }
}

SciAdlibBank makeBank() => SciAdlibBank.fromBytes(Uint8List(1344));

SciMidiTrack makeLateTrack() {
  final channels = [
    for (var i = 0; i < 16; i++)
      SciMidiChannelInit(
        channel: i,
        rawBytes: i == 0 ? [2, 0x04] : [0, 0],
        requestedVoices: i == 0 ? 2 : 0,
        playMask: i == 0 ? 0x04 : 0,
      ),
  ];
  return SciMidiTrack(
    variant: SciMidiHeaderVariant.late,
    headerSize: 33,
    flagsByte: 0,
    hasDigitalSample: false,
    sampleFlagSetButNoData: false,
    sample: null,
    channels: channels,
    events: const [],
    cues: const [],
    loopTick: null,
    totalTicks: 0,
    hasEndOfTrack: false,
    isTruncated: false,
    truncatedTail: Uint8List(0),
  );
}

SciMidiEvent noteOnEv(int tick, int channel, int note, int velocity) =>
    SciMidiEvent(
      tick: tick,
      kind: SciMidiEventKind.noteOn,
      channel: channel,
      status: 0x90 | channel,
      data1: note,
      data2: velocity,
    );

SciMidiEvent programEv(int tick, int channel, int program) => SciMidiEvent(
      tick: tick,
      kind: SciMidiEventKind.programChange,
      channel: channel,
      status: 0xC0 | channel,
      data1: program,
    );

/// Runs the sequence (open, initTrack, script of interface calls) and
/// returns the register trace. [viaInterface] toggles the static type
/// used to drive the driver.
(List<int>, List<int>) driveThrough({
  required bool viaInterface,
}) {
  final sink = RecordingSink();
  final concrete = SciAdLibDriver(bank: makeBank(), sink: sink);
  final SierraMidiDevice device = concrete;
  final track = makeLateTrack();

  void run(SierraMidiDevice d) {
    d.open();
    d.initTrack(track);
    d.handleEvent(programEv(0, 0, 5));
    d.handleEvent(noteOnEv(0, 0, 60, 100));
    d.setMasterVolume(9);
    d.handleEvent(noteOnEv(1, 0, 64, 100));
    d.allNotesOff();
  }

  if (viaInterface) {
    run(device);
  } else {
    concrete.open();
    concrete.initTrack(track);
    concrete.handleEvent(programEv(0, 0, 5));
    concrete.handleEvent(noteOnEv(0, 0, 60, 100));
    concrete.setMasterVolume(9);
    concrete.handleEvent(noteOnEv(1, 0, 64, 100));
    concrete.allNotesOff();
  }
  return (List<int>.from(sink.addresses), List<int>.from(sink.values));
}

/// A hand-written backend: proves a second implementation compiles
/// against the interface with no OPL types.
final class FakeMidiDevice implements SierraMidiDevice {
  @override
  SierraMidiDeviceCapabilities get capabilities =>
      const SierraMidiDeviceCapabilities(
        channelFilterDevice: SciMidiDevice.mt32,
        polyphony: 32,
        requiresPatchBank: false,
      );

  @override
  int masterVolume = 15;

  @override
  void open() => masterVolume = 15;

  @override
  void initTrack(SciMidiTrack track) {}

  @override
  void handleEvent(SciMidiEvent event) {}

  @override
  void setMasterVolume(int volume) => masterVolume = volume.clamp(0, 15);

  @override
  void allNotesOff() {}
}

void main() {
  group('SierraMidiDevice contract', () {
    test('SciAdLibDriver is a SierraMidiDevice; open writes golden sequence',
        () {
      final sink = RecordingSink();
      final SierraMidiDevice device =
          SciAdLibDriver(bank: makeBank(), sink: sink);

      device.open();

      // Same golden asserted in sci_adlib_driver_test.dart.
      expect(sink.addresses, [0xBD, 0x08, 0x01]);
      expect(sink.values, [0, 0, 0x20]);
    });

    test('interface-driven trace equals concrete-driven trace', () {
      final viaInterface = driveThrough(viaInterface: true);
      final viaConcrete = driveThrough(viaInterface: false);
      expect(viaInterface.$1, viaConcrete.$1);
      expect(viaInterface.$2, viaConcrete.$2);
      expect(viaInterface.$1, isNotEmpty);
    });

    test('capabilities match the AdLib backend', () {
      final SierraMidiDevice device =
          SciAdLibDriver(bank: makeBank(), sink: RecordingSink());
      final caps = device.capabilities;
      expect(caps.channelFilterDevice, SciMidiDevice.adLib);
      expect(caps.polyphony, 9);
      expect(caps.requiresPatchBank, isTrue);
    });

    test('early profile polyphony follows voiceCap', () {
      final SierraMidiDevice device = SciAdLibDriver(
        bank: makeBank(),
        sink: RecordingSink(),
        profile: SciAdlibProfile.sci0Early,
      );
      expect(device.capabilities.polyphony, 8);
    });

    test('master volume round-trips through the interface', () {
      final SierraMidiDevice device =
          SciAdLibDriver(bank: makeBank(), sink: RecordingSink());
      device.open();
      expect(device.masterVolume, 15);
      device.setMasterVolume(9);
      expect(device.masterVolume, 9);
      device.allNotesOff();
    });

    test('hand-written fake backend compiles and satisfies the contract',
        () {
      final SierraMidiDevice fake = FakeMidiDevice();
      fake.open();
      fake.initTrack(makeLateTrack());
      fake.handleEvent(noteOnEv(0, 0, 60, 100));
      fake.setMasterVolume(7);
      expect(fake.masterVolume, 7);
      fake.allNotesOff();
      expect(fake.capabilities.channelFilterDevice, SciMidiDevice.mt32);
      expect(fake.capabilities.polyphony, 32);
      expect(fake.capabilities.requiresPatchBank, isFalse);
    });
  });
}
