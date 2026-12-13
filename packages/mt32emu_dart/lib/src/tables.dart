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
// Pure-Dart port of Tables.h / Tables.cpp from munt libmt32emu
// 2.8.4. Formula transcriptions are line-for-line; see mmath.dart
// for the float-vs-double note.

import 'dart:math' as math;
import 'dart:typed_data';

import 'mmath.dart';

/// Constant lookup tables, built once. Upstream is a C++ singleton;
/// here [instance] is lazily initialized and immutable in use.
final class Tables {
  static final Tables instance = Tables._();

  /// CONFIRMED upstream: converts level-like parameters (output
  /// level, TVA level, expression) to amp subtractions.
  final Uint8List levelToAmpSubtraction = Uint8List(101);

  /// CONFIRMED upstream.
  final Uint8List envLogarithmicTime = Uint8List(256);

  /// CONFIRMED upstream (MT-32 control-ROM table; the #if 0 LAPC-I
  /// alternative upstream is not ported, matching the reference
  /// build).
  final Uint8List masterVolToAmpSubtraction = Uint8List(101);

  /// CONFIRMED upstream.
  final Uint8List pulseWidth100To255 = Uint8List(101);

  /// LA32 exponent table (12-bit values, 512 rows).
  final Uint16List exp9 = Uint16List(512);

  /// LA32 logarithmic sine table (13-bit values, 512 rows).
  final Uint16List logsin9 = Uint16List(512);

  /// Found upstream from sample analysis.
  final Uint8List resAmpDecayFactors = Uint8List.fromList(const [
    31,
    16,
    12,
    8,
    5,
    3,
    2,
    1,
  ]);

  Tables._() {
    for (var lf = 0; lf <= 100; lf++) {
      // CONFIRMED:KG upstream: matches a ROM table found by Mok.
      final fVal = (2.0 - log10f(lf + 1.0)) * 128.0;
      var val = (fVal + 1.0).toInt();
      if (val > 255) val = 255;
      levelToAmpSubtraction[lf] = val;
    }

    envLogarithmicTime[0] = 64;
    for (var lf = 1; lf <= 255; lf++) {
      // CONFIRMED:KG upstream: matches a ROM table found by Mok.
      envLogarithmicTime[lf] = (64.0 + log2f(lf.toDouble()) * 8.0).ceil();
    }

    // CONFIRMED upstream: based on a table found by Mok in the MT-32
    // control ROM. Upstream truncates toward zero via Bit8u cast of
    // a positive float expression.
    masterVolToAmpSubtraction[0] = 255;
    for (var masterVol = 1; masterVol <= 100; masterVol++) {
      masterVolToAmpSubtraction[masterVol] =
          (106.31 - 16.0 * log2f(masterVol.toDouble())).toInt() & 0xFF;
    }

    for (var i = 0; i <= 100; i++) {
      pulseWidth100To255[i] = (i * 255 / 100.0 + 0.5).toInt() & 0xFF;
    }

    // The LA32 exponent table: 512 rows of 12-bit values; ~i is the
    // bitwise NOT of the index (upstream: 8191.5f - EXP2F(13 + ~i/512)).
    for (var i = 0; i < 512; i++) {
      exp9[i] = (8191.5 - exp2f(13.0 + (~i) / 512.0)).toInt() & 0xFFFF;
    }

    // The LA32 logarithmic sine table: 512 rows of 13-bit values.
    for (var i = 1; i < 512; i++) {
      logsin9[i] =
          (0.5 - log2f(math.sin((i + 0.5) / 1024.0 * floatPi)) * 1024.0)
              .toInt() &
          0xFFFF;
    }
    // The very first value is clamped to the maximum 13-bit integer.
    logsin9[0] = 8191;
  }
}
