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

  /// Called after the buffer text is written to [document]; awaited before LSP
  /// complete so Analysis sees the latest source (e.g. after typing `.`).
  final Future<void> Function()? onChanged;

  @override
  State<LuauEditor> createState() => _LuauEditorState();
}

class _LuauEditorState extends State<LuauEditor> {
  late final CodeLineEditingController _controller;
  final _LspPromptHolder _lspPrompts = _LspPromptHolder();
  List<IdeDiagnostic> _diags = const [];
  int? _appliedPcLine;
  int _editGen = 0;

  @override
  void initState() {
    super.initState();
    _controller = CodeLineEditingController(
      codeLines: CodeLines.fromText(widget.document.text),
      spanBuilder: _diagSpanBuilder,
    );
    _controller.addListener(_onEdit);
    widget.language?.addListener(_onLanguageChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncPcSelection();
      _pullDiagnostics();
    });
  }

  @override
  void didUpdateWidget(covariant LuauEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.language != widget.language) {
      oldWidget.language?.removeListener(_onLanguageChanged);
      widget.language?.addListener(_onLanguageChanged);
      _pullDiagnostics();
    }
    if (oldWidget.document.uri != widget.document.uri) {
      _controller.removeListener(_onEdit);
      _controller.text = widget.document.text;
      _controller.addListener(_onEdit);
      _appliedPcLine = null;
      _diags = const [];
      _pullDiagnostics();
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
    final gen = ++_editGen;
    () async {
      final onChanged = widget.onChanged;
      if (onChanged != null) {
        await onChanged();
      }
      if (!mounted || gen != _editGen) return;
      await _refreshLspPrompts();
    }();
  }

  Future<void> _refreshLspPrompts() async {
    final lang = widget.language;
    if (lang == null || !lang.isAvailable) return;
    final sel = _controller.selection;
    // Ensure Analysis has this buffer even if onChanged was a no-op.
    await lang.changeDocument(
      uri: widget.document.uri,
      version: widget.document.version,
      text: widget.document.text,
    );
    if (!mounted) return;
    await _pullDiagnostics();
    final items = await lang.complete(
      uri: widget.document.uri,
      line: sel.baseIndex,
      character: sel.baseOffset,
    );
    if (!mounted) return;
    _lspPrompts.update([
      for (final i in items)
        CodeFieldPrompt(
          word: i.insertText ?? i.label,
          type: i.detail ?? i.kind ?? 'symbol',
        ),
    ]);
  }

  void _onLanguageChanged() {
    _pullDiagnostics();
  }

  Future<void> _pullDiagnostics() async {
    final lang = widget.language;
    if (lang == null || !lang.isAvailable) {
      if (_diags.isNotEmpty && mounted) setState(() => _diags = const []);
      return;
    }
    final next = await lang.diagnostics(widget.document.uri);
    if (!mounted) return;
    if (!_sameDiags(_diags, next)) {
      setState(() => _diags = next);
    }
  }

  TextSpan _diagSpanBuilder({
    required BuildContext context,
    required int index,
    required CodeLine codeLine,
    required TextSpan textSpan,
    required TextStyle style,
  }) {
    final lineDiags = [
      for (final d in _diags)
        if (d.line == index) d,
    ];
    if (lineDiags.isEmpty) return textSpan;

    final len = codeLine.text.length;
    final covered = List<bool>.filled(len, false);
    var any = false;
    for (final d in lineDiags) {
      final start = d.character.clamp(0, len);
      var end = (d.endLine == null || d.endLine == index)
          ? (d.endCharacter ?? start + 1)
          : len;
      end = end.clamp(start, len);
      if (end == start && start < len) end = start + 1;
      for (var i = start; i < end; i++) {
        covered[i] = true;
        any = true;
      }
    }
    if (!any && len > 0) {
      for (var i = 0; i < len; i++) {
        covered[i] = true;
      }
    } else if (!any) {
      return textSpan;
    }

    final errColor = Theme.of(context).colorScheme.error;
    return _applyUnderline(textSpan, covered, 0, errColor).span;
  }

  void _jumpToDiagnostic(IdeDiagnostic d) {
    final index = d.line;
    if (index < 0 || index >= _controller.codeLines.length) return;
    final lineLen = _controller.codeLines[index].text.length;
    final offset = d.character.clamp(0, lineLen);
    _controller.selection = CodeLineSelection.collapsed(
      index: index,
      offset: offset,
    );
  }

  Set<int> get _errorLines => {
        for (final d in _diags) d.line + 1,
      };

  @override
  void dispose() {
    widget.language?.removeListener(_onLanguageChanged);
    _controller.removeListener(_onEdit);
    _controller.dispose();
    _lspPrompts.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pcColor = Theme.of(context)
        .colorScheme
        .primaryContainer
        .withValues(alpha: 0.55);
    final scheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: CodeAutocomplete(
            viewBuilder: (context, notifier, onSelected) {
              return PreferredSize(
                preferredSize: const Size(320, 200),
                child: _LspAutocompleteView(
                  editing: notifier,
                  prompts: _lspPrompts,
                  onSelected: onSelected,
                ),
              );
            },
            promptsBuilder: _LspCodeAutocompletePromptsBuilder(
              _lspPrompts,
              _controller,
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
                      errorLines: _errorLines,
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
          ),
        ),
        if (_diags.isNotEmpty) _ProblemsStrip(
          diagnostics: _diags,
          onTap: _jumpToDiagnostic,
          errorColor: scheme.error,
          surface: scheme.errorContainer,
          onSurface: scheme.onErrorContainer,
        ),
      ],
    );
  }
}

({TextSpan span, int next}) _applyUnderline(
  TextSpan span,
  List<bool> covered,
  int offset,
  Color errColor,
) {
  final text = span.text;
  if (text != null) {
    if (text.isEmpty) {
      return (span: span, next: offset);
    }
    final children = <InlineSpan>[];
    var i = 0;
    while (i < text.length) {
      final abs = offset + i;
      final marked = abs < covered.length && covered[abs];
      var j = i + 1;
      while (j < text.length) {
        final a = offset + j;
        final m = a < covered.length && covered[a];
        if (m != marked) break;
        j++;
      }
      final slice = text.substring(i, j);
      final base = span.style;
      children.add(
        TextSpan(
          text: slice,
          style: marked
              ? (base ?? const TextStyle()).copyWith(
                  decoration: TextDecoration.underline,
                  decorationColor: errColor,
                  decorationStyle: TextDecorationStyle.wavy,
                  decorationThickness: 1.4,
                )
              : base,
        ),
      );
      i = j;
    }
    return (
      span: TextSpan(style: span.style, children: children),
      next: offset + text.length,
    );
  }

  final out = <InlineSpan>[];
  var cur = offset;
  for (final child in span.children ?? const <InlineSpan>[]) {
    if (child is TextSpan) {
      final applied = _applyUnderline(child, covered, cur, errColor);
      out.add(applied.span);
      cur = applied.next;
    } else {
      out.add(child);
    }
  }
  return (span: TextSpan(style: span.style, children: out), next: cur);
}

bool _sameDiags(List<IdeDiagnostic> a, List<IdeDiagnostic> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final x = a[i];
    final y = b[i];
    if (x.message != y.message ||
        x.line != y.line ||
        x.character != y.character ||
        x.endLine != y.endLine ||
        x.endCharacter != y.endCharacter ||
        x.severity != y.severity) {
      return false;
    }
  }
  return true;
}

class _ProblemsStrip extends StatelessWidget {
  const _ProblemsStrip({
    required this.diagnostics,
    required this.onTap,
    required this.errorColor,
    required this.surface,
    required this.onSurface,
  });

  final List<IdeDiagnostic> diagnostics;
  final void Function(IdeDiagnostic) onTap;
  final Color errorColor;
  final Color surface;
  final Color onSurface;

  @override
  Widget build(BuildContext context) {
    final shown = diagnostics.take(3).toList();
    final extra = diagnostics.length - shown.length;
    return Material(
      color: surface,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final d in shown)
            InkWell(
              onTap: () => onTap(d),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                child: Row(
                  children: [
                    Icon(Icons.error_outline, size: 14, color: errorColor),
                    const SizedBox(width: 6),
                    Text(
                      'L${d.line + 1}:${d.character + 1}',
                      style: TextStyle(
                        fontSize: 11,
                        fontFamily: 'monospace',
                        color: onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        d.message,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: onSurface),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (extra > 0)
            Padding(
              padding: const EdgeInsets.only(left: 10, right: 10, bottom: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '+$extra more',
                  style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.8)),
                ),
              ),
            ),
        ],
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
    this.errorLines = const {},
    this.onToggle,
  });

  final CodeLineEditingController controller;
  final CodeIndicatorValueNotifier notifier;
  final Set<int> breakpoints;
  final int? pcLine;
  /// 1-based line numbers that have diagnostics.
  final Set<int> errorLines;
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
        oldWidget.pcLine != widget.pcLine ||
        oldWidget.errorLines != widget.errorLines) {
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
                errorLines: widget.errorLines,
                pcColor: theme.colorScheme.primary,
                bpColor: theme.colorScheme.error,
                errorColor: theme.colorScheme.error,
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
    required this.errorLines,
    required this.pcColor,
    required this.bpColor,
    required this.errorColor,
    required this.idleColor,
  });

  final List<CodeLineRenderParagraph> paragraphs;
  final Set<int> breakpoints;
  final int? pcLine;
  final Set<int> errorLines;
  final Color pcColor;
  final Color bpColor;
  final Color errorColor;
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
      final hasError = errorLines.contains(line);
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
      } else if (hasError) {
        // Small square marker for diagnostics (distinct from BP circles).
        fill.color = errorColor;
        canvas.drawRect(
          Rect.fromCenter(center: Offset(cx, cy), width: 7, height: 7),
          fill,
        );
      } else {
        stroke.color = idleColor;
        canvas.drawCircle(Offset(cx, cy), 3.5, stroke);
      }
      if (hasError && (pcLine == line || breakpoints.contains(line))) {
        fill.color = errorColor;
        canvas.drawCircle(Offset(cx + 5, cy - 5), 2.2, fill);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _BreakpointGutterPainter oldDelegate) {
    return oldDelegate.paragraphs != paragraphs ||
        oldDelegate.breakpoints != breakpoints ||
        oldDelegate.pcLine != pcLine ||
        oldDelegate.errorLines != errorLines ||
        oldDelegate.pcColor != pcColor ||
        oldDelegate.bpColor != bpColor ||
        oldDelegate.errorColor != errorColor ||
        oldDelegate.idleColor != idleColor;
  }
}

/// Holds latest LSP prompts; [Listenable] so the popup can refresh when
/// Analysis finishes after re_editor already opened the overlay.
class _LspPromptHolder extends ChangeNotifier {
  List<CodePrompt> _prompts = const [];

  List<CodePrompt> get prompts => _prompts;

  void update(List<CodePrompt> next) {
    _prompts = next;
    notifyListeners();
  }
}

/// LSP-first prompts: after `.` / `:` / `{` / `,` show Analysis items; otherwise
/// filter by the identifier fragment (does not use re_editor `relatedPrompts`).
class _LspCodeAutocompletePromptsBuilder
    implements CodeAutocompletePromptsBuilder {
  _LspCodeAutocompletePromptsBuilder(this._holder, this._controller);

  final _LspPromptHolder _holder;
  final CodeLineEditingController _controller;

  /// Invisible placeholder so the overlay stays open until LSP returns members.
  static const _pending = CodeFieldPrompt(word: '\u200b', type: '');

  @override
  CodeAutocompleteEditingValue? build(
    BuildContext context,
    CodeLine codeLine,
    CodeLineSelection selection,
  ) {
    final before = _textBeforeCaret(selection);
    if (before.isEmpty) return null;

    final last = before[before.length - 1];
    final afterMemberOp = last == '.' || last == ':';
    final afterTableKeyOp = !afterMemberOp && _isTableKeyContext(before);

    late final String input;
    final openContext = afterMemberOp || afterTableKeyOp;
    if (openContext) {
      input = '';
    } else {
      var start = before.length - 1;
      while (start >= 0) {
        final c = before[start];
        if (!_isIdentChar(c)) break;
        start--;
      }
      input = before.substring(start + 1);
      if (input.isEmpty) return null;
    }

    final filtered = _filterPrompts(_holder.prompts, input);
    if (openContext) {
      final list = filtered.isEmpty ? const <CodePrompt>[_pending] : filtered;
      return CodeAutocompleteEditingValue(
        input: input,
        prompts: list,
        index: 0,
      );
    }
    if (filtered.isEmpty) return null;
    return CodeAutocompleteEditingValue(
      input: input,
      prompts: filtered,
      index: 0,
    );
  }

  String _textBeforeCaret(CodeLineSelection selection) {
    final lines = _controller.codeLines;
    final index = selection.extentIndex.clamp(0, lines.length - 1);
    final buf = StringBuffer();
    for (var i = 0; i < index; i++) {
      buf.write(lines[i].text);
      buf.write('\n');
    }
    final line = lines[index].text;
    final offset = selection.extentOffset.clamp(0, line.length);
    buf.write(line.substring(0, offset));
    return buf.toString();
  }
}

/// True when the last non-whitespace char before the caret is `{` or `,`
/// (typed table-key position).
bool _isTableKeyContext(String before) {
  var i = before.length - 1;
  while (i >= 0) {
    final c = before[i];
    final u = c.codeUnitAt(0);
    if (u == 32 || u == 9 || u == 13 || u == 10) {
      i--;
      continue;
    }
    return c == '{' || c == ',';
  }
  return false;
}

bool _isIdentChar(String c) {
  if (c.isEmpty) return false;
  final u = c.codeUnitAt(0);
  return (u >= 65 && u <= 90) ||
      (u >= 97 && u <= 122) ||
      (u >= 48 && u <= 57) ||
      u == 95;
}

List<CodePrompt> _filterPrompts(List<CodePrompt> prompts, String input) {
  if (input.isEmpty) {
    return [
      for (final p in prompts)
        if (p.word != '\u200b') p,
    ];
  }
  final lower = input.toLowerCase();
  return [
    for (final p in prompts)
      if (p.word != '\u200b' &&
          p.word.toLowerCase().startsWith(lower) &&
          p.word != input)
        p,
  ];
}

class _LspAutocompleteView extends StatelessWidget {
  const _LspAutocompleteView({
    required this.editing,
    required this.prompts,
    required this.onSelected,
  });

  final ValueNotifier<CodeAutocompleteEditingValue?> editing;
  final _LspPromptHolder prompts;
  final ValueChanged<CodeAutocompleteResult> onSelected;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([editing, prompts]),
      builder: (context, _) {
        final value = editing.value;
        if (value == null) return const SizedBox.shrink();
        final items = _filterPrompts(prompts.prompts, value.input);
        if (items.isEmpty) return const SizedBox.shrink();
        final selected = value.index.clamp(0, items.length - 1);
        final scheme = Theme.of(context).colorScheme;
        return Material(
          elevation: 4,
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 200, maxWidth: 320),
            child: ListView.builder(
              padding: EdgeInsets.zero,
              shrinkWrap: true,
              itemCount: items.length,
              itemBuilder: (context, i) {
                final prompt = items[i];
                final isSelected = i == selected;
                return ListTile(
                  dense: true,
                  selected: isSelected,
                  selectedTileColor: scheme.primaryContainer,
                  selectedColor: scheme.onPrimaryContainer,
                  title: Text(
                    prompt.word,
                    style: isSelected
                        ? TextStyle(fontWeight: FontWeight.w600)
                        : null,
                  ),
                  subtitle: prompt is CodeFieldPrompt && prompt.type.isNotEmpty
                      ? Text(
                          prompt.type,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: isSelected
                                    ? scheme.onPrimaryContainer
                                        .withValues(alpha: 0.75)
                                    : null,
                              ),
                        )
                      : null,
                  onTap: () {
                    // Must use editing-value.autocomplete so `input` deletes the
                    // typed prefix (mouse path); raw prompt.autocomplete doubles it.
                    onSelected(
                      CodeAutocompleteEditingValue(
                        input: value.input,
                        prompts: items,
                        index: i,
                      ).autocomplete,
                    );
                  },
                );
              },
            ),
          ),
        );
      },
    );
  }
}
