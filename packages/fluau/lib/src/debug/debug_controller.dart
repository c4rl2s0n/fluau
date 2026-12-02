import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../bridge.dart';

/// Host-facing debugger controller for one plugin session.
class FluauDebugController extends ChangeNotifier {
  FluauDebugController({
    required this.pluginId,
    LuaPluginBridge? bridge,
  }) : _bridge = bridge ?? LuaPluginBridge.instance;

  final String pluginId;
  final LuaPluginBridge _bridge;

  bool attached = false;
  bool paused = false;
  String? pauseJson;
  String? error;
  List<Map<String, dynamic>> frames = const [];
  List<Map<String, dynamic>> locals = const [];

  Future<void> attach() async {
    error = null;
    try {
      _bridge.debugAttach(pluginId);
      attached = true;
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
      notifyListeners();
    } catch (e) {
      error = e.toString();
      notifyListeners();
      rethrow;
    }
  }

  int setBreakpoint(String source, int line) {
    return _bridge.debugSetBreakpoint(pluginId, source, line);
  }

  void clearBreakpoint(String source, int line) {
    _bridge.debugClearBreakpoint(pluginId, source, line);
  }

  /// Apply a pause payload from [PluginResponseDto.debugPauseJson] or continue/step.
  void applyPauseJson(String? json) {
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

  void _applyContinueResult(String raw) {
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final status = decoded['status']?.toString();
      if (status == 'paused') {
        final pause = decoded['pause'];
        applyPauseJson(pause == null ? '{}' : jsonEncode(pause));
      } else {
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
}
