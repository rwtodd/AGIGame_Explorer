# opl2

Pure-Dart, clean-room Yamaha YM3812 (OPL2 / AdLib) register-level
emulation core, implemented from the documented YM3812 register map
and synthesis model. No third-party emulator source was copied.

- Mono output at the native 49,716 Hz rate (`kOpl2SampleRate`).
- Register interface: `writeRegister` / `readRegister` / `reset`.
- Rendering: `generate(Int16List output, int frameCount)` — no
  allocation in steady state; all state is per-instance, so
  instances are independent and safe to use one-per-isolate.
- Depends only on `dart:math` and `dart:typed_data`: no Flutter, no
  `dart:io`. Runs on any Dart platform, in any isolate.

Fidelity goal is musical/register-level, not bit identity;
approximations are documented in the source near each table.

Extracted from the flutter_agigame project; see
`doc/mt32_opl_dart_libraries_plan.md` there for the packaging plan.
