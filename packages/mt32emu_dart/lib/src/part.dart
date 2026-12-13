// Copyright (C) 2003, 2004, 2005, 2006, 2008, 2009 Dean Beeler, Jerome Fisher
// Copyright (C) 2011-2025 Dean Beeler, Jerome Fisher, Sergey V. Mikayev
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
// Pure-Dart port of Part.h / Part.cpp from munt libmt32emu 2.8.4.
//
// Integer renderer only: this file performs no sample rendering, so
// there are no FloatSample/LA32FloatPartialPair code paths or
// RendererType switches to drop. printDebug is omitted (monitor
// macros are 0).
//
// Dart has no overloads, so the upstream `abortFirstPoly` family is
// renamed: `abortFirstPoly()` (no key/state), `abortFirstPolyInState(
// PolyState)`, and `abortFirstPolyPreferHeld()`. The private
// key-matching overload used by playPoly is `abortFirstPolyForKey`.
// The PartialManager port calls these renamed members.
//
// Upstream `timbreTemp`/`patchTemp`/`rhythmTemp` are direct pointers
// into live synth memory; here they are accessors into
// `synth.mt32ram` (structures.dart), so they always alias the live
// bytes. `name`/`currentInstr` are Dart Strings (upstream fixed
// char arrays). Upstream's destructor deletes still-active polys;
// Dart garbage collection owns them instead, so there is no dispose.

import 'dart:typed_data';

import 'enumerations.dart';
import 'partial.dart';
import 'partial_context.dart';
import 'poly.dart';
import 'structures.dart';

const List<int> _partialStruct = <int>[0, 0, 2, 2, 1, 3, 3, 0, 3, 0, 2, 1, 3];

const List<int> _partialMixStruct = <int>[
  0,
  1,
  0,
  1,
  1,
  0,
  1,
  3,
  3,
  2,
  2,
  2,
  2,
];

void _copyBytes(
  Uint8List dst,
  int dstBase,
  Uint8List src,
  int srcBase,
  int length,
) {
  for (var i = 0; i < length; i++) {
    dst[dstBase + i] = src[srcBase + i];
  }
}

List<PatchCache> _makePatchCache4() => List<PatchCache>.generate(
  4,
  (_) => PatchCache(srcPartial: PartialParam(Uint8List(58), 0)),
);

/// Port of upstream `class PolyList`.
class PolyList {
  Poly? firstPoly;
  Poly? lastPoly;

  PolyList();

  bool isEmpty() {
    return firstPoly == null && lastPoly == null;
  }

  Poly? getFirst() {
    return firstPoly;
  }

  Poly? getLast() {
    return lastPoly;
  }

  void prepend(Poly poly) {
    poly.setNext(firstPoly);
    firstPoly = poly;
    lastPoly ??= poly;
  }

  void append(Poly poly) {
    poly.setNext(null);
    if (lastPoly != null) {
      lastPoly!.setNext(poly);
    }
    lastPoly = poly;
    firstPoly ??= poly;
  }

  Poly takeFirst() {
    final oldFirst = firstPoly!;
    firstPoly = oldFirst.getNext();
    if (firstPoly == null) {
      lastPoly = null;
    }
    oldFirst.setNext(null);
    return oldFirst;
  }

  void remove(Poly polyToRemove) {
    if (identical(polyToRemove, firstPoly)) {
      takeFirst();
      return;
    }
    for (var poly = firstPoly; poly != null; poly = poly.getNext()) {
      if (identical(poly.getNext(), polyToRemove)) {
        if (identical(polyToRemove, lastPoly)) {
          lastPoly = poly;
        }
        poly.setNext(polyToRemove.getNext());
        polyToRemove.setNext(null);
        break;
      }
    }
  }
}

/// Port of upstream `class Part`.
class Part implements PartContext {
  // 0=Part 1, .. 7=Part 8, 8=Rhythm
  final int partNum;

  bool _holdpedal = false;

  int _activePartialCount = 0;
  int _activeNonReleasingPolyCount = 0;
  final List<PatchCache> patchCache = _makePatchCache4();
  final PolyList activePolys = PolyList();

  final SynthContext synth;

  // "Part 1".."Part 8", "Rhythm" (upstream char name[8]).
  String name = '';
  // Upstream char currentInstr[11]; the 10-byte timbre name field.
  String currentInstr = '';
  // Values outside the valid range 0..100 imply no override.
  // Bit8u upstream; masked to 8 bits on assignment.
  int volumeOverride = 255;
  int modulation = 0; // Bit8u upstream
  int expression = 100; // Bit8u upstream
  int pitchBend = 0; // Bit32s upstream; signed-32 on assignment
  bool nrpn = false;
  int rpn = 0; // Bit16u upstream; masked to 16 bits on assignment
  // (patchTemp->patch.benderRange * 683) at the time of the last MIDI
  // program change or MIDI data entry. Bit16u upstream.
  int pitchBenderRange = 0;

  Part(this.synth, this.partNum) {
    // Upstream sets patchCache[0].dirty = true, then memsets the whole
    // patchCache to 0, which clears it again. The memset wins; a
    // refresh() (from the synth, setProgram or sysex handling) is what
    // marks the cache dirty. Dart field initializers above already
    // zero every PatchCache, matching the memset result.
    if (partNum == 8) {
      // The Rhythm part doesn't have just a single timbre associated.
      name = 'Rhythm';
    } else {
      name = 'Part ${partNum + 1}';
    }
    currentInstr = '';
  }

  // Direct pointer to sysex-addressable memory dedicated to this part
  // (valid for parts 1-8, null for rhythm), as a live accessor.
  TimbreParam? get timbreTemp =>
      partNum == 8 ? null : synth.mt32ram.timbreTemp(partNum);

  // Direct pointer into sysex-addressable memory, as a live accessor.
  PatchTemp get patchTemp => synth.mt32ram.patchTemp(partNum);

  static Part? getPart(SynthContext synth, int partNum) {
    return synth.getPart(partNum);
  }

  String getName() {
    return name;
  }

  @override
  SynthContext getSynth() {
    return synth;
  }

  @override
  PatchTemp getPatchTemp() {
    return patchTemp;
  }

  void setDataEntryMSB(int midiDataEntryMSB) {
    if (nrpn) {
      // The last RPN-related control change was for an NRPN,
      // which the real synths don't support.
      return;
    }
    if (rpn != 0) {
      // The RPN has been set to something other than 0,
      // which is the only RPN that these synths support
      return;
    }
    patchTemp.patch.benderRange = midiDataEntryMSB > 24 ? 24 : midiDataEntryMSB;
    updatePitchBenderRange();
  }

  void setNRPN() {
    nrpn = true;
  }

  void setRPNLSB(int midiRPNLSB) {
    nrpn = false;
    rpn = ((rpn & 0xff00) | midiRPNLSB) & 0xffff; // Bit16u truncation
  }

  void setRPNMSB(int midiRPNMSB) {
    nrpn = false;
    rpn = ((rpn & 0x00ff) | (midiRPNMSB << 8)) & 0xffff; // Bit16u
  }

  void setHoldPedal(bool pressed) {
    if (_holdpedal && !pressed) {
      _holdpedal = false;
      stopPedalHold();
    } else {
      _holdpedal = pressed;
    }
  }

  @override
  int getPitchBend() {
    return pitchBend;
  }

  void setBend(int midiBend) {
    // CONFIRMED:
    // Upstream: ((signed(midiBend) - 8192) * pitchBenderRange) >> 14,
    // stored to Bit32s. Dart int is 64-bit, so apply signed() (32-bit)
    // and toSigned(32) to match; >> on Dart int is arithmetic.
    pitchBend = (((midiBend.toSigned(32) - 8192) * pitchBenderRange) >> 14)
        .toSigned(32);
  }

  @override
  int getModulation() {
    return modulation;
  }

  void setModulation(int midiModulation) {
    modulation = midiModulation & 0xff; // Bit8u truncation
  }

  void resetAllControllers() {
    modulation = 0;
    expression = 100;
    pitchBend = 0;
    setHoldPedal(false);
  }

  void reset() {
    resetAllControllers();
    allSoundOff();
    rpn = 0xffff;
  }

  void refresh() {
    backupCacheToPartials(patchCache);
    for (var t = 0; t < 4; t++) {
      // Common parameters, stored redundantly
      patchCache[t].dirty = true;
      patchCache[t].reverb = patchTemp.patch.reverbSwitch > 0;
    }
    // memcpy(currentInstr, timbreTemp->common.name, 10) with
    // currentInstr[10] NUL-terminated upstream; the CommonParam name
    // accessor reads the same 10 bytes as a NUL-trimmed String.
    currentInstr = timbreTemp!.common.name;
    synth.newTimbreSet(partNum);
    updatePitchBenderRange();
  }

  String getCurrentInstr() {
    return currentInstr;
  }

  void refreshTimbre(int absTimbreNum) {
    if (getAbsTimbreNum() == absTimbreNum) {
      currentInstr = timbreTemp!.common.name;
      patchCache[0].dirty = true;
    }
  }

  void setPatch(PatchParam patch) {
    final dst = patchTemp.patch;
    _copyBytes(dst.mem, dst.base, patch.mem, patch.base, PatchParam.size);
  }

  void resetTimbre() {
    _holdpedal = false;
    allSoundOff();
    // *timbreTemp = synth->mt32ram.timbres[getAbsTimbreNum()].timbre;
    final src = synth.mt32ram.timbres(getAbsTimbreNum()).timbre;
    final dst = timbreTemp!;
    _copyBytes(dst.mem, dst.base, src.mem, src.base, TimbreParam.size);
  }

  int getAbsTimbreNum() {
    return (patchTemp.patch.timbreGroup * 64) + patchTemp.patch.timbreNum;
  }

  void setProgram(int patchNum) {
    setPatch(synth.mt32ram.patches(patchNum));
    resetTimbre();
    refresh();
  }

  void updatePitchBenderRange() {
    pitchBenderRange = (patchTemp.patch.benderRange * 683) & 0xffff; // Bit16u
  }

  void backupCacheToPartials(List<PatchCache> cache) {
    // check if any partials are still playing with the old patch cache
    // if so then duplicate the cached data from the part to the partial so that
    // we can change the part's cache without affecting the partial.
    // We delay this until now to avoid a copy operation with every note played
    for (
      var poly = activePolys.getFirst();
      poly != null;
      poly = poly.getNext()
    ) {
      poly.backupCacheToPartials(cache);
    }
  }

  void cacheTimbre(List<PatchCache> cache, TimbreParam timbre) {
    backupCacheToPartials(cache);
    var partialCount = 0;
    for (var t = 0; t < 4; t++) {
      if (((timbre.common.partialMute >> t) & 0x1) == 1) {
        cache[t].playPartial = true;
        partialCount++;
      } else {
        cache[t].playPartial = false;
        continue;
      }

      // Calculate and cache common parameters
      // cache[t].srcPartial = timbre->partial[t]; (by-value copy)
      final srcPartial = timbre.partial(t);
      _copyBytes(
        cache[t].srcPartial.mem,
        cache[t].srcPartial.base,
        srcPartial.mem,
        srcPartial.base,
        PartialParam.size,
      );

      cache[t].pcm = timbre.partial(t).wg.pcmWave;

      switch (t) {
        case 0:
          cache[t].pcmPartial =
              (_partialStruct[timbre.common.partialStructure12] & 0x2) != 0;
          cache[t].structureMix =
              _partialMixStruct[timbre.common.partialStructure12];
          cache[t].structurePosition = 0;
          cache[t].structurePair = 1;
          break;
        case 1:
          cache[t].pcmPartial =
              (_partialStruct[timbre.common.partialStructure12] & 0x1) != 0;
          cache[t].structureMix =
              _partialMixStruct[timbre.common.partialStructure12];
          cache[t].structurePosition = 1;
          cache[t].structurePair = 0;
          break;
        case 2:
          cache[t].pcmPartial =
              (_partialStruct[timbre.common.partialStructure34] & 0x2) != 0;
          cache[t].structureMix =
              _partialMixStruct[timbre.common.partialStructure34];
          cache[t].structurePosition = 0;
          cache[t].structurePair = 3;
          break;
        case 3:
          cache[t].pcmPartial =
              (_partialStruct[timbre.common.partialStructure34] & 0x1) != 0;
          cache[t].structureMix =
              _partialMixStruct[timbre.common.partialStructure34];
          cache[t].structurePosition = 1;
          cache[t].structurePair = 2;
          break;
      }

      cache[t].partialParam = timbre.partial(t);

      cache[t].waveform = timbre.partial(t).wg.waveform;
    }
    for (var t = 0; t < 4; t++) {
      // Common parameters, stored redundantly
      cache[t].dirty = false;
      cache[t].partialCount = partialCount;
      cache[t].sustain = (timbre.common.noSustain == 0);
    }
  }

  void setVolume(int midiVolume) {
    // CONFIRMED: This calculation matches the table used in the control ROM
    patchTemp.outputLevel =
        (midiVolume * 100 ~/ 127) & 0xff; // Bit8u truncation
  }

  @override
  int getVolume() {
    return volumeOverride <= 100 ? volumeOverride : patchTemp.outputLevel;
  }

  void setVolumeOverride(int volume) {
    volumeOverride = volume & 0xff; // Bit8u truncation
    // When volume is 0, we want the part to stop producing any sound at all.
    // For that to achieve, we have to actually stop processing NoteOn MIDI messages; merely
    // returning 0 volume is not enough - the output may still be generated at a very low level.
    // But first, we have to stop all the currently playing polys. This behaviour may also help
    // with performance issues, because parts muted this way barely consume CPU resources.
    if (volumeOverride == 0) allSoundOff();
  }

  int getVolumeOverride() {
    return volumeOverride;
  }

  @override
  int getExpression() {
    return expression;
  }

  void setExpression(int midiExpression) {
    // CONFIRMED: This calculation matches the table used in the control ROM
    expression = (midiExpression * 100 ~/ 127) & 0xff; // Bit8u
  }

  void setPan(int midiPan) {
    // NOTE: Panning is inverted compared to GM.
    if (synth.controlROMFeatures.quirkPanMult) {
      // MT-32: Divide by 9
      patchTemp.panpot = (midiPan ~/ 9) & 0xff; // Bit8u
    } else {
      // CM-32L: Divide by 8.5
      patchTemp.panpot = ((midiPan << 3) ~/ 68) & 0xff; // Bit8u
    }
  }

  /// Applies key shift to a MIDI key and converts it into an internal
  /// key value in the range 12-108.
  int midiKeyToKey(int midiKey) {
    if (synth.controlROMFeatures.quirkKeyShift) {
      // NOTE: On MT-32 GEN0, key isn't adjusted, and keyShift is applied further in TVP, unlike newer units:
      return midiKey;
    }
    // Upstream adds the raw Bit8u (24 = neutral, see Synth defaults)
    // and subtracts 24 below, cancelling the offset.
    var key = midiKey + patchTemp.patch.keyShift;
    if (key < 36) {
      // After keyShift is applied, key < 36, so move up by octaves
      while (key < 36) {
        key += 12;
      }
    } else if (key > 132) {
      // After keyShift is applied, key > 132, so move down by octaves
      while (key > 132) {
        key -= 12;
      }
    }
    key -= 24;
    return key;
  }

  void noteOn(int midiKey, int velocity) {
    final key = midiKeyToKey(midiKey);
    if (patchCache[0].dirty) {
      cacheTimbre(patchCache, timbreTemp!);
    }
    playPoly(patchCache, null, midiKey, key, velocity);
  }

  void noteOff(int midiKey) {
    stopNote(midiKeyToKey(midiKey));
  }

  void stopNote(int key) {
    for (
      var poly = activePolys.getFirst();
      poly != null;
      poly = poly.getNext()
    ) {
      // Generally, non-sustaining instruments ignore note off. They die away eventually anyway.
      // Key 0 (only used by special cases on rhythm part) reacts to note off even if non-sustaining or pedal held.
      if (poly.getKey() == key && (poly.canSustain() || key == 0)) {
        if (poly.noteOff(_holdpedal && key != 0)) {
          break;
        }
      }
    }
  }

  bool _abortFirstPolyForKey(int key) {
    for (
      var poly = activePolys.getFirst();
      poly != null;
      poly = poly.getNext()
    ) {
      if (poly.getKey() == key) {
        return poly.startAbort();
      }
    }
    return false;
  }

  bool abortFirstPolyInState(PolyState polyState) {
    for (
      var poly = activePolys.getFirst();
      poly != null;
      poly = poly.getNext()
    ) {
      if (poly.getState() == polyState) {
        return poly.startAbort();
      }
    }
    return false;
  }

  /// Abort the first poly in PolyState_HELD, or if none exists, the
  /// first active poly in any state.
  bool abortFirstPolyPreferHeld() {
    if (abortFirstPolyInState(PolyState.held)) {
      return true;
    }
    return abortFirstPoly();
  }

  bool abortFirstPoly() {
    if (activePolys.isEmpty()) {
      return false;
    }
    return activePolys.getFirst()!.startAbort();
  }

  void playPoly(
    List<PatchCache> cache,
    RhythmTemp? rhythmTemp,
    int midiKey,
    int key,
    int velocity,
  ) {
    // CONFIRMED: Even in single-assign mode, we don't abort playing polys if the timbre to play is completely muted.
    final needPartials = cache[0].partialCount;
    if (needPartials == 0) {
      return;
    }

    if ((patchTemp.patch.assignMode & 2) == 0) {
      // Single-assign mode
      _abortFirstPolyForKey(key);
      if (synth.isAbortingPoly()) return;
    }

    if (!synth.partialManager.freePartials(needPartials, partNum)) {
      synth.reportHandler.onNoteOnIgnored(
        needPartials,
        synth.partialManager.getFreePartialCount(),
      );
      return;
    }
    if (synth.isAbortingPoly()) {
      synth.reportHandler.onPlayingPolySilenced(
        needPartials,
        synth.partialManager.getFreePartialCount(),
      );
      return;
    }

    final poly = synth.partialManager.assignPolyToPart(this);
    if (poly == null) {
      return;
    }
    if ((patchTemp.patch.assignMode & 1) != 0) {
      // Priority to data first received
      activePolys.prepend(poly);
    } else {
      activePolys.append(poly);
    }

    final List<Partial?> partials = List<Partial?>.filled(4, null);
    for (var x = 0; x < 4; x++) {
      if (cache[x].playPartial) {
        partials[x] = synth.partialManager.allocPartial(partNum);
        _activePartialCount++;
      }
    }
    poly.reset(key, velocity, cache[0].sustain, partials);
    for (var x = 0; x < 4; x++) {
      final partial = partials[x];
      if (partial != null) {
        partial.startPartial(
          this,
          poly,
          cache[x],
          rhythmTemp,
          partials[cache[x].structurePair],
        );
      }
    }
    synth.reportHandler.onPolyStateChanged(partNum & 0xff); // Bit8u
  }

  void allNotesOff() {
    // The MIDI specification states - and Mok confirms - that all notes off (0x7B)
    // should treat the hold pedal as usual.
    for (
      var poly = activePolys.getFirst();
      poly != null;
      poly = poly.getNext()
    ) {
      // FIXME: This has special handling of key 0 in NoteOff that Mok has not yet confirmed applies to AllNotesOff.
      // if (poly->canSustain() || poly->getKey() == 0) {
      // FIXME: The real devices are found to be ignoring non-sustaining polys while processing AllNotesOff. Need to be confirmed.
      if (poly.canSustain()) {
        poly.noteOff(_holdpedal);
      }
    }
  }

  void allSoundOff() {
    // MIDI "All sound off" (0x78) should release notes immediately regardless of the hold pedal.
    // This controller is not actually implemented by the synths, though (according to the docs and Mok) -
    // we're only using this method internally.
    for (
      var poly = activePolys.getFirst();
      poly != null;
      poly = poly.getNext()
    ) {
      poly.startDecay();
    }
  }

  void stopPedalHold() {
    for (
      var poly = activePolys.getFirst();
      poly != null;
      poly = poly.getNext()
    ) {
      poly.stopPedalHold();
    }
  }

  int getActivePartialCount() {
    return _activePartialCount;
  }

  Poly? getFirstActivePoly() {
    return activePolys.getFirst();
  }

  int getActiveNonReleasingPartialCount() {
    var activeNonReleasingPartialCount = 0;
    for (
      var poly = activePolys.getFirst();
      poly != null;
      poly = poly.getNext()
    ) {
      if (poly.getState() != PolyState.releasing) {
        activeNonReleasingPartialCount += poly.getActivePartialCount();
      }
    }
    return activeNonReleasingPartialCount;
  }

  // This should only be called by Poly
  @override
  void partialDeactivated(PolyContext polyContext) {
    final poly = polyContext as Poly;
    _activePartialCount--;
    if (!poly.isActive()) {
      activePolys.remove(poly);
      synth.partialManager.polyFreed(poly);
      synth.reportHandler.onPolyStateChanged(partNum & 0xff); // Bit8u
    }
  }

  @override
  void polyStateChanged(PolyState oldState, PolyState newState) {
    switch (newState) {
      case PolyState.playing:
        if (_activeNonReleasingPolyCount++ == 0) {
          synth.voicePartStateChanged(partNum, true);
        }
        break;
      case PolyState.releasing:
      case PolyState.inactive:
        if (oldState == PolyState.playing || oldState == PolyState.held) {
          if (--_activeNonReleasingPolyCount == 0) {
            synth.voicePartStateChanged(partNum, false);
          }
        }
        break;
      case PolyState.held:
        break;
    }
  }
}

/// Port of upstream `class RhythmPart`.
class RhythmPart extends Part {
  // This caches the timbres/settings in use by the rhythm part
  final List<List<PatchCache>> drumCache = List<List<PatchCache>>.generate(
    85,
    (_) => _makePatchCache4(),
  );

  RhythmPart(super.synth, super.partNum) {
    refresh();
  }

  // Upstream `rhythmTemp` points at element 0 of
  // `synth->mt32ram.rhythmTemp[85]`; here each access goes through
  // the structures.dart accessor into the same live memory.
  RhythmTemp rhythmTempAt(int drumNum) {
    return synth.mt32ram.rhythmTemp(drumNum);
  }

  @override
  void refresh() {
    // (Re-)cache all the mapped timbres ahead of time
    for (
      var drumNum = 0;
      drumNum < synth.controlROMMap.rhythmSettingsCount;
      drumNum++
    ) {
      final drumTimbreNum = rhythmTempAt(drumNum).timbre;
      if (drumTimbreNum >= 127) {
        // 94 on MT-32
        continue;
      }
      final cache = drumCache[drumNum];
      backupCacheToPartials(cache);
      for (var t = 0; t < 4; t++) {
        // Common parameters, stored redundantly
        cache[t].dirty = true;
        cache[t].reverb = rhythmTempAt(drumNum).reverbSwitch > 0;
      }
    }
    updatePitchBenderRange();
  }

  @override
  void refreshTimbre(int absTimbreNum) {
    for (var m = 0; m < 85; m++) {
      if (rhythmTempAt(m).timbre == absTimbreNum - 128) {
        drumCache[m][0].dirty = true;
      }
    }
  }

  @override
  void resetTimbre() {
    // Upstream only printDebugs that this makes no sense for rhythm.
  }

  @override
  int getAbsTimbreNum() {
    // Upstream only printDebugs that this makes no sense for rhythm.
    return 0;
  }

  @override
  void setProgram(int patchNum) {
    // Upstream: empty (the monitor printDebug variant is omitted).
  }

  @override
  void setPan(int midiPan) {
    // CONFIRMED: This does change patchTemp, but has no actual effect on playback.
    super.setPan(midiPan);
  }

  @override
  void noteOn(int midiKey, int velocity) {
    if (midiKey < 24 || midiKey > 108) {
      // > 87 on MT-32
      return;
    }
    synth.rhythmNotePlayed();
    var key = midiKey;
    final drumNum = key - 24;
    final drumTimbreNum = rhythmTempAt(drumNum).timbre;
    const drumTimbreCountBase = 64;
    final drumTimbreCount =
        drumTimbreCountBase + synth.controlROMMap.timbreRCount;
    // 94 on MT-32, 128 on LAPC-I/CM32-L
    if (drumTimbreNum == 127 || drumTimbreNum >= drumTimbreCount) {
      // timbre #127 is OFF, no sense to play it
      return;
    }
    // CONFIRMED: Two special cases described by Mok
    if (drumTimbreNum == 64 + 6) {
      noteOff(0);
      key = 1;
    } else if (drumTimbreNum == 64 + 7) {
      // This noteOff(0) is not performed on MT-32, only LAPC-I
      noteOff(0);
      key = 0;
    }
    final absTimbreNum = drumTimbreNum + 128;
    final timbre = synth.mt32ram.timbres(absTimbreNum).timbre;
    currentInstr = timbre.common.name;
    if (drumCache[drumNum][0].dirty) {
      cacheTimbre(drumCache[drumNum], timbre);
    }
    playPoly(drumCache[drumNum], rhythmTempAt(drumNum), midiKey, key, velocity);
  }

  @override
  void noteOff(int midiKey) {
    stopNote(midiKey);
  }

  @override
  void polyStateChanged(PolyState oldState, PolyState newState) {}
}
