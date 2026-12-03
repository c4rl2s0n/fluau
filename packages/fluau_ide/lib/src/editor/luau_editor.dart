import 'package:flutter/material.dart';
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

  @override
  void initState() {
    super.initState();
    _controller = CodeLineEditingController.fromText(widget.document.text);
    _controller.addListener(_onEdit);
  }

  @override
  void didUpdateWidget(covariant LuauEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.document.uri != widget.document.uri) {
      _controller.removeListener(_onEdit);
      _controller.text = widget.document.text;
      _controller.addListener(_onEdit);
    } else if (!widget.document.dirty &&
        _controller.text != widget.document.text) {
      _controller.text = widget.document.text;
    }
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

class _BreakpointGutter extends StatelessWidget {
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
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([controller, notifier]),
      builder: (context, _) {
        final paragraphs = notifier.value?.paragraphs ?? const [];
        return SizedBox(
          width: 20,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final para in paragraphs)
                SizedBox(
                  height: para.preferredLineHeight,
                  child: InkWell(
                    onTap: onToggle == null
                        ? null
                        : () => onToggle!(para.index + 1),
                    child: Center(
                      child: pcLine == para.index + 1
                          ? Icon(
                              Icons.chevron_right,
                              size: 14,
                              color: Theme.of(context).colorScheme.primary,
                            )
                          : Icon(
                              breakpoints.contains(para.index + 1)
                                  ? Icons.circle
                                  : Icons.circle_outlined,
                              size: 10,
                              color: breakpoints.contains(para.index + 1)
                                  ? Theme.of(context).colorScheme.error
                                  : Theme.of(context).disabledColor,
                            ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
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
