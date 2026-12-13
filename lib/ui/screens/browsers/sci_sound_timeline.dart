import 'dart:math';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_agigame/sci/engine/sci_midi_track.dart';
import 'package:flutter_agigame/sci/engine/sci_note_spans.dart';
import 'package:flutter_agigame/ui/core/theme.dart';

/// Width reserved inside [SciPianoRollPainter] for pitch labels.
const double sciPianoRollGutter = 48.0;

/// Fixed 16-color EGA-ish palette, one entry per MIDI channel.
const List<Color> kSciChannelColors = [
  Color(0xFF55FFFF), // 0 cyan
  Color(0xFFFF55FF), // 1 magenta
  Color(0xFF55FF55), // 2 green
  Color(0xFFFFFF55), // 3 yellow
  Color(0xFF5555FF), // 4 blue
  Color(0xFFFFAA00), // 5 orange
  Color(0xFFAA55FF), // 6 violet
  Color(0xFF55FFAA), // 7 mint
  Color(0xFFFF5555), // 8 red
  Color(0xFFAAAAFF), // 9 lavender
  Color(0xFFAAFFAA), // 10 pale green
  Color(0xFFFFAAAA), // 11 pale red
  Color(0xFF00AAAA), // 12 dark cyan
  Color(0xFFAA00AA), // 13 dark magenta
  Color(0xFF00AA00), // 14 dark green
  Color(0xFFAAAA00), // 15 dark yellow
];

Color sciChannelColor(int channel) => kSciChannelColors[channel.clamp(0, 15)];

String sciPitchName(int pitch) {
  const names = [
    'C',
    'C#',
    'D',
    'D#',
    'E',
    'F',
    'F#',
    'G',
    'G#',
    'A',
    'A#',
    'B',
  ];
  final octave = (pitch ~/ 12) - 1;
  return '${names[pitch % 12]}$octave';
}

/// Piano-roll painter: note bars over a pitch/tick grid, cue markers on
/// top, and an amber dashed loop line.
class SciPianoRollPainter extends CustomPainter {
  final List<SciNoteSpan> spans;
  final List<SciMidiCue> cues;
  final int? loopTick;
  final int totalTicks;
  final Set<int> mutedChannels;

  const SciPianoRollPainter({
    required this.spans,
    required this.cues,
    required this.loopTick,
    required this.totalTicks,
    required this.mutedChannels,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= sciPianoRollGutter + 1 || size.height <= 0) return;
    final plotWidth = size.width - sciPianoRollGutter;
    const cueStrip = 16.0;
    final plotHeight = size.height - cueStrip;

    // Pitch range: padded by 2 semitones, minimum span 12.
    var minPitch = 60;
    var maxPitch = 72;
    if (spans.isNotEmpty) {
      minPitch = spans.map((s) => s.pitch).reduce(min) - 2;
      maxPitch = spans.map((s) => s.pitch).reduce(max) + 2;
      if (maxPitch - minPitch < 12) {
        final mid = (minPitch + maxPitch) ~/ 2;
        minPitch = mid - 6;
        maxPitch = minPitch + 12;
      }
    }
    final pitchSpan = maxPitch - minPitch;

    double xForTick(int tick) =>
        sciPianoRollGutter +
        (totalTicks > 0 ? (tick / totalTicks) * plotWidth : 0.0);
    double yForPitch(int pitch) =>
        cueStrip + (1.0 - ((pitch - minPitch) / pitchSpan)) * plotHeight;

    // Background.
    canvas.drawRect(
      Rect.fromLTWH(sciPianoRollGutter, cueStrip, plotWidth, plotHeight),
      Paint()..color = const Color(0xFF12171E),
    );

    // Vertical gridlines: every 60 ticks, lighter every 300.
    final grid60 = Paint()
      ..color = const Color(0xFF2A3442)
      ..strokeWidth = 1;
    final grid300 = Paint()
      ..color = const Color(0xFF3D4A5E)
      ..strokeWidth = 1;
    final total = totalTicks <= 0 ? 0 : totalTicks;
    for (var t = 0; t <= total; t += 60) {
      final x = xForTick(t);
      canvas.drawLine(
        Offset(x, cueStrip),
        Offset(x, cueStrip + plotHeight),
        t % 300 == 0 ? grid300 : grid60,
      );
    }

    // Horizontal gridlines + labels at C pitches.
    final textPainter = TextPainter(textDirection: TextDirection.ltr);
    final rowPaint = Paint()
      ..color = const Color(0xFF232D3A)
      ..strokeWidth = 1;
    for (var pitch = minPitch; pitch <= maxPitch; pitch++) {
      final y = yForPitch(pitch);
      if (pitch % 12 == 0) {
        canvas.drawLine(
          Offset(sciPianoRollGutter, y),
          Offset(sciPianoRollGutter + plotWidth, y),
          Paint()
            ..color = const Color(0xFF46536A)
            ..strokeWidth = 1,
        );
        textPainter.text = TextSpan(
          text: sciPitchName(pitch),
          style: const TextStyle(color: AgiTheme.egaMuted, fontSize: 9),
        );
        textPainter.layout();
        textPainter.paint(canvas, Offset(4, y - textPainter.height / 2));
      } else {
        canvas.drawLine(
          Offset(sciPianoRollGutter, y),
          Offset(sciPianoRollGutter + plotWidth, y),
          rowPaint,
        );
      }
    }

    // Loop line (amber dashed).
    final loop = loopTick;
    if (loop != null && total > 0) {
      final x = xForTick(loop.clamp(0, total));
      final dash = Paint()
        ..color = AgiTheme.egaAmber
        ..strokeWidth = 1.5;
      var y = cueStrip;
      while (y < cueStrip + plotHeight) {
        final end = min(y + 6.0, cueStrip + plotHeight);
        canvas.drawLine(Offset(x, y), Offset(x, end), dash);
        y += 11.0;
      }
    }

    // Note bars.
    final rowHeight = plotHeight / pitchSpan;
    final barHeight = max(2.0, rowHeight - 2.0);
    for (final span in spans) {
      if (total <= 0) break;
      final muted = mutedChannels.contains(span.channel);
      final velocityAlpha =
          (0.45 + 0.55 * (span.velocity / 127.0).clamp(0.0, 1.0));
      final alpha = muted ? 0.15 : velocityAlpha;
      final startX = xForTick(span.startTick);
      final endX = xForTick(span.endTick);
      final width = max(2.0, endX - startX - 1);
      final y = yForPitch(span.pitch) - barHeight / 2;
      final rect = Rect.fromLTWH(startX, y, width, barHeight);
      final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(3));
      canvas.drawRRect(
        rrect,
        Paint()
          ..color = sciChannelColor(span.channel).withValues(alpha: alpha)
          ..style = PaintingStyle.fill,
      );
      if (!muted) {
        canvas.drawRRect(
          rrect,
          Paint()
            ..color = Colors.black45
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1,
        );
      }
    }

    // Cue markers along the top strip.
    final cuePaint = Paint()
      ..color = AgiTheme.egaCyan
      ..style = PaintingStyle.fill;
    for (final cue in cues) {
      if (total <= 0) break;
      final x = xForTick(cue.tick.clamp(0, total));
      final path = Path()
        ..moveTo(x - 4, 1)
        ..lineTo(x + 4, 1)
        ..lineTo(x, 9)
        ..close();
      canvas.drawPath(path, cuePaint);
      if (plotWidth > 200) {
        textPainter.text = TextSpan(
          text: '${cue.signal}',
          style: const TextStyle(color: AgiTheme.egaCyan, fontSize: 8),
        );
        textPainter.layout();
        textPainter.paint(canvas, Offset(x + 5, 0));
      }
    }
  }

  @override
  bool shouldRepaint(covariant SciPianoRollPainter oldDelegate) =>
      !identical(oldDelegate.spans, spans) ||
      oldDelegate.cues != cues ||
      oldDelegate.loopTick != loopTick ||
      oldDelegate.totalTicks != totalTicks ||
      oldDelegate.mutedChannels != mutedChannels;
}

/// Min/max column waveform of a digital sample's playable PCM window.
/// Bytes are unsigned 8-bit, decoded exactly as
/// `SciDigitalSamplePcmSource` decodes them (`(byte - 128) << 8`).
class SciWaveformPainter extends CustomPainter {
  final SciMidiSample sample;
  final Color color;

  const SciWaveformPainter({
    required this.sample,
    this.color = AgiTheme.egaAmber,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final bytes = sample.pcmBytes;
    final start = sample.playableOffset;
    final length = sample.playableLength;
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF12171E),
    );
    if (length <= 0) return;

    final midY = size.height / 2;
    final amp = size.height / 2 - 4;
    final columns = size.width.ceil().clamp(1, length);
    final paint = Paint()
      ..color = color.withValues(alpha: 0.85)
      ..strokeWidth = 1;
    for (var col = 0; col < columns; col++) {
      final from = (col * length / columns).floor();
      final to = max(from + 1, ((col + 1) * length / columns).floor());
      var lo = 1.0;
      var hi = -1.0;
      for (var i = from; i < to && i < length; i++) {
        final at = start + i;
        final v = at >= 0 && at < bytes.length
            ? ((bytes[at] - 128) / 128.0).clamp(-1.0, 1.0)
            : 0.0;
        lo = min(lo, v);
        hi = max(hi, v);
      }
      if (hi < lo) continue;
      canvas.drawLine(
        Offset(col.toDouble(), midY - hi * amp),
        Offset(col.toDouble(), midY - lo * amp),
        paint,
      );
    }
    canvas.drawLine(
      Offset(0, midY),
      Offset(size.width, midY),
      Paint()
        ..color = const Color(0xFF3D4A5E)
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(covariant SciWaveformPainter oldDelegate) =>
      oldDelegate.sample != sample || oldDelegate.color != color;
}

/// Time/tick ruler with playhead marker (mirrors the AGI browser ruler).
class SciTimeRulerPainter extends CustomPainter {
  final int totalTicks;
  final double zoomScale;
  final int currentTick;

  const SciTimeRulerPainter({
    required this.totalTicks,
    required this.zoomScale,
    required this.currentTick,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final linePaint = Paint()
      ..color = AgiTheme.egaBorder
      ..strokeWidth = 1;
    canvas.drawLine(
      Offset(0, size.height - 1),
      Offset(size.width, size.height - 1),
      linePaint,
    );
    if (totalTicks <= 0) return;

    final textPainter = TextPainter(textDirection: TextDirection.ltr);
    for (var t = 0; t <= totalTicks; t += 30) {
      final x = (t / totalTicks) * size.width;
      final isSecond = t % 60 == 0;
      final tickHeight = isSecond ? 10.0 : 5.0;
      canvas.drawLine(
        Offset(x, size.height - 1 - tickHeight),
        Offset(x, size.height - 1),
        linePaint,
      );
      if (isSecond) {
        final sec = t ~/ 60;
        textPainter.text = TextSpan(
          text: '${sec}s (${t}t)',
          style: const TextStyle(color: AgiTheme.egaMuted, fontSize: 9),
        );
        textPainter.layout();
        textPainter.paint(canvas, Offset(x + 3, 0));
      }
    }

    final curX = (currentTick.clamp(0, totalTicks) / totalTicks) * size.width;
    final triangle = Path()
      ..moveTo(curX - 5, 0)
      ..lineTo(curX + 5, 0)
      ..lineTo(curX, 8)
      ..close();
    canvas.drawPath(
      triangle,
      Paint()
        ..color = AgiTheme.egaAmber
        ..style = ui.PaintingStyle.fill,
    );
  }

  @override
  bool shouldRepaint(covariant SciTimeRulerPainter oldDelegate) =>
      oldDelegate.totalTicks != totalTicks ||
      oldDelegate.zoomScale != zoomScale ||
      oldDelegate.currentTick != currentTick;
}

/// Vertical playhead needle drawn over the roll/waveform plot.
class SciPlayheadPainter extends CustomPainter {
  final int currentTick;
  final int totalTicks;
  final double trackWidth;

  const SciPlayheadPainter({
    required this.currentTick,
    required this.totalTicks,
    required this.trackWidth,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (totalTicks <= 0 || trackWidth <= 0) return;
    final x = (currentTick.clamp(0, totalTicks) / totalTicks) * trackWidth;
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height),
      Paint()
        ..color = const Color(0x66FFFF00)
        ..strokeWidth = 3,
    );
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height),
      Paint()
        ..color = AgiTheme.egaWhite
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(covariant SciPlayheadPainter oldDelegate) =>
      oldDelegate.currentTick != currentTick ||
      oldDelegate.totalTicks != totalTicks ||
      oldDelegate.trackWidth != trackWidth;
}
