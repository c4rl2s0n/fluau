import 'package:fluau/debug.dart';
import 'package:fluau/fluau.dart';
import 'package:flutter/material.dart';
import 'package:luatest/debugger/debug_shell.dart';
import 'package:luatest/fluau/widget_serializers.g.dart';

/// Side-by-side plugin preview + example debugger for the `counter` plugin.
class DebuggerDemoPage extends StatefulWidget {
  const DebuggerDemoPage({super.key});

  @override
  State<DebuggerDemoPage> createState() => _DebuggerDemoPageState();
}

class _DebuggerDemoPageState extends State<DebuggerDemoPage> {
  static const _pluginId = 'counter';

  late final FluauDebugController _debug;
  late final PluginHostController _host;
  late final IdeHostDebugBinder _binder;
  bool _rustRenderBusy = false;

  @override
  void initState() {
    super.initState();
    _debug = FluauDebugController(pluginId: _pluginId);
    _host = PluginHostController(pluginId: _pluginId);
    _binder = IdeHostDebugBinder(host: _host, debug: _debug);
    WidgetsBinding.instance.addPostFrameCallback((_) => _boot());
  }

  Future<void> _boot() async {
    try {
      await _host.startRegistered();
      await _debug.loadSources();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to start plugin: $e')),
      );
    }
  }

  Future<void> _runRustRender() async {
    setState(() => _rustRenderBusy = true);
    try {
      if (!_debug.attached) {
        await _debug.attach();
      }
      final response = await _debug.runRenderAwaitDebug();
      if (!mounted) return;
      _host.applyResponse(response);
      if (_debug.paused) {
        // Still parked — stream already armed the UI; Future completes after continue.
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Rust render failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _rustRenderBusy = false);
    }
  }

  @override
  void dispose() {
    _binder.dispose();
    _host.dispose();
    _debug.dispose();
    try {
      LuaPluginBridge.instance.stopPlugin(_pluginId);
    } catch (_) {}
    super.dispose();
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

    return Scaffold(
      appBar: AppBar(
        title: const Text('Plugin debugger'),
        actions: [
          IconButton(
            tooltip: 'Run render (Rust)',
            onPressed: _rustRenderBusy ? null : _runRustRender,
            icon: _rustRenderBusy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.play_arrow),
          ),
          IconButton(
            tooltip: 'Restart plugin session',
            onPressed: () async {
              try {
                LuaPluginBridge.instance.stopPlugin(_pluginId);
              } catch (_) {}
              await _debug.detach().catchError((_) {});
              await _host.startRegistered();
              await _debug.loadSources();
            },
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: DebugShell(
        controller: _debug,
        preview: preview,
      ),
    );
  }
}
