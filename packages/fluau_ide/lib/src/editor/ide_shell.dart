import 'package:fluau/debug.dart';
import 'package:flutter/material.dart';

import '../document_store.dart';
import '../workspace_facade.dart';
import 'debug_panel.dart';
import 'luau_editor.dart';

/// File list + [LuauEditor] + Run, with optional debugger controller.
class IdeShell extends StatefulWidget {
  const IdeShell({
    super.key,
    required this.workspace,
    this.debug,
    this.preview,
    this.onRun,
  });

  final WorkspaceFacade workspace;
  final FluauDebugController? debug;
  final Widget? preview;
  final Future<void> Function()? onRun;

  @override
  State<IdeShell> createState() => _IdeShellState();
}

class _IdeShellState extends State<IdeShell> {
  String? _openUri;
  bool _running = false;

  @override
  void initState() {
    super.initState();
    widget.workspace.addListener(_onWorkspace);
    widget.debug?.addListener(_onDebug);
    _selectFirst();
  }

  @override
  void didUpdateWidget(covariant IdeShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.workspace != widget.workspace) {
      oldWidget.workspace.removeListener(_onWorkspace);
      widget.workspace.addListener(_onWorkspace);
      _selectFirst();
    }
    if (oldWidget.debug != widget.debug) {
      oldWidget.debug?.removeListener(_onDebug);
      widget.debug?.addListener(_onDebug);
    }
  }

  @override
  void dispose() {
    widget.workspace.removeListener(_onWorkspace);
    widget.debug?.removeListener(_onDebug);
    super.dispose();
  }

  void _onWorkspace() {
    if (!mounted) return;
    setState(() {
      if (_openUri == null || widget.workspace.documents[_openUri!] == null) {
        _selectFirst();
      }
    });
  }

  void _onDebug() {
    if (mounted) setState(() {});
  }

  void _selectFirst() {
    final docs = widget.workspace.documents.documents
        .where((d) => !d.path.startsWith('_types/'))
        .toList();
    _openUri = docs.isEmpty ? null : docs.first.uri;
  }

  IdeDocument? get _open {
    final uri = _openUri;
    if (uri == null) return null;
    return widget.workspace.documents[uri];
  }

  Set<int> _breakpointsFor(IdeDocument doc) {
    final debug = widget.debug;
    if (debug == null) return {};
    final chunk = doc.path == (widget.workspace.manifest?.main ?? 'main.lua')
        ? '@${widget.workspace.pluginId}'
        : '@${doc.path.split('/').last.replaceAll('.lua', '')}';
    return Set<int>.from(debug.breakpoints[chunk] ?? const {});
  }

  int? _pcLine(IdeDocument doc) {
    final debug = widget.debug;
    if (debug == null || !debug.paused || debug.frames.isEmpty) return null;
    final frame = debug.frames.first;
    final source = frame['source']?.toString() ?? '';
    final expected = doc.path == (widget.workspace.manifest?.main ?? 'main.lua')
        ? '@${widget.workspace.pluginId}'
        : '@${doc.path.split('/').last.replaceAll('.lua', '')}';
    if (source != expected) return null;
    final line = frame['line'];
    if (line is int) return line;
    return int.tryParse('$line');
  }

  Future<void> _toggleBp(IdeDocument doc, int line) async {
    final debug = widget.debug;
    if (debug == null) return;
    if (!debug.attached) await debug.attach();
    final chunk = doc.path == (widget.workspace.manifest?.main ?? 'main.lua')
        ? '@${widget.workspace.pluginId}'
        : '@${doc.path.split('/').last.replaceAll('.lua', '')}';
    if (debug.hasBreakpoint(chunk, line)) {
      debug.clearBreakpoint(chunk, line);
    } else {
      debug.setBreakpoint(chunk, line);
    }
    setState(() {});
  }

  Future<void> _run() async {
    setState(() => _running = true);
    try {
      if (widget.onRun != null) {
        await widget.onRun!();
      } else {
        await widget.workspace.run();
        await widget.debug?.loadSources();
        await widget.debug?.rebindAfterSessionRestart();
        // Hosts that pass [onRun] should re-fire bootstrap after rebind so
        // restored breakpoints can pause; default path only rebinds attach.
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Run failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final docs = widget.workspace.documents.documents
        .where((d) => !d.path.startsWith('_types/'))
        .toList();
    final open = _open;
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final debug = widget.debug;

    final editorPane = Column(
      children: [
        Material(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: SizedBox(
            height: 48,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Row(
                      children: [
                        for (final d in docs)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: ChoiceChip(
                              visualDensity: VisualDensity.compact,
                              label: Text(d.path + (d.dirty ? ' *' : '')),
                              selected: d.uri == _openUri,
                              onSelected: (_) =>
                                  setState(() => _openUri = d.uri),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                TextButton.icon(
                  key: const ValueKey('ide_run'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: _running ? null : _run,
                  icon: _running
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.play_arrow, size: 18),
                  label: const Text('Run'),
                ),
                if (debug != null) ...[
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: debug.attached ? 'Detach' : 'Attach',
                    onPressed: () async {
                      if (debug.attached) {
                        await debug.detach();
                      } else {
                        await debug.attach();
                      }
                      setState(() {});
                    },
                    icon: Icon(
                      debug.attached ? Icons.link_off : Icons.bug_report,
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Continue',
                    onPressed: debug.paused
                        ? () => debug.continueExecution()
                        : null,
                    icon: const Icon(Icons.play_circle_outline),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Step into',
                    onPressed:
                        debug.paused ? () => debug.stepInto() : null,
                    icon: const Icon(Icons.keyboard_arrow_down),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Step over',
                    onPressed:
                        debug.paused ? () => debug.stepOver() : null,
                    icon: const Icon(Icons.keyboard_arrow_right),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Step out',
                    onPressed:
                        debug.paused ? () => debug.stepOut() : null,
                    icon: const Icon(Icons.keyboard_arrow_up),
                  ),
                ],
              ],
            ),
          ),
        ),
        Expanded(
          child: open == null
              ? const Center(child: Text('No file open'))
              : LuauEditor(
                  document: open,
                  language: widget.workspace.language,
                  breakpoints: _breakpointsFor(open),
                  pcLine: _pcLine(open),
                  onBreakpointToggle: (line) => _toggleBp(open, line),
                  onChanged: () async {
                    await widget.workspace.onDocumentEdited(open);
                    setState(() {});
                  },
                ),
        ),
      ],
    );

    final mainRow = (!wide || widget.preview == null)
        ? editorPane
        : Row(
            children: [
              Expanded(flex: 3, child: editorPane),
              const VerticalDivider(width: 1),
              Expanded(flex: 2, child: widget.preview!),
            ],
          );

    // Same Column shape whenever debug is wired; only the strip height changes
    // so pause/unpause does not remount the editor tree.
    if (debug == null) {
      return mainRow;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: mainRow),
        AnimatedSize(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeInOut,
          alignment: Alignment.topCenter,
          child: SizedBox(
            height: debug.paused ? 180 : 0,
            child: debug.paused
                ? IdeDebugPanel(controller: debug)
                : const SizedBox.shrink(),
          ),
        ),
      ],
    );
  }
}
