// Register-write sinks for the YM3812 (OPL2) core.
//
// A driver (e.g. a MIDI-to-OPL voice allocator) writes only through
// [OplRegisterSink], so tests can run against a recording fake sink
// with no chip. [Opl2ChipRegisterSink] adapts a real [Opl2Chip] for
// playback. The stereo variants layer a dual-OPL2 setup (two chips,
// per-side writes) on the same seam.

import 'opl2_chip.dart';

/// Sink for YM3812 register writes (address/value are 8-bit values).
///
/// The driver writes only through this interface. [reset] is invoked
/// by the driver before its open sequence is written.
abstract class OplRegisterSink {
  /// Writes one register ([address], [value], each 0..255).
  void writeRegister(int address, int value);

  /// Resets the sink (chip registers/state, or a test recording).
  void reset();
}

/// [OplRegisterSink] adapter forwarding to a real [Opl2Chip].
final class Opl2ChipRegisterSink implements OplRegisterSink {
  /// The wrapped chip.
  final Opl2Chip chip;

  Opl2ChipRegisterSink(this.chip);

  @override
  void writeRegister(int address, int value) =>
      chip.writeRegister(address, value);

  @override
  void reset() => chip.reset();
}

/// Stereo sink: layered on [OplRegisterSink] with per-side register
/// writes.
///
/// ScummVM-style dual-OPL2 enhancement: most writes go to both chips,
/// while velocity (0x40) writes may differ per side via pan scaling.
/// This is not OPL3 native panning and not strict single-YM3812 mono
/// hardware behavior.
abstract class StereoOplRegisterSink extends OplRegisterSink {
  /// Writes [leftValue] to the left chip and [rightValue] to the
  /// right chip at [address].
  void writeRegisterStereo(int address, int leftValue, int rightValue);
}

/// [StereoOplRegisterSink] wrapping two [Opl2Chip] instances (dual
/// OPL2).
final class DualOpl2ChipRegisterSink implements StereoOplRegisterSink {
  /// Left chip.
  final Opl2Chip leftChip;

  /// Right chip.
  final Opl2Chip rightChip;

  DualOpl2ChipRegisterSink(this.leftChip, this.rightChip);

  @override
  void writeRegister(int address, int value) {
    leftChip.writeRegister(address, value);
    rightChip.writeRegister(address, value);
  }

  @override
  void writeRegisterStereo(int address, int leftValue, int rightValue) {
    leftChip.writeRegister(address, leftValue);
    rightChip.writeRegister(address, rightValue);
  }

  @override
  void reset() {
    leftChip.reset();
    rightChip.reset();
  }
}
