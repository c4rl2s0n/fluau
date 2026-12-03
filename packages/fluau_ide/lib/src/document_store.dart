import 'package:flutter/foundation.dart';

/// One open (or closed) workspace file.
class IdeDocument {
  IdeDocument({
    required this.uri,
    required this.path,
    required String text,
  }) : _text = text;

  /// LSP-style URI (`file:///…` or `fluau:///pluginId/main.lua`).
  final String uri;

  /// Workspace-relative path (`main.lua`, `lib/helpers.lua`, `_types/host.d.luau`).
  final String path;

  String _text;
  int version = 1;
  bool dirty = false;

  String get text => _text;

  void replaceAll(String next) {
    if (next == _text) return;
    _text = next;
    version++;
    dirty = true;
  }

  /// LSP-shaped text edit: replace `[start, end)` in UTF-16 code units… we use
  /// Dart string indices (UTF-16) to match Flutter/LSP clients.
  void applyEdit({
    required int startOffset,
    required int endOffset,
    required String newText,
  }) {
    final s = startOffset.clamp(0, _text.length);
    final e = endOffset.clamp(s, _text.length);
    _text = _text.replaceRange(s, e, newText);
    version++;
    dirty = true;
  }

  void markClean() => dirty = false;
}

/// Multi-file buffers with LSP-friendly apply/replace.
class DocumentStore extends ChangeNotifier {
  final Map<String, IdeDocument> _byUri = {};

  Iterable<IdeDocument> get documents => _byUri.values;

  IdeDocument? operator [](String uri) => _byUri[uri];

  IdeDocument open({
    required String uri,
    required String path,
    required String text,
  }) {
    final existing = _byUri[uri];
    if (existing != null) {
      existing.replaceAll(text);
      existing.markClean();
      notifyListeners();
      return existing;
    }
    final doc = IdeDocument(uri: uri, path: path, text: text);
    _byUri[uri] = doc;
    notifyListeners();
    return doc;
  }

  void close(String uri) {
    if (_byUri.remove(uri) != null) notifyListeners();
  }

  void clear() {
    _byUri.clear();
    notifyListeners();
  }

  IdeDocument? byPath(String path) {
    for (final d in _byUri.values) {
      if (d.path == path) return d;
    }
    return null;
  }

  List<IdeDocument> get dirtyDocuments =>
      _byUri.values.where((d) => d.dirty).toList();
}
