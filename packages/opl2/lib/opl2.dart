/// Pure-Dart, clean-room YM3812 (OPL2) register-level emulation
/// core: mono at the native 49,716 Hz rate, plus register-write sink
/// adapters and debug snapshots.
///
/// All state is per-instance; use one [Opl2Chip] per isolate.
library;

export 'src/opl2_chip.dart';
export 'src/opl_debug_snapshot.dart';
export 'src/opl_register_sink.dart';
