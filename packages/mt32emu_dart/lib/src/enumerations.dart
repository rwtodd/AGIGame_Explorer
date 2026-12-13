// Copyright (C) 2003, 2004, 2005, 2006, 2008, 2009 Dean Beeler, Jerome Fisher
// Copyright (C) 2011-2022 Dean Beeler, Jerome Fisher, Sergey V. Mikayev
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
// Pure-Dart port of Enumerations.h from munt libmt32emu 2.8.4.

/// Methods for emulating the connection between the LA32 and the DAC,
/// which involves some hacks in the real devices for doubling the volume.
enum DacInputMode {
  /// Produces samples at double the volume, without tricks.
  /// Nicer overdrive characteristics than the DAC hacks (it simply clips
  /// samples within range). Higher quality than the real devices.
  nice,

  /// Produces samples that exactly match the bits output from the
  /// emulated LA32. Nicer overdrive, much less likely to overdrive,
  /// half the volume of any other mode. Perfect for debugging.
  pure,

  /// Re-orders the LA32 output bits as in early generation MT-32s.
  /// Bit order at DAC: 15 13 12 11 10 09 08 07 06 05 04 03 02 01 00 XX
  generation1,

  /// Re-orders the LA32 output bits as in later generations.
  /// Bit order at DAC: 15 13 12 11 10 09 08 07 06 05 04 03 02 01 00 14
  generation2,
}

/// Methods for emulating the effective delay of incoming MIDI messages
/// introduced by a MIDI interface.
enum MidiDelayMode {
  /// Process incoming MIDI events immediately.
  immediate,

  /// Delay incoming short MIDI messages as if transferred via a MIDI
  /// cable to a real hardware unit, and immediate sysex processing.
  delayShortMessagesOnly,

  /// Delay all incoming MIDI events as if transferred via a MIDI cable.
  delayAll,
}

/// Methods for emulating the effects of analogue circuits of real
/// hardware units on the output signal.
enum AnalogOutputMode {
  /// Only digital path is emulated.
  digitalOnly,

  /// Coarse emulation of LPF circuit. High frequencies are boosted,
  /// sample rate remains unchanged.
  coarse,

  /// Finer emulation of LPF circuit. Output signal is upsampled to
  /// 48 kHz to allow emulation of audible mirror spectra above 16 kHz.
  accurate,

  /// Same as [accurate] but the output signal is 2x oversampled
  /// (96 kHz).
  oversampled,
}

enum PartialState { inactive, attack, sustain, release }

enum SamplerateConversionQuality {
  /// Use this only when the speed is more important than quality.
  fastest,
  fast,
  good,
  best,
}

enum RendererType {
  /// 16-bit signed samples; accurate wave generator based on
  /// logarithmic fixed-point computations and LUTs.
  bit16s,

  /// Float samples; simplified wave generator model.
  float,
}

/// From internals.h.
enum PolyState {
  playing,
  held, // Key released on keyboard, but held by the pedal.
  releasing,
  inactive,
}

/// From internals.h.
enum ReverbMode { room, hall, plate, tapDelay }

// Global constants from globals.h (MT32EMU_* numeric defines, without
// the prefix). Export and version-tag macros are not ported.

/// Sample rate to use in mixing.
const int mt32emuSampleRate = 32000;

/// Default maximum number of partials playing simultaneously.
const int defaultMaxPartials = 32;

/// Maximum samples processed in one run. Does not limit render length.
const int maxSamplesPerRun = 4096;

/// Default size of the internal MIDI event queue.
const int defaultMidiEventQueueSize = 1024;

/// Maximum allowed size of MIDI parser input stream buffer.
const int maxStreamBufferSize = 32768;

/// MIDI buffer size used in real hardware devices (CM-32L: 1000 bytes).
const int sysexBufferSize = 1000;
