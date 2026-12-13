import 'dart:typed_data';

import 'package:test/test.dart';

import '../tool/mt32_renderer.dart';
import '../tool/mt32_script.dart';

/// Recording fake that proves script dispatch/splitting semantics
/// without any synth or ROMs.
final class RecordingRenderer implements Mt32Renderer {
  final List<(int, String)> log = [];
  int generated = 0;

  @override
  int get nativeSampleRate => 32000;
  @override
  int get droppedMessageCount => 0;
  @override
  void sendShortMessage(int packed) => log.add((generated, 'msg:$packed'));
  @override
  void sendSysEx(Uint8List bytes) =>
      log.add((generated, 'sysex:${bytes.length}'));
  @override
  void sendSysExNow(Uint8List bytes) =>
      log.add((generated, 'now:${bytes.length}'));
  @override
  void renderInto(Int16List out, int frames) {
    log.add((generated, 'render:$frames'));
    generated += frames;
  }

  @override
  void dispose() {}
}

void main() {
  test('rolandDt1 framing and checksum', () {
    final msg = rolandDt1(0x100016, [100]);
    expect(msg.sublist(0, 5), [0xF0, 0x41, 0x10, 0x16, 0x12]);
    expect(msg.sublist(5, 8), [0x10, 0x00, 0x16]);
    expect(msg[8], 100);
    final sum = 0x10 + 0x00 + 0x16 + 100;
    expect(msg[9], (-sum) & 0x7F);
    expect(msg[10], 0xF7);
    // Roland checksum property: address + data + checksum == 0 mod 128.
    expect((sum + msg[9]) % 128, 0);
  });

  test('packShort layout', () {
    expect(packShort(0x93, 60, 100), 0x93 | (60 << 8) | (100 << 16));
    expect(packShort(0xC2, 5), 0xC2 | (5 << 8));
  });

  test('scripts are sorted and deterministic', () {
    final a = combinedScript();
    final b = combinedScript();
    expect(a.totalFrames, b.totalFrames);
    expect(a.events.length, b.events.length);
    for (var i = 1; i < a.events.length; i++) {
      expect(a.events[i].frame, greaterThanOrEqualTo(a.events[i - 1].frame));
    }
    for (var i = 0; i < a.events.length; i++) {
      final ea = a.events[i], eb = b.events[i];
      expect(ea.frame, eb.frame);
      if (ea is ShortEvent && eb is ShortEvent) {
        expect(ea.packed, eb.packed);
      }
    }
  });

  test('renderWith splits exactly at event frames', () {
    final script = Mt32Script([
      ShortEvent(0, packShort(0xC1, 3)),
      ShortEvent(100, packShort(0x91, 60, 90)),
      SysexEvent(250, rolandDt1(kAddrMasterVolume, [50])),
      ShortEvent(250, packShort(0x81, 60, 0)),
    ], 400);
    final fake = RecordingRenderer();
    final out = script.renderWith(fake);
    expect(out.length, 800);
    expect(fake.generated, 400);
    final renders = fake.log.where((e) => e.$2.startsWith('render:')).toList();
    expect(renders.map((e) => e.$2).toList(), [
      'render:100',
      'render:150',
      'render:150',
    ]);
    // Both frame-250 events dispatch before the render that starts at 250.
    final at250 = fake.log.indexWhere(
      (e) => e.$1 == 250 && e.$2 == 'render:150',
    );
    final sysexAt = fake.log.indexWhere((e) => e.$2.startsWith('sysex:'));
    expect(sysexAt, lessThan(at250));
  });

  test('singleNoteScript structure', () {
    final s = singleNoteScript(holdMs: 600, tailMs: 900);
    expect(s.totalFrames, 32000 * 1550 ~/ 1000);
    final shorts = s.events.whereType<ShortEvent>().toList();
    expect(shorts.map((e) => e.packed & 0xF0).toList(), [0xC0, 0x90, 0x80]);
  });
}
