import 'dart:typed_data';

import 'package:test/test.dart';

import '../tool/dart_mt32_renderer.dart';
import '../tool/mt32_script.dart';
import '../tool/oracle_compare.dart';
import '../tool/pcm_metrics.dart';

/// Phase 3 differential gate: the Dart port vs FFI munt 2.8.4 on the
/// synthetic oracle scripts. Skips — never fails — without the
/// native library or user-supplied ROMs (CI default).
///
/// Bounds are set from measurement, not aspiration (2026-12-08,
/// CM-32L ROMs): single-note rmsError 14.1 / correlation 0.99975 /
/// peak error 66 on peak 2532; combined rmsError 189.7 /
/// correlation 0.987. The Phase 2 oracle self-noise floor (munt's
/// unseeded libc rand() TVP jitter) measured correlation 0.979 on
/// the combined script, so the combined gate (0.97) sits just under
/// that floor, while the single-note gate (0.999, rms < 40) is far
/// stricter. The remaining gap is dominated by the TVP jitter
/// sequence differing (Dart per-instance PRNG vs libc rand()) and
/// last-bit float table differences — both recorded deviations.
void main() {
  final oracle = resolveOracle();
  final skipReason = oracle != null
      ? false
      : 'libmt32emu and/or ROMs unavailable '
            '(set MT32EMU_LIBRARY and MT32EMU_ROM_DIR)';

  Int16List renderDart(Mt32Script script) {
    final renderer = DartMt32Renderer.open(
      controlRomPath: oracle!.controlRom,
      pcmRomPath: oracle.pcmRom,
    );
    try {
      expect(renderer.nativeSampleRate, 32000);
      return script.renderWith(renderer);
    } finally {
      renderer.dispose();
    }
  }

  test('single note: Dart tracks FFI closely', () {
    final script = singleNoteScript();
    final ffi = renderFfi(script);
    final dart = renderDart(script);
    final cmp = comparePcm(ffi, dart);
    expect(pcmPeakAbs(dart), greaterThan(500));
    expect(cmp.correlation, greaterThan(0.999), reason: '$cmp');
    expect(cmp.rmsError, lessThan(40), reason: '$cmp');
    final ratio = pcmPeakAbs(dart) / pcmPeakAbs(ffi);
    expect(ratio, inInclusiveRange(0.95, 1.05));
  }, skip: skipReason);

  test('combined script: Dart within oracle noise band', () {
    final script = combinedScript();
    final ffi = renderFfi(script);
    final dart = renderDart(script);
    final cmp = comparePcm(ffi, dart);
    expect(pcmPeakAbs(dart), greaterThan(500));
    expect(cmp.correlation, greaterThan(0.97), reason: '$cmp');
    final ratio = pcmPeakAbs(dart) / pcmPeakAbs(ffi);
    expect(ratio, inInclusiveRange(0.9, 1.1));
  }, skip: skipReason);
}
