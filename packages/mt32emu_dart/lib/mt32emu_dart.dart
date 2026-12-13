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
// Pure-Dart port of munt libmt32emu 2.8.4. See README.md.

/// Pure-Dart port of munt's libmt32emu (Roland MT-32 / CM-32L /
/// LAPC-I emulation), LGPL-2.1-or-later.
///
/// Most users want [Mt32Synth]: supply your own ROM images, send
/// MIDI, render 32 kHz stereo Int16 PCM. [Synth] is the full
/// munt-shaped API underneath it. [RomImage]/[identifyRom] handle
/// ROM validation; [ReportHandler] receives synth events.
///
/// Rendering options: integer (Bit16s) and float renderers, all
/// four analog output modes (digital-only 32 kHz, coarse 32 kHz,
/// accurate 48 kHz, oversampled 96 kHz), and arbitrary output rates
/// via [SampleRateConverter].
library;

export 'src/enumerations.dart';
export 'src/midi_stream_parser.dart' hide maxStreamBufferSize, sysexBufferSize;
export 'src/mt32_synth.dart';
export 'src/report_handler.dart';
export 'src/sample_rate_converter.dart';
export 'src/rom_info.dart';
export 'src/structures.dart';
export 'src/synth.dart' hide clipSampleEx, muteSampleBuffer;

/// Upstream munt version this package ports.
const String mt32emuUpstreamVersion = '2.8.4';
