import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_agigame/sci/loader/resource_type.dart';
import 'package:flutter_agigame/sci/loader/volume.dart';
import 'package:flutter_agigame/ui/core/theme.dart';
import 'package:flutter_agigame/ui/providers/game_launcher_provider.dart';
import 'package:flutter_agigame/ui/screens/browsers/sci_text_browser_screen.dart';
import 'package:flutter_agigame/ui/screens/browsers/sci_vocab_browser_screen.dart';

/// Text resource 0: NUL-separated strings, as the kernel reads them.
Uint8List textResource() => Uint8List.fromList([
  ...'Hello adventurer'.codeUnits,
  0,
  ...'Look behind you'.codeUnits,
  0,
  ...'A rusty key'.codeUnits,
  0,
]);

/// VOCAB.900 built like the synthetic in test/sci/sci_vocab_test.dart.
Uint8List vocab900Resource() {
  List<int> tail(int wordClass, int group) => [
    (wordClass >> 4) & 0xFF,
    ((wordClass & 0xF) << 4) | ((group >> 8) & 0xF),
    group & 0xFF,
  ];
  return Uint8List.fromList([
    ...List.filled(255 * 2, 0),
    0,
    ...'look'.codeUnits,
    0,
    ...tail(0x080, 42),
    2,
    ...'ck'.codeUnits,
    0,
    ...tail(0x002, 43),
    0,
    ...'examine'.codeUnits,
    0,
    ...tail(0x080, 42),
  ]);
}

/// Hand-built RESOURCE.MAP/RESOURCE.000, generalized from
/// test/ui/sci_sound_browser_screen_test.dart's makeVolumeDir.
Directory makeVolumeDir(Map<(SciResourceType, int), Uint8List> resources) {
  final dir = Directory.systemTemp.createTempSync('sci_text_vocab_test_');
  final mapBytes = BytesBuilder();
  final volBytes = BytesBuilder();
  var offset = 0;
  for (final entry in resources.entries) {
    final (type, number) = entry.key;
    final bytes = entry.value;
    final id = (type.typeCode << 11) | number;
    final mapEntry = Uint8List(6);
    ByteData.sublistView(mapEntry)
      ..setUint16(0, id, Endian.little)
      ..setUint32(2, offset, Endian.little);
    mapBytes.add(mapEntry);
    final volHeader = Uint8List(8);
    ByteData.sublistView(volHeader)
      ..setUint16(0, id, Endian.little)
      ..setUint16(2, bytes.length + 4, Endian.little)
      ..setUint16(4, bytes.length, Endian.little)
      ..setUint16(6, 0, Endian.little);
    volBytes.add(volHeader);
    volBytes.add(bytes);
    offset += 8 + bytes.length;
  }
  // End-of-map sentinel: zero id, offset 0xFFFFFFFF.
  final sentinel = Uint8List(6);
  ByteData.sublistView(sentinel).setUint32(2, 0xFFFFFFFF, Endian.little);
  mapBytes.add(sentinel);
  File('${dir.path}/RESOURCE.MAP').writeAsBytesSync(mapBytes.toBytes());
  File('${dir.path}/RESOURCE.000').writeAsBytesSync(volBytes.toBytes());
  return dir;
}

void main() {
  late Directory dir;
  late Directory textOnlyDir;
  late SciVolumeManager vol;
  late ProviderContainer container;

  setUp(() {
    dir = makeVolumeDir({
      (SciResourceType.text, 0): textResource(),
      (SciResourceType.vocab, 900): vocab900Resource(),
    });
    textOnlyDir = makeVolumeDir({(SciResourceType.text, 0): textResource()});
    vol = SciVolumeManager.fromDirectory(dir.path);
    container = ProviderContainer();
    final notifier = container.read(launcherProvider.notifier);
    notifier.state = notifier.state.copyWith(
      status: LauncherStatus.loaded,
      sciVolumeManager: vol,
    );
  });

  tearDown(() {
    try {
      vol.close();
    } catch (_) {}
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    if (textOnlyDir.existsSync()) textOnlyDir.deleteSync(recursive: true);
  });

  Future<void> mount(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(theme: AgiTheme.darkTheme, home: home),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  testWidgets('SciTextBrowserScreen renders decoded strings and count', (
    tester,
  ) async {
    await mount(tester, const SciTextBrowserScreen());

    expect(find.text('SCI TEXT BROWSER'), findsOneWidget);
    expect(find.text('TEXT 0'), findsOneWidget);
    // App bar + search row both show the string count.
    expect(find.text('3 strings'), findsWidgets);
    expect(find.text('Hello adventurer'), findsOneWidget);
    expect(find.text('Look behind you'), findsOneWidget);
    expect(find.text('A rusty key'), findsOneWidget);
  });

  testWidgets('SciTextBrowserScreen search filters strings', (tester) async {
    await mount(tester, const SciTextBrowserScreen());

    await tester.enterText(find.byType(TextField), 'rusty');
    await tester.pumpAndSettle();

    expect(find.text('A rusty key'), findsOneWidget);
    expect(find.text('Hello adventurer'), findsNothing);
  });

  testWidgets('SciVocabBrowserScreen renders VOCAB.900 groups and classes', (
    tester,
  ) async {
    await mount(tester, const SciVocabBrowserScreen());

    expect(find.text('SCI VOCAB BROWSER'), findsOneWidget);
    expect(find.text('VOCAB.900 • 3 words • 2 groups'), findsOneWidget);
    expect(find.text('group 42'), findsOneWidget);
    expect(find.text('group 43'), findsOneWidget);
    // Canonical text for group 42 and both synonym chips.
    expect(find.text('look'), findsOneWidget);
    expect(find.textContaining('examine (0x080 pronoun)'), findsOneWidget);
    expect(find.textContaining('look (0x080 pronoun)'), findsOneWidget);
    // Class 0x002 has no named constant: hex only.
    expect(find.textContaining('lock (0x002)'), findsOneWidget);
  });

  testWidgets('SciVocabBrowserScreen search filters by word text', (
    tester,
  ) async {
    await mount(tester, const SciVocabBrowserScreen());

    await tester.enterText(find.byType(TextField), 'examine');
    await tester.pumpAndSettle();

    expect(find.text('group 42'), findsOneWidget);
    expect(find.text('group 43'), findsNothing);
  });

  testWidgets('SciVocabBrowserScreen shows empty state without vocab', (
    tester,
  ) async {
    final textOnlyVol = SciVolumeManager.fromDirectory(textOnlyDir.path);
    addTearDown(() {
      try {
        textOnlyVol.close();
      } catch (_) {}
    });
    container.read(launcherProvider.notifier).state = container
        .read(launcherProvider.notifier)
        .state
        .copyWith(status: LauncherStatus.loaded, sciVolumeManager: textOnlyVol);

    await mount(tester, const SciVocabBrowserScreen());

    expect(
      find.text('No VOCAB.000 or VOCAB.900 resource in this game'),
      findsOneWidget,
    );
  });

  testWidgets('both browsers show empty state without a game', (tester) async {
    container.read(launcherProvider.notifier).state = const LauncherState();

    await mount(tester, const SciTextBrowserScreen());
    expect(find.text('No SCI game loaded'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await mount(tester, const SciVocabBrowserScreen());
    expect(find.text('No SCI game loaded'), findsOneWidget);
  });
}
