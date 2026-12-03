import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../bridge.dart';
import '../dto.dart';

/// Host-facing debugger controller for one plugin session.
class FluauDebugController extends ChangeNotifier {
  FluauDebugController({
    required this.pluginId,
    LuaPluginBridge? bridge,
  }) : _bridge = bridge ?? LuaPluginBridge.instance {
    _listenPauseEvents();
  }

  final String pluginId;
  final LuaPluginBridge _bridge;

  bool attached = false;
  bool paused = false;
  String? pauseJson;
  String? error;
  List<Map<String, dynamic>> frames = const [];
  List<Map<String, dynamic>> locals = const [];

  /// Cached registered sources: chunk name (`@id` / `@mod`) → text.
  Map<String, String> sources = const {};

  /// Breakpoints tracked on the Dart side for UI gutters: chunk → lines.
  final Map<String, Set<int>> breakpoints = {};

  /// Finished round from continue/step (apply via [PluginHostController.applyResponse]).
  PluginResponseDto? finishedResponse;

  StreamSubscription<String>? _pauseSub;

  void _listenPauseEvents() {
    try {
      _pauseSub = _bridge.debugPauseEvents().listen(
        _onPauseEvent,
        onError: (Object e) {
          error = e.toString();
          notifyListeners();
        },
      );
    } catch (_) {
      // Host without stream support — in-band pause still works.
    }
  }

  void _onPauseEvent(String raw) {
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      if (decoded['pluginId']?.toString() != pluginId) return;
      final pause = decoded['pause'];
      applyPauseJson(pause == null ? '{}' : jsonEncode(pause));
    } catch (e) {
      error = e.toString();
      notifyListeners();
    }
  }

  /// Load / refresh main + module source text from the registry.
  Future<void> loadSources() async {
    error = null;
    try {
      final raw = _bridge.getPluginSources(pluginId);
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final next = <String, String>{};
      final main = decoded['main']?.toString();
      if (main != null) {
        next['@$pluginId'] = main;
      }
      final modules = decoded['modules'];
      if (modules is Map) {
        for (final e in modules.entries) {
          next['@${e.key}'] = e.value.toString();
        }
      }
      sources = next;
      notifyListeners();
    } catch (e) {
      error = e.toString();
      notifyListeners();
      rethrow;
    }
  }

  Future<void> attach() async {
    error = null;
    try {
      _bridge.debugAttach(pluginId);
      attached = true;
      if (sources.isEmpty) {
        await loadSources();
      }
      notifyListeners();
    } catch (e) {
      error = e.toString();
      notifyListeners();
      rethrow;
    }
  }

  Future<void> detach() async {
    error = null;
    try {
      _bridge.debugDetach(pluginId);
      attached = false;
      paused = false;
      pauseJson = null;
      frames = const [];
      locals = const [];
      breakpoints.clear();
      finishedResponse = null;
      notifyListeners();
    } catch (e) {
      error = e.toString();
      notifyListeners();
      rethrow;
    }
  }

  /// Re-attach and restore breakpoints after the host recreates the Lua session.
  ///
  /// `stopPlugin` / `startRegistered` always run Rust `on_session_stop`, which
  /// detaches and clears chunks while Dart may still show [attached] == true.
  Future<void> rebindAfterSessionRestart() async {
    final shouldAttach = attached;
    final saved = {
      for (final e in breakpoints.entries) e.key: Set<int>.from(e.value),
    };
    attached = false;
    paused = false;
    pauseJson = null;
    frames = const [];
    locals = const [];
    finishedResponse = null;
    breakpoints.clear();
    notifyListeners();
    if (!shouldAttach) return;
    await attach();
    for (final e in saved.entries) {
      for (final line in e.value) {
        try {
          setBreakpoint(e.key, line);
        } catch (_) {}
      }
    }
  }

  int setBreakpoint(String source, int line) {
    final placed = _bridge.debugSetBreakpoint(pluginId, source, line);
    breakpoints.putIfAbsent(source, () => <int>{}).add(placed);
    notifyListeners();
    return placed;
  }

  void clearBreakpoint(String source, int line) {
    _bridge.debugClearBreakpoint(pluginId, source, line);
    breakpoints[source]?.remove(line);
    notifyListeners();
  }

  bool hasBreakpoint(String source, int line) {
    return breakpoints[source]?.contains(line) ?? false;
  }

  /// Apply a pause payload from [PluginResponseDto.debugPauseJson] or the pause stream.
  void applyPauseJson(String? json) {
    finishedResponse = null;
    pauseJson = json;
    paused = json != null && json.trim().isNotEmpty;
    if (!paused) {
      frames = const [];
      locals = const [];
      notifyListeners();
      return;
    }
    try {
      final decoded = jsonDecode(json!) as Map<String, dynamic>;
      final rawFrames = decoded['frames'];
      if (rawFrames is List) {
        frames = rawFrames.whereType<Map>().map((e) {
          return Map<String, dynamic>.from(e);
        }).toList();
      } else {
        frames = const [];
      }
      if (frames.isNotEmpty) {
        final frameLocals = frames.first['locals'];
        if (frameLocals is List) {
          locals = frameLocals.whereType<Map>().map((e) {
            return Map<String, dynamic>.from(e);
          }).toList();
        }
      }
    } catch (_) {
      frames = const [];
      locals = const [];
    }
    notifyListeners();
  }

  Future<void> refreshStack() async {
    final raw = _bridge.debugStack(pluginId);
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      frames = decoded.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      notifyListeners();
    }
  }

  Future<void> loadLocals(int frame) async {
    final raw = _bridge.debugLocals(pluginId, frame);
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      locals = decoded.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      notifyListeners();
    }
  }

  Future<String> continueExecution() async {
    final raw = await _bridge.debugContinue(pluginId);
    _applyContinueResult(raw);
    return raw;
  }

  Future<String> stepInto() async {
    final raw = await _bridge.debugStepInto(pluginId);
    _applyContinueResult(raw);
    return raw;
  }

  Future<String> stepOver() async {
    final raw = await _bridge.debugStepOver(pluginId);
    _applyContinueResult(raw);
    return raw;
  }

  Future<String> stepOut() async {
    final raw = await _bridge.debugStepOut(pluginId);
    _applyContinueResult(raw);
    return raw;
  }

  /// Rust-first render that waits through pauses; returns the finished round.
  Future<PluginResponseDto> runRenderAwaitDebug() {
    return _bridge.renderPluginAwaitDebug(pluginId);
  }

  void _applyContinueResult(String raw) {
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final status = decoded['status']?.toString();
      if (status == 'paused') {
        finishedResponse = null;
        final pause = decoded['pause'];
        applyPauseJson(pause == null ? '{}' : jsonEncode(pause));
      } else {
        final response = decoded['response'];
        if (response is Map) {
          final map = Map<String, dynamic>.from(response);
          finishedResponse = PluginResponseDto(
            widgetJson: map['widgetJson']?.toString() ?? '',
            provideResults: (map['provideResults'] is List)
                ? (map['provideResults'] as List)
                    .map((e) => e.toString())
                    .toList()
                : const [],
          );
        } else {
          finishedResponse = null;
        }
        paused = false;
        pauseJson = null;
        frames = const [];
        locals = const [];
        notifyListeners();
      }
    } catch (e) {
      error = e.toString();
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _pauseSub?.cancel();
    _pauseSub = null;
    super.dispose();
  }
}
