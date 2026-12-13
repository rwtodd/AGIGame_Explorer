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
// You should have received a copy of the GNU Lesser General Public License
// along with this program.  If not, see <http://www.gnu.org/licenses/>.
//
// Pure-Dart port of Display.h / Display.cpp from munt libmt32emu 2.8.4.
//
// Dart int is 64-bit, so upstream Bit32u timestamps are masked with
// 0xFFFFFFFF where they are stored, and Bit32s timer comparisons use
// toSigned(32); each such site is commented. Byte values copied into
// the LCD buffers are masked with 0xFF (Bit8u semantics).
//
// Upstream reaches through Synth's friend access for controlROMData,
// controlROMMap and controlROMFeatures; Dart has no friend classes, so
// those are read as public Synth members (controlROMMap /
// controlROMFeatures come from SynthContext, controlROMData is a public
// Synth getter). getSoundGroupNameForPart
// returns a Dart String where upstream returns a const char* into an
// 8-character field; missing bytes pad with 0 exactly as the NUL-padded
// ROM entries would. Part.getCurrentInstrBytes-equivalent data likewise
// comes from the NUL-trimmed Part.getCurrentInstr() String, padded with
// 0 to the upstream 10-byte memcpy.

import 'dart:typed_data';

import 'synth.dart';

/// Transliteration of `Display::Mode` (Display.h), in upstream order.
enum DisplayMode {
  main,
  startupMessage,
  programChange,
  customMessage,
  errorMessage,
}

const List<int> _masterVolumeWithDelimiter = <int>[
  0x7c,
  0x20,
  0x20,
  0x30,
]; // "|  0"
const List<int> _masterVolumeWithDelimiterAndPrefix = <int>[
  0x7c,
  0x76,
  0x6f,
  0x6c,
  0x3a,
  0x20,
  0x20,
  0x30,
]; // "|vol:  0"
const int _rhythmPartCode = 0x52; // 'R'
const int _fieldDelimiter = 0x7c; // '|'
const int _activePartIndicator = 1;

const int _displayedVoicePartsCount = 5;
const int _soundGroupNameWithDelimiterSize = 8;
const int _timbreNameSize = 10;

// Upstream SAMPLE_RATE (globals.h MT32EMU_SAMPLE_RATE).
const int _sampleRate = 32000;

// This is the period to show those short blinks of MIDI MESSAGE LED and the
// rhythm part state: BLINK_TIME_MILLIS * SAMPLE_RATE / 1000 = 80 * 32000 / 1000.
const int _blinkTimeFrames = 80 * _sampleRate ~/ 1000;

// Display mode reset delay in frames (upstream TIMER1-derived constant).
const int _scheduledDisplayModeResetFrames = 41943;

final Uint8List _emptyMessage = Uint8List(1); // { 0 } upstream

/// Transliteration of the file-static `copyNullTerminatedString`
/// (Display.cpp): copies up to [lengthLimit] characters from possibly
/// NUL-terminated [source] into [destination]; the character at the NUL
/// terminator position (if any) and the rest of the destination are left
/// untouched. Offsets model the upstream raw pointers.
void copyNullTerminatedString(
  Uint8List destination,
  int destinationOffset,
  Uint8List source,
  int sourceOffset,
  int lengthLimit,
) {
  for (var i = 0; i < lengthLimit; i++) {
    final c = source[sourceOffset + i] & 0xff; // Bit8u
    if (c == 0) break;
    destination[destinationOffset + i] = c;
  }
}

/// Wraparound-aware Bit32u timer check (upstream `shouldResetTimer`):
/// true when [scheduledResetTimestamp] lies strictly in the past relative
/// to [renderedSampleCount]. Pure/static so it can be unit-tested.
bool shouldResetTimerAt(int scheduledResetTimestamp, int renderedSampleCount) {
  // Bit32s(scheduled - now): mask to Bit32u, then reinterpret as signed.
  return ((scheduledResetTimestamp - renderedSampleCount) & 0xffffffff)
          .toSigned(32) <
      0;
}

/// Facilitates emulation of internal state of the MIDI MESSAGE LED and the
/// MT-32 LCD. Transliteration of `Display` (Display.h / Display.cpp).
class Display {
  static const int lcdTextSize = 20; // LCD_TEXT_SIZE

  final Synth synth;

  bool _lastLEDState = false;
  bool _lcdDirty = false;
  bool _lcdUpdateSignalled = false;
  bool _lastRhythmPartState = false;
  final List<bool> _voicePartStates = List<bool>.filled(8, false);

  int _lastProgramChangePartIndex = 0; // Bit8u
  String _lastProgramChangeSoundGroupName = '';
  final Uint8List _lastProgramChangeTimbreName = Uint8List(_timbreNameSize);

  DisplayMode _mode = DisplayMode.startupMessage;
  int _displayResetTimestamp = 0; // Bit32u
  bool _displayResetScheduled = false;
  int _midiMessageLEDResetTimestamp = 0; // Bit32u
  bool _midiMessagePlayedSinceLastReset = false;
  int _rhythmStateResetTimestamp = 0; // Bit32u
  bool _rhythmNotePlayedSinceLastReset = false;

  final Uint8List _displayBuffer = Uint8List(lcdTextSize);
  final Uint8List _customMessageBuffer = Uint8List(lcdTextSize);

  Display(this.synth) {
    _scheduleDisplayReset();
    final startupMessageOffset = synth.controlROMMap.startupMessage;
    for (var i = 0; i < lcdTextSize; i++) {
      _displayBuffer[i] = _romByteAt(startupMessageOffset + i);
    }
    _customMessageBuffer.fillRange(0, lcdTextSize, 0x20); // ' '
    // voicePartStates already zero-filled by the field initializer.
  }

  ({bool ledState, bool ledUpdated, bool lcdUpdated})
  checkDisplayStateUpdated() {
    var midiMessageLEDState = _midiMessagePlayedSinceLastReset;
    _midiMessagePlayedSinceLastReset = _maybeResetTimer(
      _midiMessagePlayedSinceLastReset,
      _midiMessageLEDResetTimestamp,
    );
    // Note, the LED represents activity of the voice parts only.
    for (
      var partIndex = 0;
      !midiMessageLEDState && partIndex < 8;
      partIndex++
    ) {
      midiMessageLEDState = _voicePartStates[partIndex];
    }
    final midiMessageLEDUpdated = _lastLEDState != midiMessageLEDState;
    _lastLEDState = midiMessageLEDState;

    if (_displayResetScheduled && _shouldResetTimer(_displayResetTimestamp)) {
      setMainDisplayMode();
    }

    if (_lastRhythmPartState != _rhythmNotePlayedSinceLastReset &&
        _mode == DisplayMode.main) {
      _lcdDirty = true;
    }
    _lastRhythmPartState = _rhythmNotePlayedSinceLastReset;
    _rhythmNotePlayedSinceLastReset = _maybeResetTimer(
      _rhythmNotePlayedSinceLastReset,
      _rhythmStateResetTimestamp,
    );

    final lcdUpdated = _lcdDirty && !_lcdUpdateSignalled;
    if (lcdUpdated) _lcdUpdateSignalled = true;
    return (
      ledState: midiMessageLEDState,
      ledUpdated: midiMessageLEDUpdated,
      lcdUpdated: lcdUpdated,
    );
  }

  /// Returns whether the MIDI MESSAGE LED is ON and the 20-byte LCD text.
  /// Bytes are exposed verbatim via [String.fromCharCodes] (masked to
  /// Bit8u), including any embedded NUL terminators upstream leaves in
  /// the buffer in narrow-LCD cases.
  ({bool ledOn, String text}) getDisplayState({bool narrowLCD = false}) {
    if (_lcdUpdateSignalled) {
      _lcdDirty = false;
      _lcdUpdateSignalled = false;

      switch (_mode) {
        case DisplayMode.customMessage:
          if (synth.isDisplayOldMT32Compatible()) {
            _displayBuffer.setAll(0, _customMessageBuffer);
          } else {
            copyNullTerminatedString(
              _displayBuffer,
              0,
              _customMessageBuffer,
              0,
              lcdTextSize,
            );
          }
        case DisplayMode.errorMessage:
          final sysexErrorMessageOffset = synth.controlROMMap.sysexErrorMessage;
          for (var i = 0; i < lcdTextSize; i++) {
            _displayBuffer[i] = _romByteAt(sysexErrorMessageOffset + i);
          }
        case DisplayMode.programChange:
          var writePosition = 0;
          _displayBuffer[writePosition++] =
              (0x31 + _lastProgramChangePartIndex) & 0xff; // '1' + index
          _displayBuffer[writePosition++] = _fieldDelimiter;
          if (narrowLCD) {
            _displayBuffer[writePosition + _timbreNameSize] = 0;
          } else {
            final groupName = _lastProgramChangeSoundGroupName;
            for (var i = 0; i < _soundGroupNameWithDelimiterSize; i++) {
              _displayBuffer[writePosition + i] = i < groupName.length
                  ? groupName.codeUnitAt(i) & 0xff
                  : 0;
            }
            writePosition += _soundGroupNameWithDelimiterSize;
          }
          copyNullTerminatedString(
            _displayBuffer,
            writePosition,
            _lastProgramChangeTimbreName,
            0,
            _timbreNameSize,
          );
        case DisplayMode.main:
          var writePosition = 0;
          for (
            var partIndex = 0;
            partIndex < _displayedVoicePartsCount;
            partIndex++
          ) {
            _displayBuffer[writePosition++] = _voicePartStates[partIndex]
                ? _activePartIndicator
                : (0x31 + partIndex) & 0xff; // '1' + partIndex
            _displayBuffer[writePosition++] = 0x20; // ' '
          }
          _displayBuffer[writePosition++] = _lastRhythmPartState
              ? _activePartIndicator
              : _rhythmPartCode;
          _displayBuffer[writePosition++] = 0x20; // ' '
          if (narrowLCD) {
            for (final c in _masterVolumeWithDelimiter) {
              _displayBuffer[writePosition++] = c;
            }
            _displayBuffer[writePosition] = 0;
          } else {
            for (final c in _masterVolumeWithDelimiterAndPrefix) {
              _displayBuffer[writePosition++] = c;
            }
          }
          var masterVol = synth.mt32ram.system.masterVol & 0xffffffff; // Bit32u
          while (masterVol > 0) {
            final quotient = masterVol ~/ 10;
            final remainder = masterVol % 10;
            _displayBuffer[--writePosition] =
                (0x30 + remainder) & 0xff; // '0' + digit
            masterVol = quotient;
          }
        case DisplayMode.startupMessage:
          break;
      }
    }

    return (ledOn: _lastLEDState, text: String.fromCharCodes(_displayBuffer));
  }

  void setMainDisplayMode() {
    _displayResetScheduled = false;
    _mode = DisplayMode.main;
    _lcdDirty = true;
  }

  void midiMessagePlayed() {
    _midiMessagePlayedSinceLastReset = true;
    // Bit32u addition wraps upstream; mask to 32 bits.
    _midiMessageLEDResetTimestamp =
        (synth.getRenderedSampleCount() + _blinkTimeFrames) & 0xffffffff;
  }

  void rhythmNotePlayed() {
    _rhythmNotePlayedSinceLastReset = true;
    // Bit32u addition wraps upstream; mask to 32 bits.
    _rhythmStateResetTimestamp =
        (synth.getRenderedSampleCount() + _blinkTimeFrames) & 0xffffffff;
    midiMessagePlayed();
    if (synth.isDisplayOldMT32Compatible() &&
        _mode == DisplayMode.customMessage) {
      setMainDisplayMode();
    }
  }

  void voicePartStateChanged(int partIndex, bool activated) {
    if (_mode == DisplayMode.main) _lcdDirty = true;
    _voicePartStates[partIndex] = activated;
    if (synth.isDisplayOldMT32Compatible() &&
        _mode == DisplayMode.customMessage) {
      setMainDisplayMode();
    }
  }

  void masterVolumeChanged() {
    if (_mode == DisplayMode.main) _lcdDirty = true;
  }

  void programChanged(int partIndex) {
    if (!synth.isDisplayOldMT32Compatible() &&
        (_mode == DisplayMode.customMessage ||
            _mode == DisplayMode.errorMessage)) {
      return;
    }
    _mode = DisplayMode.programChange;
    _lcdDirty = true;
    _scheduleDisplayReset();
    _lastProgramChangePartIndex = partIndex & 0xff; // Bit8u
    // Synth.getPart throws RangeError outside 0..8; upstream assumes a
    // valid part index here.
    final part = synth.getPart(partIndex);
    _lastProgramChangeSoundGroupName = synth.getSoundGroupNameForPart(part);
    // memcpy(lastProgramChangeTimbreName, part->getCurrentInstr(), 10);
    // the Dart String is NUL-trimmed, so pad the rest with 0.
    final instrumentName = part.getCurrentInstr();
    for (var i = 0; i < _timbreNameSize; i++) {
      _lastProgramChangeTimbreName[i] = i < instrumentName.length
          ? instrumentName.codeUnitAt(i) & 0xff
          : 0;
    }
  }

  void checksumErrorOccurred() {
    if (_mode != DisplayMode.errorMessage) {
      _mode = DisplayMode.errorMessage;
      _lcdDirty = true;
    }
    if (synth.isDisplayOldMT32Compatible()) {
      _scheduleDisplayReset();
    } else {
      _displayResetScheduled = false;
    }
  }

  bool customDisplayMessageReceived(
    Uint8List message,
    int startIndex,
    int length,
  ) {
    if (synth.isDisplayOldMT32Compatible()) {
      for (var i = 0; i < lcdTextSize; i++) {
        var c = i < length ? message[i] & 0xff : 0x20; // Bit8u, ' ' fill
        if (c < 32 || 127 < c) c = 0x20;
        _customMessageBuffer[i] = c;
      }
      if (!synth.controlROMFeatures.quirkDisplayCustomMessagePriority &&
          (_mode == DisplayMode.programChange ||
              _mode == DisplayMode.errorMessage)) {
        return false;
      }
      // Note, real devices keep the display reset timer running.
    } else {
      if (startIndex > 0x80) return false;
      if (startIndex == 0x80) {
        if (_mode != DisplayMode.programChange) setMainDisplayMode();
        return false;
      }
      _displayResetScheduled = false;
      if (startIndex < lcdTextSize) {
        var copyLength = length;
        if (copyLength > lcdTextSize - startIndex) {
          copyLength = lcdTextSize - startIndex;
        }
        for (var i = 0; i < copyLength; i++) {
          _customMessageBuffer[startIndex + i] = message[i] & 0xff; // Bit8u
        }
      }
    }
    _mode = DisplayMode.customMessage;
    _lcdDirty = true;
    return true;
  }

  void displayControlMessageReceived(Uint8List messageBytes, int length) {
    if (synth.isDisplayOldMT32Compatible()) {
      if (length == 1) {
        customDisplayMessageReceived(_customMessageBuffer, 0, lcdTextSize);
      } else {
        customDisplayMessageReceived(_emptyMessage, 0, 0);
      }
    } else {
      // Always assume the third byte to be zero for simplicity.
      if (length == 2) {
        customDisplayMessageReceived(
          _emptyMessage,
          (messageBytes[1] & 0xff) << 7,
          0,
        );
      } else if (length == 1) {
        _customMessageBuffer[0] = 0;
        customDisplayMessageReceived(_emptyMessage, 0x80, 0);
      }
    }
  }

  // Single access site for the startup banner and SysEx error message
  // bytes (upstream synth.controlROMData via friend access).
  int _romByteAt(int offset) => synth.controlROMData[offset] & 0xff; // Bit8u

  void _scheduleDisplayReset() {
    // Bit32u addition wraps upstream; mask to 32 bits.
    _displayResetTimestamp =
        (synth.getRenderedSampleCount() + _scheduledDisplayModeResetFrames) &
        0xffffffff;
    _displayResetScheduled = true;
  }

  bool _shouldResetTimer(int scheduledResetTimestamp) {
    return shouldResetTimerAt(
      scheduledResetTimestamp,
      synth.getRenderedSampleCount(),
    );
  }

  // Upstream takes bool&; Dart returns the possibly reset state.
  bool _maybeResetTimer(bool timerState, int scheduledResetTimestamp) {
    if (timerState && _shouldResetTimer(scheduledResetTimestamp)) {
      return false;
    }
    return timerState;
  }
}
