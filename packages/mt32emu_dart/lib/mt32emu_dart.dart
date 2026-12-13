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

/// Pure-Dart port of munt's libmt32emu (Roland MT-32 emulation).
///
/// The synth itself lands in Phase 3 steps 3-6 of
/// `doc/mt32_opl_dart_libraries_plan.md` (flutter_agigame); ROM
/// identification is already public because host applications need
/// it to select and validate user-supplied ROM images.
library;

export 'src/rom_info.dart';

/// Upstream munt version this package ports.
const String mt32emuUpstreamVersion = '2.8.4';
