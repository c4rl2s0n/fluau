import '../plugin_host.dart';
import 'debug_controller.dart';

/// Keeps [PluginHostController] pause JSON in sync with [FluauDebugController].
///
/// Attach once after creating host + debug; call [dispose] when tearing down.
class IdeHostDebugBinder {
  IdeHostDebugBinder({
    required this.host,
    required this.debug,
  }) {
    host.addListener(_onHost);
    debug.addListener(_onDebug);
  }

  final PluginHostController host;
  final FluauDebugController debug;

  bool _wasPaused = false;
  bool _disposed = false;

  void _onHost() {
    if (_disposed) return;
    final pause = host.debugPauseJson;
    if (pause != null && pause != debug.pauseJson) {
      debug.applyPauseJson(pause);
    }
  }

  void _onDebug() {
    if (_disposed) return;
    if (_wasPaused && !debug.paused) {
      final response = debug.finishedResponse;
      if (response != null) {
        host.applyResponse(response);
      }
    }
    _wasPaused = debug.paused;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    host.removeListener(_onHost);
    debug.removeListener(_onDebug);
  }
}
