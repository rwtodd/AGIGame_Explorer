# Dart MT-32 (LGPL) + OPL2 library plan

Status: Phases 0–3 implemented 2026-12-08 (commits `2b0fe09`,
`7b3932e`, `1cb98fe`, `e8c8122`, `416aecc`, `1d3be0a`, `e09ae59`,
and the Phase 3 final-batch commit). Phases 4–6 remain.

Phase 3 result note: the Dart port renders through the public
`Mt32Synth` API at native 32 kHz. Measured against FFI munt 2.8.4
(CM-32L ROMs, `test/oracle_dart_vs_ffi_test.dart`): single-note
correlation 0.99975 (rmsError 14.1 LSB, peak error 66/2532),
combined-script correlation 0.987 — inside the oracle's own
in-process noise band (0.979, from munt's unseeded libc `rand()`
TVP jitter). Known v0.1 scope limits, all documented in-file:
integer renderer + digital-only output only (no float renderer,
analog LPF modes, or internal SRC), `dumpSysexBank`/`loadSysexFile`
deferred, and the TVP jitter uses a per-instance seeded PRNG
(deterministic across fresh Dart synths, unlike upstream).

## Goal

Two standalone, pure-Dart synth packages under `packages/`, built
repo-ready from day one so each can later move to its own GitHub repo
as a history-preserving lift:

1. **`mt32emu_dart`** — an LGPL-2.1-or-later Dart port of munt's
   mt32emu, with a general-purpose API (usable by a tracker/synth GUI,
   not just this app). It becomes flutter_agigame's MT-32 sound option
   and replaces the FFI backend after a soak period (Phase 5).
2. **`opl2`** — the existing clean-room YM3812 core extracted as its
   own package; the SCI AdLib driver/patch layer stays in the app.

Both cores are synchronous, instance-independent, and free of
`dart:io`/Flutter imports so they can run in any isolate; each
package also ships an optional isolate facade using
ownership-transferred buffers (Phase 4).

## Grounding

- The FFI surface is small and well-fenced: 16 C functions bound in
  `lib/audio/midi/mt32emu_ffi.dart`, but the app-facing contract is
  just `Mt32EmuSynth` — `open(...)`, `sendShortMessage`/`sendSysEx`/
  `sendSysExNow`, `nativeSampleRate`, `renderInt16`, `dispose` —
  behind the frozen `SciMt32MessageSink`/`SierraMidiDevice`
  interfaces, so a Dart synth drops in without touching
  `sci_mt32_driver.dart` or `sci_mt32_pcm_source.dart`. Render
  contract: native 32000 Hz stereo interleaved Int16, 1024-frame
  blocks split at absolute-tick event frames, no timestamp API
  (queued MIDI takes effect in emulated time), queue size 8192 with
  counted (not thrown) drops.
- Munt is pinned at 2.8.4 (`tool/build_mt32emu.sh`), macOS-only build
  today; the Windows DLL is still M5-open in
  `doc/sci_mt32_implementation_plan.md` — a pure-Dart port closes
  that gap for free. That doc already did the LGPL-port legal
  analysis (port = derivative, must stay LGPL, separate package
  workable, §6a source/relink route for AOT).
- Upstream license verified: mt32emu source headers are
  LGPL-2.1-or-later (the GPL `COPYING.txt` in the tree is the text
  the LGPL incorporates). ROMs stay user-supplied, never in
  git/tests — unchanged policy.
- OPL extraction is nearly free: `lib/audio/opl/opl2_chip.dart` +
  `opl_debug_snapshot.dart` are generic, depend only on
  `dart:math`/`dart:typed_data`, all state is per-instance, and
  `test/audio/opl2_chip_test.dart` (32 direct-chip tests) moves with
  them. Coupling is confined to the loader tail of
  `sci_adlib_patch.dart` and the driver/renderer/pcm-source SCI
  layer, which stays app-side behind the existing `OplRegisterSink`
  seam. Fixed native rate 49716 Hz, mono `generate(Int16List, int)`.
- There is no isolate usage anywhere in `lib/` today. All audio runs
  on the main isolate: `StreamingPcmPlayer`'s 25 ms timer drives
  `PcmSource.renderInto` synchronously into sinks that silence-pad
  on underrun. The natural boundary is therefore: player + OS sinks
  stay on main; the `PcmSource` implementation (track, driver,
  chip/synth, resampler) moves to a worker.
- Dart supports the requested handoff: `TransferableTypedData` sends
  in constant time and invalidates the sender's copy (creation is
  one O(n) copy; there is no shared-memory typed array in pure
  Dart). At 44.1 kHz stereo that's a 4 KB block per 1024 frames;
  control traffic is sparse (whole track + patch bank once per
  sound, then volume/seek-class messages).
- Repo is currently unlicensed with no multi-package precedent; CI
  is one macOS job (`flutter pub get` → `dart analyze` →
  `flutter test`). Audio test culture: deterministic synthetic
  renders with byte-identical/RMS/peak/pitch assertions, golden
  register traces, corpus tests that skip without
  `reference_games/`; root `.flac` files are manual listening
  oracles, never CI-compared.

## Key decisions

- **Two packages, no shared third package.** Each is self-contained
  (own `pubspec.yaml`, `LICENSE`, `README`, `CHANGELOG`, tests) so
  extraction later is `git filter-repo`/`subtree` on one directory.
  The isolate protocol is a documented convention duplicated per
  package (~100 lines), not a dependency. Root uses a pub workspace
  so path deps resolve in one `pub get`; packages start
  `publish_to: none`.
- **Port from the pinned munt 2.8.4 tarball, not master**, so the
  existing FFI build is an exact behavioral oracle throughout the
  port. The FFI backend is deleted only after the Dart port passes
  differential tests and a listening soak.
- **Fidelity target is perceptual, not bit-exact.** Munt renders in
  C++ `float`; Dart has only `double`, so sample-exact output is
  unattainable. The gate is differential metrics (per-note
  RMS/peak/correlation vs the FFI oracle) plus determinism within
  the Dart implementation. This matches the OPL core's existing
  "musical/register-level fidelity" posture.
- **General API first, SCI adapter second.** `mt32emu_dart` knows
  nothing of SCI: ROMs enter as bytes (file loading, if any, lives
  in a separate `io.dart` export so the core stays
  platform-neutral), MIDI enters as packed short messages and whole
  F0..F7 SysEx, audio leaves via `render(Int16List, frames)` at the
  native 32 kHz rate. The app keeps its own resampling and track
  dispatch. V1 deliberately excludes float rendering and arbitrary
  output rates (munt's internal SRC arrives in Phase 4.5);
  tracker-relevant extras that are cheap once the Synth is ported —
  ROM identification/version, active partial count, LCD display
  text — are in scope as read-only queries.
- **Isolate = optional facade, not a core requirement.** Cores stay
  plain synchronous classes (a tracker with its own audio thread
  uses them directly). The facade (`Mt32SynthIsolate`,
  `Opl2Isolate`, exported from each package's `isolate.dart`) spawns
  a worker, transfers ROM/init payloads once via
  `TransferableTypedData`, accepts frame-stamped control messages,
  and returns PCM blocks by ownership transfer with 2–4 blocks in
  flight against the host's lookahead. Events carry absolute frame
  stamps and the worker splits renders at event frames, preserving
  today's sample-position dispatch.
- **Licenses:** `mt32emu_dart` is LGPL-2.1-or-later with munt
  copyright notices retained per file. `opl2` is clean-room;
  license is the owner's choice (recommendation: BSD-3-Clause or
  MIT, decided in Phase 0); it does not force a license on the
  (still unlicensed) app.

## Steps

**Phase 0 — Packaging skeleton.** Create `packages/opl2/` and
`packages/mt32emu_dart/` shells: pubspecs (SDK `^3.13.0` to match
root), licenses, READMEs, `analysis_options.yaml`; root pub
workspace + path deps; CI gains per-package `dart pub get` /
`dart analyze` / `dart test` steps. Record the munt 2.8.4 source
under `reference_docs/` (gitignored) as the porting reference.
Exit gate: empty packages analyze and test green in CI locally.

**Phase 1 — Extract `opl2`.** Move `opl2_chip.dart` +
`opl_debug_snapshot.dart` verbatim (rename only the intra-package
import), plus the `OplRegisterSink` interface and its chip adapter
out of `sci_adlib_driver.dart`. Convert `opl2_chip_test.dart` from
`flutter_test` to `package:test` and move it into the package so
`dart test` runs standalone. App's SCI layer (patch parser types,
driver, renderer, pcm source) stays, importing `package:opl2`;
split the `sci_adlib_patch.dart` loader tail
(`sciLoadAdlibBank`/`sciReadAdlDrvFile`) out of the pure-parser
portion only if the move requires it. Exit gate: package's 32 tests
pass via `dart test`; app's existing AdLib renderer/driver/corpus
tests pass unchanged (byte-identical renders prove no drift).

**Phase 2 — MT-32 differential oracle harness.** In
`packages/mt32emu_dart/tool/` (test-only, may use the FFI build), a
harness that feeds an identical MIDI/SysEx script (synthetic notes,
program changes, pitch bend, a Sierra-style patch dump built from
synthetic bytes) to FFI munt and to the Dart synth, rendering both
at 32 kHz and reporting per-segment RMS error, peak error, and
correlation. ROM-dependent tests skip (never fail) when ROMs are
absent, following the existing `MT32EMU_ROM_DIR` convention. Exit
gate: harness reproduces identity (FFI vs FFI = zero error) and is
wired as a skipped-by-default package test.

Phase 2 finding (recorded 2026-12-08): munt is nondeterministic
in-process — `TVP::nextPitch` calls libc `rand()` (unseeded) for
timer jitter, so sequential renders in one process diverge
(measured: single-note rmsError ≈ 1.2 LSB, combined-script
correlation ≈ 0.979), while renders in fresh processes are
bit-identical. The identity gate therefore compares renders across
processes, and the in-process delta is recorded as the oracle
noise floor: Dart-vs-FFI tolerances in Phase 3 must be wider than
this floor to mean anything. The port implements the TVP jitter
with a per-instance seeded PRNG (deliberate deviation: deterministic
per instance, which upstream is not).

**Phase 3 — Port mt32emu in dependency order**, each step landing
with unit tests and, where audible, a harness checkpoint:

1. ROM structures & identification (`ROMInfo`, control/PCM ROM
   parsing, MT-32 vs CM-32L detection, version strings) — testable
   with synthetic ROM images, no audio.
2. Internal tables and structure definitions (timbre/patch/rhythm
   layouts, memory map).
3. MIDI queue semantics (8192-deep, counted drops) if needed beyond
   the packed-message entry points.
4. LA32 synthesis core: wave generator, ramp, TVA/TVF (incl. the
   analog-filter path at DIGITAL_ONLY behavior), `Partial`,
   `Poly`, `Part`, `PartialManager`.
5. `Synth` top level: part assignment, SysEx handling (incl.
   `playSysexNow` bypass semantics), master tuning/volume, reverb
   model.
6. Bit16s renderer + public `Mt32Synth` API (`open` from ROM bytes,
   message entry, `render`, `renderedSampleCount`,
   `nativeSampleRate`, state queries, idempotent `dispose` with
   `StateError`-after-dispose to match current semantics).

Exit gates per step: harness error within agreed tolerance for
single partial → single note → polyphony → SysEx-reprogrammed
timbre → full synthetic track; deterministic byte-identical
re-renders within Dart.

**Phase 4 — Performance gate, then isolate facades** (outside the
current goal scope; recorded for completeness). AOT benchmarks of
worst-case render cost; then the isolate facades in both packages
with sample-exact isolate-vs-inline tests.

**Phase 4.5 — Float rendering and higher sample rates**
(added 2026-12-08). Determine whether the two V1 exclusions are
feasible in Dart and implement them if so:

1. *Feasibility gate first* (shares Phase 4's benchmark harness):
   measure worst-case render throughput of the existing integer
   path (32 partials sustained, AOT binary) as a multiple of
   realtime. Float rendering is feasible if a prototype float wave
   generator sustains the same order of magnitude without
   per-sample allocation; 96 kHz OVERSAMPLED needs roughly 3× the
   native-rate throughput plus the accurate-LPF cost, so it is
   feasible only with comfortable headroom (target ≥4× realtime
   at the oversampled rate). Record the measured numbers here
   either way; a negative verdict ends the phase with the
   exclusions documented as permanent-for-now.
2. *Float (double) rendering*: port `LA32FloatMath` +
   `LA32FloatWaveGenerator`, the float `BReverbModel` path, and
   the float `Partial`/renderer branches; expose
   `RendererType.float` and a `Float32List` render entry on
   `Mt32Synth`. Dart computes in 64-bit doubles where upstream
   uses `float`, so gates are perceptual metrics vs the FFI oracle
   in float mode, not bit-exactness.
3. *Analog output modes*: port `Analog.cpp` filters (Coarse and
   Accurate LPFs) so COARSE (32 kHz), ACCURATE (48 kHz) and
   OVERSAMPLED (96 kHz) become selectable, replacing the current
   ArgumentError for non-digital modes.
4. *Arbitrary output rate*: port `SampleRateConverter` + the
   `srchelper` resamplers so `setStereoOutputSamplerate` accepts
   host rates (e.g. 44.1/48 kHz) with upstream conversion-quality
   levels. Note the app does not need this (it resamples
   externally); it serves tracker/library consumers.

Exit gates: oracle differential per new path (float mode and each
analog mode vs FFI munt configured identically, tolerances set
from the Phase 2 noise floor), throughput re-measured at each new
rate, existing integer/digital-only gates unchanged.

Phase 4.5 result note (implemented 2026-12-08): all four items
landed. Differential vs FFI munt (`test/oracle_float_analog_test.dart`,
single-note script): float/digital, int coarse, int accurate
(48 kHz) and int oversampled (96 kHz) each measured correlation
0.99975, rmsError ≈14.1 LSB — the same TVP-jitter-dominated
profile as the integer gate. Throughput re-measured with
`tool/bench_render.dart` (JIT, sustained polyphony): float
11.5× realtime, oversampled 96 kHz 16.7×, float+SRC-to-44.1 kHz
10.8×; LA32 partial production stays at 32 kHz internally, so the
analog/SRC stages add little cost. Integer/digital-only output
unchanged (full suite + int differential green).

Feasibility measurements (2026-12-08, `tool/bench_render.dart`,
20 s of sustained heavy polyphony, 31 partials active at end,
CM-32L): current integer path renders at **22.5× realtime under
JIT and 15.1× under AOT** (`dart compile exe`). OVERSAMPLED 96 kHz
needs ~3× the samples, projecting ≈5× realtime AOT before the
accurate-LPF cost — above the 4× target, so the gate passes.
Float rendering needs no extra headroom beyond the same order of
magnitude (Dart `double` is hardware binary64; the cost risks are
allocation and sample volume, not the arithmetic type). Verdict:
**feasible; implement all four items.**

**Phase 5 — Integrate into flutter_agigame; deprecate FFI.**
Kernel MT-32 session gains a backend choice (Dart synth default,
FFI selectable for A/B during soak); retarget SCI/MT-32 tests;
after soak, remove `mt32emu_ffi.dart` and `tool/build_mt32emu.sh`
(the `ffi` pub dependency stays — OS audio sinks use `dart:ffi`).

**Phase 6 — Extraction readiness.** Bare-directory build/test
verification, `dart pub publish --dry-run`, example programs per
package; GitHub split whenever directed.

## Validation plan

- Per package: `dart analyze` + `dart test` inside `packages/opl2`
  and `packages/mt32emu_dart`; app per AGENTS.md §3
  (`dart analyze`, `flutter test test/sci/` for SCI audio changes,
  full `flutter test` when shared audio plumbing moves). CI
  updated to run all of these.
- Behavior preservation: OPL move gated on existing byte-identical
  render tests; MT-32 gated on the Phase 2 differential harness +
  existing SCI corpus non-silence tests + manual FLAC A/B listening
  before FFI removal.
- No ROM or game bytes in any new test fixture; ROM-gated tests
  skip in CI exactly as today.

## Risks / open questions

- **Dart render throughput** for 32-partial LA synthesis is
  unproven — Phase 4 gate before any app-integration commitment.
- **Float-vs-double drift** in envelopes/filter may make some
  timbres measurably off-oracle; tolerances may need per-feature
  tuning.
- **LGPL §6 in an AOT app binary**: shipping the Dart port inside
  flutter_agigame requires the corresponding-source/relink
  provisions; the separate LGPL package is the mechanism.
- `TransferableTypedData` is transfer, not sharing: each PCM block
  is copied once at creation. A shared native ring buffer is out of
  scope for the pure-Dart packages.
- Open defaults: `opl2` license (BSD-3/MIT), package names
  (`mt32emu_dart`, `opl2`), arbitrary-rate/float MT-32 rendering
  excluded from V1 (scheduled as Phase 4.5).

## Sources

- Dart `TransferableTypedData` API:
  https://api.dart.dev/stable/latest/dart-isolate/TransferableTypedData-class.html
- Dart `Isolate` API:
  https://api.dart.dev/stable/latest/dart-isolate/Isolate-class.html
- munt mt32emu README:
  https://raw.githubusercontent.com/munt/munt/master/mt32emu/README.md
- mt32emu.h (LGPL-2.1-or-later header):
  https://raw.githubusercontent.com/munt/munt/master/mt32emu/src/mt32emu.h
