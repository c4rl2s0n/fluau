import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:re_editor/re_editor.dart';
import 'package:re_highlight/languages/lua.dart';
import 'package:re_highlight/styles/atom-one-light.dart';

import '../document_store.dart';
import '../language_service.dart';

/// Editable Luau buffer backed by [IdeDocument] + optional [LanguageService].
class LuauEditor extends StatefulWidget {
  const LuauEditor({
    super.key,
    required this.document,
    this.language,
    this.breakpoints = const {},
    this.pcLine,
    this.onBreakpointToggle,
    this.onChanged,
  });

  final IdeDocument document;
  final LanguageService? language;
  final Set<int> breakpoints;
  final int? pcLine;
  final void Function(int line)? onBreakpointToggle;
  final VoidCallback? onChanged;

  @override
  State<LuauEditor> createState() => _LuauEditorState();
}

class _LuauEditorState extends State<LuauEditor> {
  late final CodeLineEditingController _controller;
  List<CodePrompt> _lspPrompts = const [];
  int? _appliedPcLine;

  @override
  void initState() {
    super.initState();
    _controller = CodeLineEditingController.fromText(widget.document.text);
    _controller.addListener(_onEdit);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncPcSelection());
  }

  @override
  void didUpdateWidget(covariant LuauEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.document.uri != widget.document.uri) {
      _controller.removeListener(_onEdit);
      _controller.text = widget.document.text;
      _controller.addListener(_onEdit);
      _appliedPcLine = null;
    } else if (!widget.document.dirty &&
        _controller.text != widget.document.text) {
      _controller.text = widget.document.text;
    }
    if (oldWidget.pcLine != widget.pcLine) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncPcSelection());
    }
  }

  void _syncPcSelection() {
    if (!mounted) return;
    final pc = widget.pcLine;
    if (pc == null) {
      if (_appliedPcLine != null) {
        _appliedPcLine = null;
        // Collapse in place — never jump the caret to line 0 (unpause flash).
        final sel = _controller.selection;
        _controller.selection = CodeLineSelection.collapsed(
          index: sel.baseIndex,
          offset: sel.baseOffset,
        );
      }
      return;
    }
    final index = pc - 1;
    if (index < 0 || index >= _controller.codeLines.length) return;
    if (_appliedPcLine == pc) return;
    _appliedPcLine = pc;
    final lineLen = _controller.codeLines[index].text.length;
    _controller.selection = CodeLineSelection(
      baseIndex: index,
      baseOffset: 0,
      extentIndex: index,
      extentOffset: lineLen,
    );
  }

  void _onEdit() {
    if (_controller.text == widget.document.text) return;
    widget.document.replaceAll(_controller.text);
    widget.onChanged?.call();
    _refreshLspPrompts();
  }

  Future<void> _refreshLspPrompts() async {
    final lang = widget.language;
    if (lang == null || !lang.isAvailable) return;
    final sel = _controller.selection;
    final items = await lang.complete(
      uri: widget.document.uri,
      line: sel.baseIndex,
      character: sel.baseOffset,
    );
    if (!mounted) return;
    setState(() {
      _lspPrompts = [
        for (final i in items)
          CodeFieldPrompt(
            word: i.insertText ?? i.label,
            type: i.detail ?? i.kind ?? 'symbol',
          ),
      ];
    });
  }

  @override
  void dispose() {
    _controller.removeListener(_onEdit);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pcColor = Theme.of(context)
        .colorScheme
        .primaryContainer
        .withValues(alpha: 0.55);

    return CodeAutocomplete(
      viewBuilder: (context, notifier, onSelected) {
        return PreferredSize(
          preferredSize: const Size(320, 200),
          child: _DefaultAutocompleteView(
            notifier: notifier,
            onSelected: onSelected,
          ),
        );
      },
      promptsBuilder: DefaultCodeAutocompletePromptsBuilder(
        language: langLua,
        directPrompts: _lspPrompts,
      ),
      child: CodeEditor(
        controller: _controller,
        wordWrap: false,
        style: CodeEditorStyle(
          fontSize: 13,
          fontFamily: 'monospace',
          selectionColor: widget.pcLine != null ? pcColor : null,
          codeTheme: CodeHighlightTheme(
            languages: {
              'lua': CodeHighlightThemeMode(mode: langLua),
            },
            theme: atomOneLightTheme,
          ),
        ),
        indicatorBuilder:
            (context, editingController, chunkController, notifier) {
          return Row(
            children: [
              _BreakpointGutter(
                controller: editingController,
                notifier: notifier,
                breakpoints: widget.breakpoints,
                pcLine: widget.pcLine,
                onToggle: widget.onBreakpointToggle,
              ),
              DefaultCodeLineNumber(
                controller: editingController,
                notifier: notifier,
              ),
              DefaultCodeChunkIndicator(
                width: 12,
                controller: chunkController,
                notifier: notifier,
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Paint-based BP/PC gutter (same sizing model as [DefaultCodeLineNumber]).
class _BreakpointGutter extends StatefulWidget {
  const _BreakpointGutter({
    required this.controller,
    required this.notifier,
    required this.breakpoints,
    this.pcLine,
    this.onToggle,
  });

  final CodeLineEditingController controller;
  final CodeIndicatorValueNotifier notifier;
  final Set<int> breakpoints;
  final int? pcLine;
  final void Function(int line)? onToggle;

  @override
  State<_BreakpointGutter> createState() => _BreakpointGutterState();
}

class _BreakpointGutterState extends State<_BreakpointGutter> {
  bool _frameScheduled = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_scheduleRepaint);
    widget.notifier.addListener(_scheduleRepaint);
  }

  @override
  void didUpdateWidget(covariant _BreakpointGutter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_scheduleRepaint);
      widget.controller.addListener(_scheduleRepaint);
    }
    if (oldWidget.notifier != widget.notifier) {
      oldWidget.notifier.removeListener(_scheduleRepaint);
      widget.notifier.addListener(_scheduleRepaint);
    }
    if (oldWidget.breakpoints != widget.breakpoints ||
        oldWidget.pcLine != widget.pcLine) {
      _scheduleRepaint();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_scheduleRepaint);
    widget.notifier.removeListener(_scheduleRepaint);
    super.dispose();
  }

  void _scheduleRepaint() {
    if (_frameScheduled) return;
    _frameScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _frameScheduled = false;
      if (mounted) setState(() {});
    });
  }

  int? _lineAt(Offset local) {
    final paragraphs = widget.notifier.value?.paragraphs ?? const [];
    for (final para in paragraphs) {
      if (local.dy >= para.top && local.dy < para.bottom) {
        return para.index + 1;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      width: 20,
      child: LayoutBuilder(
        builder: (context, constraints) {
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: widget.onToggle == null
                ? null
                : (details) {
                    final line = _lineAt(details.localPosition);
                    if (line != null) widget.onToggle!(line);
                  },
            child: CustomPaint(
              size: Size(
                20,
                constraints.maxHeight.isFinite
                    ? constraints.maxHeight
                    : 0,
              ),
              painter: _BreakpointGutterPainter(
                paragraphs: widget.notifier.value?.paragraphs ?? const [],
                breakpoints: widget.breakpoints,
                pcLine: widget.pcLine,
                pcColor: theme.colorScheme.primary,
                bpColor: theme.colorScheme.error,
                idleColor: theme.disabledColor,
              ),
            ),
          );
        },
      ),
    );
  }
}

class _BreakpointGutterPainter extends CustomPainter {
  _BreakpointGutterPainter({
    required this.paragraphs,
    required this.breakpoints,
    required this.pcLine,
    required this.pcColor,
    required this.bpColor,
    required this.idleColor,
  });

  final List<CodeLineRenderParagraph> paragraphs;
  final Set<int> breakpoints;
  final int? pcLine;
  final Color pcColor;
  final Color bpColor;
  final Color idleColor;

  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()..style = PaintingStyle.fill;
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;

    for (final para in paragraphs) {
      final line = para.index + 1;
      final cy = para.top + para.preferredLineHeight / 2;
      final cx = size.width / 2;
      if (pcLine == line) {
        // Chevron pointing right.
        final path = Path()
          ..moveTo(cx - 3, cy - 5)
          ..lineTo(cx + 4, cy)
          ..lineTo(cx - 3, cy + 5)
          ..close();
        fill.color = pcColor;
        canvas.drawPath(path, fill);
      } else if (breakpoints.contains(line)) {
        fill.color = bpColor;
        canvas.drawCircle(Offset(cx, cy), 4, fill);
      } else {
        stroke.color = idleColor;
        canvas.drawCircle(Offset(cx, cy), 3.5, stroke);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _BreakpointGutterPainter oldDelegate) {
    return oldDelegate.paragraphs != paragraphs ||
        oldDelegate.breakpoints != breakpoints ||
        oldDelegate.pcLine != pcLine ||
        oldDelegate.pcColor != pcColor ||
        oldDelegate.bpColor != bpColor ||
        oldDelegate.idleColor != idleColor;
  }
}

class _DefaultAutocompleteView extends StatelessWidget {
  const _DefaultAutocompleteView({
    required this.notifier,
    required this.onSelected,
  });

  final ValueNotifier<CodeAutocompleteEditingValue?> notifier;
  final ValueChanged<CodeAutocompleteResult> onSelected;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<CodeAutocompleteEditingValue?>(
      valueListenable: notifier,
      builder: (context, value, _) {
        final prompts = value?.prompts ?? const [];
        if (prompts.isEmpty) return const SizedBox.shrink();
        return Material(
          elevation: 4,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 200, maxWidth: 320),
            child: ListView.builder(
              padding: EdgeInsets.zero,
              shrinkWrap: true,
              itemCount: prompts.length,
              itemBuilder: (context, i) {
                final prompt = prompts[i];
                return ListTile(
                  dense: true,
                  title: Text(prompt.word),
                  onTap: () => onSelected(prompt.autocomplete),
                );
              },
            ),
          ),
        );
      },
    );
  }
}
