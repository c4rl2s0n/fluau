import 'dart:async';
import 'dart:convert';

import 'language_service.dart';

/// [LanguageService] over an in-process LSP message pump (no child process).
class EmbeddedLanguageService extends LanguageService {
  EmbeddedLanguageService(this.transport);

  final LspMessageTransport transport;

  bool _ready = false;
  int _nextId = 1;
  final Map<String, List<IdeDiagnostic>> _diagnostics = {};

  @override
  bool get isAvailable => _ready;

  Future<void> start({Map<String, String> definitions = const {}}) async {
    await transport.start();
    for (final e in definitions.entries) {
      try {
        await transport.setDefinition(e.key, e.value);
      } catch (err) {
        // One bad stub must not kill the IDE; Analysis still runs without it.
        assert(() {
          // ignore: avoid_print
          print('fluau_ide: skipped definition ${e.key}: $err');
          return true;
        }());
      }
    }
    final init = await _request('initialize', {
      'processId': null,
      'capabilities': {
        'textDocument': {
          'completion': {'completionItem': {'snippetSupport': false}},
          'publishDiagnostics': {},
          'hover': {'contentFormat': ['plaintext', 'markdown']},
        },
      },
      'rootUri': null,
    });
    if (init == null) {
      _ready = false;
      notifyListeners();
      return;
    }
    await _notify('initialized', {});
    _ready = true;
    notifyListeners();
  }

  @override
  Future<void> openDocument({
    required String uri,
    required String languageId,
    required int version,
    required String text,
  }) async {
    if (!_ready) return;
    await _notify('textDocument/didOpen', {
      'textDocument': {
        'uri': uri,
        'languageId': languageId,
        'version': version,
        'text': text,
      },
    });
  }

  @override
  Future<void> changeDocument({
    required String uri,
    required int version,
    required String text,
  }) async {
    if (!_ready) return;
    await _notify('textDocument/didChange', {
      'textDocument': {'uri': uri, 'version': version},
      'contentChanges': [
        {'text': text},
      ],
    });
  }

  @override
  Future<void> closeDocument(String uri) async {
    if (!_ready) return;
    await _notify('textDocument/didClose', {
      'textDocument': {'uri': uri},
    });
    _diagnostics.remove(uri);
  }

  @override
  Future<List<IdeCompletionItem>> complete({
    required String uri,
    required int line,
    required int character,
  }) async {
    if (!_ready) return const [];
    final result = await _request('textDocument/completion', {
      'textDocument': {'uri': uri},
      'position': {'line': line, 'character': character},
    });
    if (result == null) return const [];
    final items = result is Map && result['items'] is List
        ? result['items'] as List
        : (result is List ? result : const []);
    return items.whereType<Map>().map((raw) {
      final m = Map<String, dynamic>.from(raw);
      return IdeCompletionItem(
        label: m['label']?.toString() ?? '',
        detail: m['detail']?.toString(),
        insertText: m['insertText']?.toString() ?? m['label']?.toString(),
        kind: m['kind']?.toString(),
      );
    }).where((i) => i.label.isNotEmpty).toList();
  }

  @override
  Future<List<IdeDiagnostic>> diagnostics(String uri) async {
    return List.unmodifiable(_diagnostics[uri] ?? const []);
  }

  @override
  Future<IdeHover?> hover({
    required String uri,
    required int line,
    required int character,
  }) async {
    if (!_ready) return null;
    final result = await _request('textDocument/hover', {
      'textDocument': {'uri': uri},
      'position': {'line': line, 'character': character},
    });
    if (result is! Map) return null;
    final contents = result['contents'];
    String text;
    if (contents is String) {
      text = contents;
    } else if (contents is Map) {
      text = contents['value']?.toString() ?? '';
    } else {
      text = contents?.toString() ?? '';
    }
    if (text.isEmpty) return null;
    return IdeHover(contents: text, line: line, character: character);
  }

  @override
  Future<void> setDefinition(String name, String content) async {
    try {
      await transport.setDefinition(name, content);
    } catch (_) {}
  }

  @override
  Future<void> disposeService() async {
    if (_ready) {
      try {
        await _request('shutdown', null);
        await _notify('exit', null);
      } catch (_) {}
    }
    await transport.stop();
    _ready = false;
    _diagnostics.clear();
    notifyListeners();
  }

  Future<void> _notify(String method, Object? params) async {
    final msg = jsonEncode({
      'jsonrpc': '2.0',
      'method': method,
      if (params != null) 'params': params,
    });
    final raw = await transport.handle(msg);
    // Pump may return fluauDiagnostics even for notifications (didOpen/didChange).
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _absorbDiagnostics(Map<String, dynamic>.from(decoded));
        }
      } catch (_) {}
    }
  }

  Future<dynamic> _request(String method, Object? params) async {
    final id = _nextId++;
    final msg = jsonEncode({
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      if (params != null) 'params': params,
    });
    final raw = await transport.handle(msg);
    if (raw == null || raw.isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    // Server may push diagnostics as a side channel via special responses.
    _absorbDiagnostics(Map<String, dynamic>.from(decoded));
    if (decoded.containsKey('error')) return null;
    return decoded['result'];
  }

  void _absorbDiagnostics(Map decoded) {
    // Optional: transport may return `{ "result": ..., "fluauDiagnostics": { uri: [...] } }`
    final extra = decoded['fluauDiagnostics'];
    if (extra is! Map) return;
    for (final e in extra.entries) {
      final uri = e.key.toString();
      final list = e.value;
      if (list is! List) continue;
      _diagnostics[uri] = list.whereType<Map>().map((d) {
        final range = d['range'] is Map
            ? Map<String, dynamic>.from(d['range'] as Map)
            : null;
        final start = range?['start'] is Map
            ? Map<String, dynamic>.from(range!['start'] as Map)
            : null;
        final end = range?['end'] is Map
            ? Map<String, dynamic>.from(range!['end'] as Map)
            : null;
        return IdeDiagnostic(
          message: d['message']?.toString() ?? '',
          line: (start?['line'] as num?)?.toInt() ?? 0,
          character: (start?['character'] as num?)?.toInt() ?? 0,
          endLine: (end?['line'] as num?)?.toInt(),
          endCharacter: (end?['character'] as num?)?.toInt(),
          severity: d['severity']?.toString() ?? 'error',
        );
      }).toList();
    }
    notifyListeners();
  }
}
