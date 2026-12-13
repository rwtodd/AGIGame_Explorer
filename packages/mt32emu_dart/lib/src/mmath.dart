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
// Pure-Dart port of mmath.h from munt libmt32emu 2.8.4.
//
// Upstream computes in C++ float; Dart has only double, so results
// may differ in the last bit(s). Table builders that truncate to
// integers can therefore differ by one LSB on isolated entries;
// this is inside the Phase 2 oracle noise floor.

import 'dart:math' as math;

/// Upstream FLOAT_PI (3.1415927f).
const double floatPi = 3.1415927;

/// Upstream FLOAT_2PI (6.2831853f).
const double float2Pi = 6.2831853;

/// Upstream FLOAT_LN_2 (0.6931472f).
const double floatLn2 = 0.6931472;

/// Upstream EXP2F default path: exp(FLOAT_LN_2 * x), described
/// upstream as an inaccurate-but-fast approximation. The reference
/// build (tool/build_mt32emu.sh) does not define
/// MT32EMU_WITH_EXP2F, so this is the path the oracle uses.
double exp2f(double x) => math.exp(floatLn2 * x);

/// Upstream LOG2F: log(x) / FLOAT_LN_2.
double log2f(double x) => math.log(x) / floatLn2;

/// Upstream LOG10F: log10(x).
double log10f(double x) => math.log(x) / math.ln10;
