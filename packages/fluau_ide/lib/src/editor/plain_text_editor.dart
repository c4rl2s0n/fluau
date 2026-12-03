import 'package:flutter/material.dart';

import '../document_store.dart';

/// Simple monospace editor for yaml / arb / non-Luau buffers.
class PlainTextEditor extends StatefulWidget {
  const PlainTextEditor({
    super.key,
    required this.document,
    this.onChanged,
  });

  final IdeDocument document;
  final Future<void> Function()? onChanged;

  @override
  State<PlainTextEditor> createState() => _PlainTextEditorState();
}

class _PlainTextEditorState extends State<PlainTextEditor> {
  late final TextEditingController _controller;
  bool _updating = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.document.text);
    _controller.addListener(_onText);
  }

  @override
  void didUpdateWidget(covariant PlainTextEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.document.uri != widget.document.uri ||
        (!widget.document.dirty &&
            _controller.text != widget.document.text)) {
      _updating = true;
      _controller.text = widget.document.text;
      _updating = false;
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onText);
    _controller.dispose();
    super.dispose();
  }

  void _onText() {
    if (_updating) return;
    if (_controller.text == widget.document.text) return;
    widget.document.replaceAll(_controller.text);
    final onChanged = widget.onChanged;
    if (onChanged != null) {
      onChanged();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: TextField(
        controller: _controller,
        maxLines: null,
        expands: true,
        style: const TextStyle(
          fontFamily: 'monospace',
          fontSize: 13,
          height: 1.4,
        ),
        decoration: const InputDecoration(
          border: InputBorder.none,
          contentPadding: EdgeInsets.all(12),
          isCollapsed: false,
        ),
      ),
    );
  }
}
