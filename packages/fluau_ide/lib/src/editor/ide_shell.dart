import 'package:fluau/debug.dart';
import 'package:flutter/material.dart';

import '../document_store.dart';
import '../workspace_facade.dart';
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

    final editorPane = Column(
      children: [
        Material(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final d in docs)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: ChoiceChip(
                            label: Text(d.path + (d.dirty ? ' *' : '')),
                            selected: d.uri == _openUri,
                            onSelected: (_) => setState(() => _openUri = d.uri),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              TextButton.icon(
                key: const ValueKey('ide_run'),
                onPressed: _running ? null : _run,
                icon: _running
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.play_arrow),
                label: const Text('Run'),
              ),
              if (widget.debug != null) ...[
                IconButton(
                  tooltip: widget.debug!.attached ? 'Detach' : 'Attach',
                  onPressed: () async {
                    if (widget.debug!.attached) {
                      await widget.debug!.detach();
                    } else {
                      await widget.debug!.attach();
                    }
                    setState(() {});
                  },
                  icon: Icon(
                    widget.debug!.attached
                        ? Icons.link_off
                        : Icons.bug_report,
                  ),
                ),
                IconButton(
                  tooltip: 'Continue',
                  onPressed: widget.debug!.paused
                      ? () => widget.debug!.continueExecution()
                      : null,
                  icon: const Icon(Icons.play_circle_outline),
                ),
                IconButton(
                  tooltip: 'Step',
                  onPressed: widget.debug!.paused
                      ? () => widget.debug!.stepInto()
                      : null,
                  icon: const Icon(Icons.keyboard_arrow_down),
                ),
              ],
            ],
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

    if (!wide || widget.preview == null) {
      return editorPane;
    }

    return Row(
      children: [
        Expanded(flex: 3, child: editorPane),
        const VerticalDivider(width: 1),
        Expanded(flex: 2, child: widget.preview!),
      ],
    );
  }
}
