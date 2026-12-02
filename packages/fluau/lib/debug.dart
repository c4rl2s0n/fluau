/// Optional fluau debugger UI building blocks.
///
/// Requires a host built with fluau Cargo feature `debug-runtime` and a
/// [`LuaPluginBridge`] that implements the debug_* methods.
library;

export 'src/debug/debug_controller.dart';
export 'src/debug/debug_shell.dart';
export 'src/debug/locals_view.dart';
export 'src/debug/stack_view.dart';
