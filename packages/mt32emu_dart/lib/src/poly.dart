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
// Pure-Dart port of Poly.h / Poly.cpp from munt libmt32emu 2.8.4.
//
// Integer renderer only: Poly performs no sample rendering, so there
// are no FloatSample/LA32FloatPartialPair code paths or RendererType
// switches to drop. printDebug is omitted (monitor macros are 0).
//
// Upstream dereferences `part` (and through it the synth) without a
// null check in setState/startAbort/partialDeactivated; in real use
// Part always calls setPart() before a Poly is reset. The port guards
// those accesses with `?.` so a not-yet-assigned Poly is safe to touch;
// behaviour is identical whenever a part is assigned.

import 'enumerations.dart';
import 'partial.dart';
import 'partial_context.dart';
import 'structures.dart';

/// Port of upstream `class Poly`.
class Poly implements PolyContext {
  PartContext? _part;
  // Bit32u upstream (`unsigned int`); masked to 32 bits on assignment
  // in reset() because Dart `int` is 64-bit.
  int _key = 255;
  int _velocity = 255;
  int _activePartialCount = 0;
  bool _sustain = false;

  PolyState _state = PolyState.inactive;

  final List<Partial?> _partials = List<Partial?>.filled(4, null);

  Poly? _next;

  Poly();

  PartContext? get part => _part;

  /// Nullable: upstream `setPart(NULL)` detaches a freed poly.
  void setPart(PartContext? usePart) {
    _part = usePart;
  }

  void reset(int key, int velocity, bool sustain, List<Partial?> partials) {
    if (isActive()) {
      // This should never happen. (Upstream printDebug omitted.)
      for (var i = 0; i < 4; i++) {
        final partial = _partials[i];
        if (partial != null && partial.isActive()) {
          partial.deactivate();
          _activePartialCount--;
        }
      }
      _setState(PolyState.inactive);
    }

    _key = key & 0xffffffff; // Bit32u truncation
    _velocity = velocity & 0xffffffff; // Bit32u truncation
    _sustain = sustain;

    _activePartialCount = 0;
    for (var i = 0; i < 4; i++) {
      _partials[i] = partials[i];
      if (partials[i] != null) {
        _activePartialCount++;
        _setState(PolyState.playing);
      }
    }
  }

  bool noteOff(bool pedalHeld) {
    // Generally, non-sustaining instruments ignore note off. They die away eventually anyway.
    // Key 0 (only used by special cases on rhythm part) reacts to note off even if non-sustaining or pedal held.
    if (_state == PolyState.inactive || _state == PolyState.releasing) {
      return false;
    }
    if (pedalHeld) {
      if (_state == PolyState.held) {
        return false;
      }
      _setState(PolyState.held);
    } else {
      startDecay();
    }
    return true;
  }

  bool stopPedalHold() {
    if (_state != PolyState.held) {
      return false;
    }
    return startDecay();
  }

  bool startDecay() {
    if (_state == PolyState.inactive || _state == PolyState.releasing) {
      return false;
    }
    _setState(PolyState.releasing);

    for (var t = 0; t < 4; t++) {
      final partial = _partials[t];
      if (partial != null) {
        partial.startDecayAll();
      }
    }
    return true;
  }

  bool startAbort() {
    final synth = _part?.getSynth();
    if (_state == PolyState.inactive ||
        (synth != null && synth.isAbortingPoly())) {
      return false;
    }
    for (var t = 0; t < 4; t++) {
      final partial = _partials[t];
      if (partial != null) {
        partial.startAbort();
        if (synth != null) {
          synth.abortingPoly = this;
        }
      }
    }
    return true;
  }

  void _setState(PolyState newState) {
    if (_state == newState) return;
    final oldState = _state;
    _state = newState;
    _part?.polyStateChanged(oldState, newState);
  }

  void backupCacheToPartials(List<PatchCache> cache) {
    for (var partialNum = 0; partialNum < 4; partialNum++) {
      final partial = _partials[partialNum];
      if (partial != null) {
        partial.backupCache(cache[partialNum]);
      }
    }
  }

  /// Returns the internal key identifier.
  /// For non-rhythm, this is within the range 12 to 108.
  /// For rhythm on MT-32, this is 0 or 1 (special cases) or within the range 24 to 87.
  /// For rhythm on devices with extended PCM sounds (e.g. CM-32L), this is 0, 1 or 24 to 108
  @override
  int getKey() {
    return _key;
  }

  @override
  int getVelocity() {
    return _velocity;
  }

  @override
  bool canSustain() {
    return _sustain;
  }

  @override
  PolyState getState() {
    return _state;
  }

  int getActivePartialCount() {
    return _activePartialCount;
  }

  @override
  bool isActive() {
    return _state != PolyState.inactive;
  }

  // This is called by Partial to inform the poly that the Partial has deactivated
  @override
  void partialDeactivated(PartialContext partial) {
    for (var i = 0; i < 4; i++) {
      if (identical(_partials[i], partial)) {
        _partials[i] = null;
        _activePartialCount--;
      }
    }
    if (_activePartialCount == 0) {
      _setState(PolyState.inactive);
      final synth = _part?.getSynth();
      if (synth != null && identical(synth.abortingPoly, this)) {
        synth.abortingPoly = null;
      }
    }
    _part?.partialDeactivated(this);
  }

  Poly? getNext() {
    return _next;
  }

  void setNext(Poly? poly) {
    _next = poly;
  }
}
