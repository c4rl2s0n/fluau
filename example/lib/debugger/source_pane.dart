import 'package:fluau/debug.dart';
import 'package:flutter/material.dart';

/// Flat file list + line-oriented source view for the example debugger.
class DebugSourcePane extends StatefulWidget {
  const DebugSourcePane({
    super.key,
    required this.controller,
    this.selectedFrameLevel,
  });

  final FluauDebugController controller;

  /// When set, open the matching chunk and highlight that frame's line.
  final int? selectedFrameLevel;

  @override
  State<DebugSourcePane> createState() => _DebugSourcePaneState();
}

class _DebugSourcePaneState extends State<DebugSourcePane> {
  String? _openChunk;
  final _scrollController = ScrollController();
  static const _lineExtent = 22.0;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onController);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncFromPause());
  }

  @override
  void didUpdateWidget(covariant DebugSourcePane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onController);
      widget.controller.addListener(_onController);
    }
    if (oldWidget.selectedFrameLevel != widget.selectedFrameLevel ||
        oldWidget.controller.frames != widget.controller.frames) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncFromPause());
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onController);
    _scrollController.dispose();
    super.dispose();
  }

  void _onController() {
    if (!mounted) return;
    setState(() {});
    _syncFromPause();
  }

  Map<String, dynamic>? _frameForSelection() {
    final frames = widget.controller.frames;
    if (frames.isEmpty) return null;
    final level = widget.selectedFrameLevel;
    if (level != null) {
      for (final f in frames) {
        final l = f['level'] is int
            ? f['level'] as int
            : int.tryParse('${f['level']}');
        if (l == level) return f;
      }
    }
    return frames.first;
  }

  void _syncFromPause() {
    final frame = _frameForSelection();
    if (frame == null) return;
    final source = frame['source']?.toString();
    if (source == null || source.isEmpty) return;
    final line = frame['line'] is int
        ? frame['line'] as int
        : int.tryParse('${frame['line']}') ?? 0;
    if (_openChunk != source) {
      setState(() => _openChunk = source);
    }
    if (line > 0 && _scrollController.hasClients) {
      final offset = ((line - 1) * _lineExtent).clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      _scrollController.jumpTo(offset);
    }
  }

  String _labelForChunk(String chunk) {
    if (chunk == '@${widget.controller.pluginId}') return 'main.lua';
    if (chunk.startsWith('@')) return '${chunk.substring(1)}.lua';
    return chunk;
  }

  List<MapEntry<String, String>> _fileEntries() {
    final entries = widget.controller.sources.entries.toList()
      ..sort((a, b) {
        final main = '@${widget.controller.pluginId}';
        if (a.key == main) return -1;
        if (b.key == main) return 1;
        return a.key.compareTo(b.key);
      });
    return entries;
  }

  Future<void> _toggleBreakpoint(String chunk, int line) async {
    final c = widget.controller;
    try {
      if (!c.attached) {
        await c.attach();
      }
      if (c.hasBreakpoint(chunk, line)) {
        c.clearBreakpoint(chunk, line);
      } else {
        c.setBreakpoint(chunk, line);
      }
    } catch (e) {
      // Surface via controller.error
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final entries = _fileEntries();
    final open = _openChunk ??
        (entries.isEmpty ? null : entries.first.key);
    final text = open == null ? null : widget.controller.sources[open];
    final lines = text?.split('\n') ?? const <String>[];
    final frame = _frameForSelection();
    final pcChunk = frame?['source']?.toString();
    final pcLine = frame == null
        ? null
        : (frame['line'] is int
            ? frame['line'] as int
            : int.tryParse('${frame['line']}'));

    if (entries.isEmpty) {
      return Center(
        child: TextButton(
          onPressed: () => widget.controller.loadSources(),
          child: const Text('Load sources'),
        ),
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 140,
          child: ListView(
            children: [
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(
                  'Files',
                  style: theme.textTheme.labelLarge,
                ),
              ),
              for (final e in entries)
                ListTile(
                  dense: true,
                  selected: e.key == open,
                  title: Text(_labelForChunk(e.key), maxLines: 1),
                  onTap: () => setState(() => _openChunk = e.key),
                ),
            ],
          ),
        ),
        const VerticalDivider(width: 1),
        Expanded(
          child: open == null
              ? const Center(child: Text('Select a file'))
              : ListView.builder(
                  controller: _scrollController,
                  itemExtent: _lineExtent,
                  itemCount: lines.length,
                  itemBuilder: (context, index) {
                    final lineNo = index + 1;
                    final isPc =
                        open == pcChunk && pcLine != null && pcLine == lineNo;
                    final hasBp =
                        widget.controller.hasBreakpoint(open, lineNo);
                    return Material(
                      color: isPc
                          ? theme.colorScheme.primaryContainer
                              .withValues(alpha: 0.55)
                          : null,
                      child: InkWell(
                        onTap: () => _toggleBreakpoint(open, lineNo),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 16,
                              child: Center(
                                child: isPc
                                    ? Icon(
                                        Icons.chevron_right,
                                        size: 14,
                                        color: theme.colorScheme.primary,
                                      )
                                    : null,
                              ),
                            ),
                            SizedBox(
                              width: 28,
                              child: Center(
                                child: Icon(
                                  hasBp
                                      ? Icons.circle
                                      : Icons.circle_outlined,
                                  size: 10,
                                  color: hasBp
                                      ? theme.colorScheme.error
                                      : theme.disabledColor,
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 40,
                              child: Text(
                                '$lineNo',
                                textAlign: TextAlign.right,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontFamily: 'monospace',
                                  color: theme.hintColor,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                lines[index],
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontFamily: 'monospace',
                                  fontWeight: isPc
                                      ? FontWeight.w600
                                      : FontWeight.normal,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
