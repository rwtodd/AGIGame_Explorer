import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../tool/mt32_script.dart';
import '../tool/oracle_compare.dart';
import '../tool/pcm_metrics.dart';

/// Phase 2 gates. Skips — never fails — when the native library or
/// user-supplied ROMs are absent (CI default).
///
/// Identity is gated ACROSS PROCESSES: munt's TVP::nextPitch calls
/// libc rand() (TVP.cpp, unseeded), so two renders in one process
/// legitimately diverge; renders in fresh processes (each restarting
/// the default rand() sequence) must be bit-identical. The
/// in-process comparison is kept as a recorded noise-floor sanity
/// check that later Dart-vs-FFI tolerances must exceed.
void main() {
  final available = resolveOracle() != null;
  final skipReason = available
      ? false
      : 'libmt32emu and/or ROMs unavailable '
            '(set MT32EMU_LIBRARY and MT32EMU_ROM_DIR)';

  Future<Uint8List> renderInFreshProcess(String script) async {
    final dir = Directory.systemTemp.createTempSync('mt32_oracle');
    final out = '${dir.path}/$script.raw';
    final result = await Process.run(
      Platform.resolvedExecutable,
      ['run', 'tool/oracle_compare.dart', '--render', script, out],
      workingDirectory: Directory.current.path,
      environment: Platform.environment,
    );
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    final bytes = File(out).readAsBytesSync();
    dir.deleteSync(recursive: true);
    return bytes;
  }

  test(
    'single-note: bit-identical across fresh processes, audible',
    () async {
      final a = await renderInFreshProcess('single');
      final b = await renderInFreshProcess('single');
      expect(a, b, reason: 'fresh-process renders must be identical');
      final pcm = a.buffer.asInt16List(a.offsetInBytes);
      expect(pcmPeakAbs(pcm), greaterThan(500));
    },
    skip: skipReason,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test('combined: in-process noise floor sanity (not identity)', () {
    final script = combinedScript();
    final cmp = compareFfiVsFfi(script);
    final ref = renderFfi(script);
    expect(pcmPeakAbs(ref), greaterThan(500));
    expect(pcmRms(ref), greaterThan(50));
    // Oracle self-noise (TVP rand jitter): highly correlated but
    // not identical — this bounds meaningful Dart-vs-FFI tolerance.
    expect(cmp.correlation, greaterThan(0.95), reason: '$cmp');
  }, skip: skipReason);
}
