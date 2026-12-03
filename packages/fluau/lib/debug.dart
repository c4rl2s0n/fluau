/// Optional fluau debugger controller.
///
/// Requires a host built with fluau Cargo feature `debug-runtime` and a
/// [`LuaPluginBridge`] that implements the debug_* / getPluginSources methods.
///
/// Debugger UI is host-owned (see the example app); this library only ships
/// the controller.
library;

export 'src/debug/debug_controller.dart';
export 'src/debug/host_debug_binder.dart';
