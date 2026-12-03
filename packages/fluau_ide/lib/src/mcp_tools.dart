import 'document_store.dart';
import 'language_service.dart';
import 'workspace_facade.dart';

/// Stable tool names / shapes for a future MCP server over [WorkspaceFacade].
///
/// Agents should call the same operations a human uses in the IDE — do not add
/// a parallel intelligence path.
///
/// **Trust:** `documents/applyEdit` + `plugin/registerRun` is a full-trust
/// edit→execute chain. Hosts that expose these tools must authenticate/authorize
/// the MCP client. `registerRun` uses the workspace registrar start path; when
/// the host starts without an explicit grant snapshot, the runtime auto-grants
/// all APIs the plugin requested (see monorepo docs/security).
class FluauIdeMcpTools {
  FluauIdeMcpTools(this.workspace);

  final WorkspaceFacade workspace;

  DocumentStore get documents => workspace.documents;
  LanguageService get language => workspace.language;

  static const toolNames = <String>[
    'workspace/listFiles',
    'documents/get',
    'documents/applyEdit',
    'language/complete',
    'language/diagnostic',
    'language/hover',
    'plugin/registerRun',
    'plugin/stop',
    'debug/attach',
    'debug/breakpoint',
    'debug/continue',
    'debug/stack',
    'debug/locals',
    'stubs/refresh',
  ];

  Future<Map<String, dynamic>> listFiles() async {
    final disk = await workspace.listFiles();
    return {
      'root': workspace.root?.path,
      'files': disk,
      'open': [
        for (final d in documents.documents)
          {'uri': d.uri, 'path': d.path, 'dirty': d.dirty},
      ],
    };
  }

  Future<Map<String, dynamic>> getDocument(String uri) async {
    final doc = documents[uri];
    if (doc == null) return {'error': 'not found'};
    return {
      'uri': doc.uri,
      'path': doc.path,
      'version': doc.version,
      'text': doc.text,
    };
  }

  Future<Map<String, dynamic>> applyEdit({
    required String uri,
    required int startOffset,
    required int endOffset,
    required String newText,
  }) async {
    final doc = documents[uri];
    if (doc == null) return {'error': 'not found'};
    doc.applyEdit(
      startOffset: startOffset,
      endOffset: endOffset,
      newText: newText,
    );
    await workspace.onDocumentEdited(doc);
    return {'ok': true, 'version': doc.version};
  }

  Future<Map<String, dynamic>> complete({
    required String uri,
    required int line,
    required int character,
  }) async {
    final items = await language.complete(
      uri: uri,
      line: line,
      character: character,
    );
    return {
      'items': [
        for (final i in items)
          {
            'label': i.label,
            'detail': i.detail,
            'insertText': i.insertText,
            'kind': i.kind,
          },
      ],
    };
  }

  Future<Map<String, dynamic>> diagnostic(String uri) async {
    final diags = await language.diagnostics(uri);
    return {
      'items': [
        for (final d in diags)
          {
            'message': d.message,
            'line': d.line,
            'character': d.character,
            'severity': d.severity,
          },
      ],
    };
  }

  /// Dispatch by tool name (MCP adapter entry). Debug tools stay host-owned.
  Future<Map<String, dynamic>> invoke(
    String tool,
    Map<String, dynamic> args,
  ) async {
    switch (tool) {
      case 'workspace/listFiles':
        return listFiles();
      case 'documents/get':
        return getDocument(args['uri']?.toString() ?? '');
      case 'documents/applyEdit':
        return applyEdit(
          uri: args['uri']?.toString() ?? '',
          startOffset: (args['startOffset'] as num?)?.toInt() ?? 0,
          endOffset: (args['endOffset'] as num?)?.toInt() ?? 0,
          newText: args['newText']?.toString() ?? '',
        );
      case 'language/complete':
        return complete(
          uri: args['uri']?.toString() ?? '',
          line: (args['line'] as num?)?.toInt() ?? 0,
          character: (args['character'] as num?)?.toInt() ?? 0,
        );
      case 'language/diagnostic':
        return diagnostic(args['uri']?.toString() ?? '');
      case 'plugin/registerRun':
        await workspace.run();
        return {'ok': true};
      case 'stubs/refresh':
        await workspace.refreshDerivedState();
        return {
          'definitions': workspace.definitionFiles.keys.toList(),
          if (workspace.lastDerivedError != null)
            'error': workspace.lastDerivedError,
        };
      default:
        return {
          'error': 'unknown or host-owned tool',
          'tool': tool,
          'hint': 'Wire debug/* through FluauDebugController in the host MCP adapter',
        };
    }
  }
}
