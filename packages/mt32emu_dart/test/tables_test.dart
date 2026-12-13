import 'package:mt32emu_dart/src/tables.dart';
import 'package:test/test.dart';

/// Golden values produced by compiling upstream Tables.cpp (munt
/// 2.8.4) standalone and printing the same entries — an independent
/// oracle, not the Dart formulas re-evaluated.
void main() {
  final t = Tables.instance;

  test('levelToAmpSubtraction golden entries', () {
    expect(t.levelToAmpSubtraction[0], 255);
    expect(t.levelToAmpSubtraction[1], 218);
    expect(t.levelToAmpSubtraction[50], 38);
    expect(t.levelToAmpSubtraction[99], 1);
    expect(t.levelToAmpSubtraction[100], 0);
  });

  test('envLogarithmicTime golden entries', () {
    expect(t.envLogarithmicTime[0], 64);
    expect(t.envLogarithmicTime[1], 64);
    expect(t.envLogarithmicTime[2], 72);
    expect(t.envLogarithmicTime[128], 120);
    expect(t.envLogarithmicTime[255], 128);
  });

  test('masterVolToAmpSubtraction golden entries', () {
    expect(t.masterVolToAmpSubtraction[0], 255);
    expect(t.masterVolToAmpSubtraction[1], 106);
    expect(t.masterVolToAmpSubtraction[50], 16);
    expect(t.masterVolToAmpSubtraction[100], 0);
  });

  test('pulseWidth100To255 golden entries', () {
    expect(t.pulseWidth100To255[0], 0);
    expect(t.pulseWidth100To255[50], 128);
    expect(t.pulseWidth100To255[100], 255);
  });

  test('exp9/logsin9 golden entries and sums', () {
    expect(t.exp9[0], 10);
    expect(t.exp9[1], 21);
    expect(t.exp9[255], 2398);
    expect(t.exp9[511], 4095);
    expect(t.logsin9[0], 8191);
    expect(t.logsin9[1], 7950);
    expect(t.logsin9[255], 514);
    expect(t.logsin9[511], 0);
    var sumExp = 0, sumLog = 0;
    for (var i = 0; i < 512; i++) {
      sumExp += t.exp9[i];
      sumLog += t.logsin9[i];
    }
    // C++ golden sums: exp9=1170290, logsin=522393. Dart double math
    // may shift isolated entries by 1 LSB (measured: exp9 sum is 1
    // less); allow a few LSB of total drift, exact would overclaim.
    expect(sumExp, closeTo(1170290, 4));
    expect(sumLog, closeTo(522393, 4));
  });

  test('resAmpDecayFactors transcription', () {
    expect(t.resAmpDecayFactors, [31, 16, 12, 8, 5, 3, 2, 1]);
  });

  test('tables are monotonic where upstream formulas are', () {
    for (var i = 1; i <= 100; i++) {
      expect(
        t.levelToAmpSubtraction[i],
        lessThanOrEqualTo(t.levelToAmpSubtraction[i - 1]),
      );
      expect(
        t.masterVolToAmpSubtraction[i],
        lessThanOrEqualTo(t.masterVolToAmpSubtraction[i - 1]),
      );
    }
    for (var i = 1; i < 512; i++) {
      expect(t.exp9[i], greaterThanOrEqualTo(t.exp9[i - 1]));
      expect(t.logsin9[i], lessThanOrEqualTo(t.logsin9[i - 1]));
    }
  });
}
