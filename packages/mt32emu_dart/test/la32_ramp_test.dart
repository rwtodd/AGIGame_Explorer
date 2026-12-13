import 'package:mt32emu_dart/src/enumerations.dart';
import 'package:mt32emu_dart/src/la32_ramp.dart';
import 'package:mt32emu_dart/src/tables.dart';
import 'package:test/test.dart';

/// Golden sequences from a C++ oracle: upstream LA32Ramp.cpp and
/// Tables.cpp (munt 2.8.4) compiled standalone in /tmp with a scripted
/// main printing startRamp/nextValue/checkInterrupt sequences. The
/// expected values below are that printed output, hardcoded; they are
/// not re-derived from the Dart formulas. Tokens ending in T/F are
/// `nextValue` followed by whether `checkInterrupt()` then returned
/// true (which consumes the interrupt).
void main() {
  setUpAll(() => LA32Ramp.initTables(Tables.instance));

  List<String> withInt(LA32Ramp r, int n) => [
    for (var i = 0; i < n; i++)
      '${r.nextValue()}${r.checkInterrupt() ? 'T' : 'F'}',
  ];
  List<int> values(LA32Ramp r, int n) => [
    for (var i = 0; i < n; i++) r.nextValue(),
  ];

  const ascSlow = [
    '32F',
    '64F',
    '96F',
    '128F',
    '160F',
    '192F',
    '224F',
    '256F',
    '288F',
    '320F',
    '352F',
    '384F',
    '416F',
    '448F',
    '480F',
    '512F',
    '544F',
    '576F',
    '608F',
    '640F',
    '672F',
    '704F',
    '736F',
    '768F',
    '800F',
    '832F',
    '864F',
    '896F',
    '928F',
    '960F',
    '992F',
    '1024F',
    '1056F',
    '1088F',
    '1120F',
    '1152F',
    '1184F',
    '1216F',
    '1248F',
    '1280F',
    '1312F',
    '1344F',
    '1376F',
    '1408F',
    '1440F',
    '1472F',
    '1504F',
    '1536F',
    '1568F',
    '1600F',
    '1632F',
    '1664F',
    '1696F',
    '1728F',
    '1760F',
    '1792F',
    '1824F',
    '1856F',
    '1888F',
    '1920F',
  ];
  const ascFast = [
    '480768F',
    '961536F',
    '1048576F',
    '1048576F',
    '1048576F',
    '1048576F',
    '1048576F',
    '1048576F',
    '1048576F',
    '1048576T',
    '1048576F',
    '1048576F',
    '1048576F',
    '1048576F',
    '1048576F',
    '1048576F',
    '1048576F',
    '1048576T',
    '1048576F',
    '1048576F',
  ];
  const ascTo36 = [
    '480768F',
    '961536F',
    '1442304F',
    '1923072F',
    '2403840F',
    '2884608F',
    '3365376F',
    '3846144F',
    '4326912F',
    '4807680F',
    '5288448F',
    '5769216F',
    '6249984F',
    '6730752F',
    '7211520F',
    '7692288F',
    '8173056F',
    '8653824F',
    '9134592F',
    '9437184F',
  ];
  const descComplete = [
    '8956415F',
    '8475646F',
    '7994877F',
    '7514108F',
    '7033339F',
    '6552570F',
    '6071801F',
    '5591032F',
    '5110263F',
    '4629494F',
    '4148725F',
    '3667956F',
    '3187187F',
    '2706418F',
    '2225649F',
    '1744880F',
    '1264111F',
    '783342F',
    '524288F',
    '524288F',
    '524288F',
    '524288F',
    '524288F',
    '524288F',
    '524288F',
    '524288T',
    '524288F',
    '524288F',
    '524288F',
    '524288F',
  ];
  const ascTo10 = [
    '480768F',
    '961536F',
    '1442304F',
    '1923072F',
    '2403840F',
    '2621440F',
    '2621440F',
    '2621440F',
    '2621440F',
    '2621440F',
    '2621440F',
    '2621440F',
    '2621440T',
    '2621440F',
    '2621440F',
    '2621440F',
    '2621440F',
    '2621440F',
    '2621440F',
    '2621440F',
  ];
  const descBelow = [
    '5242880F',
    '5242880F',
    '5242880F',
    '5242880F',
    '5242880F',
    '5242880F',
    '5242880F',
    '5242880T',
    '5242880F',
    '5242880F',
  ];
  const ascTo50Partial = [
    480768,
    961536,
    1442304,
    1923072,
    2403840,
    2884608,
    3365376,
    3846144,
    4326912,
    4807680,
    5288448,
    5769216,
    6249984,
    6730752,
    7211520,
    7692288,
    8173056,
    8653824,
    9134592,
    9615360,
  ];
  const zeroInc = [
    '9615360F',
    '9615360F',
    '9615360F',
    '9615360F',
    '9615360F',
    '9615360F',
    '9615360F',
    '9615360F',
    '9615360F',
    '9615360F',
  ];
  const ascAlreadyAbove = [
    '2621440F',
    '2621440F',
    '2621440F',
    '2621440F',
    '2621440F',
    '2621440F',
    '2621440F',
    '2621440T',
    '2621440F',
    '2621440F',
    '2621440F',
    '2621440F',
    '2621440F',
    '2621440F',
    '2621440F',
  ];
  const partial200 = [
    480768,
    961536,
    1442304,
    1923072,
    2403840,
    2884608,
    3365376,
    3846144,
    4326912,
    4807680,
    5288448,
    5769216,
    6249984,
    6730752,
    7211520,
    7692288,
    8173056,
    8653824,
    9134592,
    9615360,
    10096128,
    10576896,
    11057664,
    11538432,
    12019200,
    12499968,
    12980736,
    13461504,
    13942272,
    14423040,
    14903808,
    15384576,
    15865344,
    16346112,
    16826880,
    17307648,
    17788416,
    18269184,
    18749952,
    19230720,
    19711488,
    20192256,
    20673024,
    21153792,
    21634560,
    22115328,
    22596096,
    23076864,
    23557632,
    24038400,
  ];
  const afterReset = [
    '0F',
    '0F',
    '0F',
    '0F',
    '0F',
    '0F',
    '0F',
    '0F',
    '0F',
    '0F',
  ];
  const afterResetAsc8 = [
    '480768F',
    '961536F',
    '1442304F',
    '1923072F',
    '2097152F',
    '2097152F',
    '2097152F',
    '2097152F',
    '2097152F',
    '2097152F',
    '2097152F',
    '2097152T',
    '2097152F',
    '2097152F',
    '2097152F',
    '2097152F',
    '2097152F',
    '2097152F',
    '2097152F',
    '2097152T',
  ];
  const beforeReset = [480768, 961536, 1442304, 1923072, 2403840];
  const up200 = [480768, 961536, 1442304, 1923072, 2403840];
  const descTo0 = [
    '2401791F',
    '2399742F',
    '2397693F',
    '2395644F',
    '2393595F',
    '2391546F',
    '2389497F',
    '2387448F',
    '2385399F',
    '2383350F',
    '2381301F',
    '2379252F',
    '2377203F',
    '2375154F',
    '2373105F',
    '2371056F',
    '2369007F',
    '2366958F',
    '2364909F',
    '2362860F',
    '2360811F',
    '2358762F',
    '2356713F',
    '2354664F',
    '2352615F',
    '2350566F',
    '2348517F',
    '2346468F',
    '2344419F',
    '2342370F',
    '2340321F',
    '2338272F',
    '2336223F',
    '2334174F',
    '2332125F',
    '2330076F',
    '2328027F',
    '2325978F',
    '2323929F',
    '2321880F',
  ];
  const zeroIncFresh = ['0F', '0F', '0F', '0F', '0F'];
  const descZeroLowBits = [
    '0F',
    '0F',
    '0F',
    '0F',
    '0F',
    '0F',
    '0F',
    '0T',
    '0F',
    '0F',
  ];

  test('ascending slow ramp (target 16, increment 16)', () {
    final r = LA32Ramp()..startRamp(16, 16);
    expect(withInt(r, 60), ascSlow);
  });

  test('ascending fast ramp completes; interrupt re-fires while polling', () {
    // Upstream behaviour: after the countdown fires, further nextValue
    // calls re-enter the ramp branch (current == target), snap again,
    // and re-fire the interrupt 8 calls later. The oracle shows T at
    // calls 10 and 18.
    final r = LA32Ramp()..startRamp(4, 127);
    expect(withInt(r, 20), ascFast);
  });

  test('descending ramp completes to target', () {
    final r = LA32Ramp()..startRamp(36, 127);
    expect(withInt(r, 20), ascTo36);
    r.startRamp(2, 0xFF);
    expect(withInt(r, 30), descComplete);
  });

  test('descending when already below target snaps to target', () {
    final r = LA32Ramp()..startRamp(10, 127);
    expect(withInt(r, 20), ascTo10);
    r.startRamp(20, 0x80 | 16);
    expect(withInt(r, 10), descBelow);
  });

  test('zero increment holds value; ascending already above snaps down', () {
    final r = LA32Ramp()..startRamp(50, 127);
    expect(values(r, 20), ascTo50Partial);
    r.startRamp(99, 0);
    expect(withInt(r, 10), zeroInc);
    r.startRamp(10, 16);
    expect(withInt(r, 15), ascAlreadyAbove);
  });

  test('isBelowCurrent at a partial ramp position', () {
    final r = LA32Ramp()..startRamp(200, 127);
    expect(values(r, 50), partial200);
    // The oracle reads the current value with one extra nextValue().
    expect(r.nextValue(), 24519168);
    expect(r.isBelowCurrent(0), isTrue);
    expect(r.isBelowCurrent(32), isTrue);
    expect(r.isBelowCurrent(64), isTrue);
    expect(r.isBelowCurrent(90), isTrue);
    expect(r.isBelowCurrent(91), isTrue);
    expect(r.isBelowCurrent(92), isTrue);
    expect(r.isBelowCurrent(128), isFalse);
    expect(r.isBelowCurrent(255), isFalse);
  });

  test('isBelowCurrent on a fresh ramp is always false', () {
    final r = LA32Ramp();
    expect(r.isBelowCurrent(0), isFalse);
    expect(r.isBelowCurrent(1), isFalse);
    expect(r.isBelowCurrent(128), isFalse);
    expect(r.isBelowCurrent(255), isFalse);
  });

  test('reset clears current, target and pending interrupt', () {
    final r = LA32Ramp()..startRamp(100, 127);
    expect(values(r, 5), beforeReset);
    r.reset();
    expect(withInt(r, 10), afterReset);
    r.startRamp(8, 127);
    expect(withInt(r, 20), afterResetAsc8);
  });

  test('descending partial ramp (target 0, increment 0xC0)', () {
    final r = LA32Ramp()..startRamp(200, 127);
    expect(values(r, 5), up200);
    r.startRamp(0, 0x80 | 64);
    expect(withInt(r, 40), descTo0);
  });

  test('zero increment on fresh ramp; descending with zero low bits', () {
    final r = LA32Ramp()..startRamp(16, 0);
    expect(withInt(r, 5), zeroIncFresh);
    // Increment 0x80: low 7 bits are 0 but the byte is nonzero, so a
    // small descending increment is computed and current (0) snaps to
    // target 0 with a delayed interrupt.
    r.startRamp(0, 0x80);
    expect(withInt(r, 10), descZeroLowBits);
  });

  test('interrupt fires exactly once per completion if not re-polled', () {
    final r = LA32Ramp()..startRamp(4, 127);
    var fires = 0;
    var fireAt = -1;
    for (var i = 0; i < 10; i++) {
      r.nextValue();
      if (r.checkInterrupt()) {
        fires++;
        fireAt = i;
      }
    }
    expect(fires, 1);
    expect(fireAt, 9);
    expect(r.checkInterrupt(), isFalse);
  });

  test('enumerations and global constants', () {
    expect(DacInputMode.values.map((e) => e.name), [
      'nice',
      'pure',
      'generation1',
      'generation2',
    ]);
    expect(MidiDelayMode.values.map((e) => e.name), [
      'immediate',
      'delayShortMessagesOnly',
      'delayAll',
    ]);
    expect(AnalogOutputMode.values.map((e) => e.name), [
      'digitalOnly',
      'coarse',
      'accurate',
      'oversampled',
    ]);
    expect(PartialState.values.map((e) => e.name), [
      'inactive',
      'attack',
      'sustain',
      'release',
    ]);
    expect(SamplerateConversionQuality.values.map((e) => e.name), [
      'fastest',
      'fast',
      'good',
      'best',
    ]);
    expect(RendererType.values.map((e) => e.name), ['bit16s', 'float']);
    expect(PolyState.values.map((e) => e.name), [
      'playing',
      'held',
      'releasing',
      'inactive',
    ]);
    expect(ReverbMode.values.map((e) => e.name), [
      'room',
      'hall',
      'plate',
      'tapDelay',
    ]);
    expect(mt32emuSampleRate, 32000);
    expect(defaultMaxPartials, 32);
    expect(maxSamplesPerRun, 4096);
    expect(defaultMidiEventQueueSize, 1024);
    expect(maxStreamBufferSize, 32768);
    expect(sysexBufferSize, 1000);
  });
}
