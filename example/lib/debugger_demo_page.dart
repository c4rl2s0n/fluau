import 'package:flutter/material.dart';
import 'package:fluau/debug.dart';
import 'package:fluau/fluau.dart';
import 'package:luatest/fluau/widget_serializers.g.dart';

/// Side-by-side plugin preview + fluau debugger shell for the `counter` plugin.
class DebuggerDemoPage extends StatefulWidget {
  const DebuggerDemoPage({super.key});

  @override
  State<DebuggerDemoPage> createState() => _DebuggerDemoPageState();
}

class _DebuggerDemoPageState extends State<DebuggerDemoPage> {
  static const _pluginId = 'counter';

  late final FluauDebugController _debug;
  late final PluginHostController _host;
  final _lineController = TextEditingController(text: '20');
  String? _bpStatus;
  bool _wasPaused = false;

  @override
  void initState() {
    super.initState();
    _debug = FluauDebugController(pluginId: _pluginId);
    _host = PluginHostController(pluginId: _pluginId);
    _host.addListener(_onHostChanged);
    _debug.addListener(_onDebugChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _boot());
  }

  Future<void> _boot() async {
    try {
      await _host.startRegistered();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to start plugin: $e')),
      );
    }
  }

  void _onHostChanged() {
    final pause = _host.debugPauseJson;
    if (pause != null && pause != _debug.pauseJson) {
      _debug.applyPauseJson(pause);
    }
  }

  void _onDebugChanged() {
    // After continue/step finishes the paused round, refresh the preview.
    if (_wasPaused && !_debug.paused) {
      _host.onEvent({'type': 'bootstrap'});
    }
    _wasPaused = _debug.paused;
  }

  @override
  void dispose() {
    _host.removeListener(_onHostChanged);
    _debug.removeListener(_onDebugChanged);
    _host.dispose();
    _debug.dispose();
    _lineController.dispose();
    try {
      LuaPluginBridge.instance.stopPlugin(_pluginId);
    } catch (_) {}
    super.dispose();
  }

  Future<void> _setBreakpoint() async {
    final line = int.tryParse(_lineController.text.trim());
    if (line == null) {
      setState(() => _bpStatus = 'Enter a valid line number');
      return;
    }
    try {
      if (!_debug.attached) {
        await _debug.attach();
      }
      final placed = _debug.setBreakpoint('@$_pluginId', line);
      setState(() => _bpStatus = 'Breakpoint at line $placed');
    } catch (e) {
      setState(() => _bpStatus = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final preview = ListenableBuilder(
      listenable: _host,
      builder: (context, _) {
        return LuaPluginView(
          controller: _host,
          buildWidget: LuaWidgetRegistry.buildFromMap,
        );
      },
    );

    final bpPanel = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Breakpoint (counter main.lua — try line 20 for increment)',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              SizedBox(
                width: 72,
                child: TextField(
                  controller: _lineController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Line',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _setBreakpoint,
                child: const Text('Set BP'),
              ),
            ],
          ),
          if (_bpStatus != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(_bpStatus!, style: Theme.of(context).textTheme.bodySmall),
            ),
          const SizedBox(height: 4),
          Text(
            'Attach, set a breakpoint, then tap Increment in the preview.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('Plugin debugger'),
        actions: [
          IconButton(
            tooltip: 'Restart plugin session',
            onPressed: () async {
              try {
                LuaPluginBridge.instance.stopPlugin(_pluginId);
              } catch (_) {}
              await _debug.detach().catchError((_) {});
              await _host.startRegistered();
              setState(() => _bpStatus = null);
            },
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: FluauDebugShell(
        controller: _debug,
        preview: preview,
        breakpointPanel: bpPanel,
      ),
    );
  }
}
