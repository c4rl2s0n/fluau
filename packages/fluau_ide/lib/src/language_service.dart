import 'package:flutter/foundation.dart';

/// One completion item from the language backend.
class IdeCompletionItem {
  const IdeCompletionItem({
    required this.label,
    this.detail,
    this.insertText,
    this.kind,
  });

  final String label;
  final String? detail;
  final String? insertText;
  final String? kind;
}

class IdeDiagnostic {
  const IdeDiagnostic({
    required this.message,
    required this.line,
    required this.character,
    this.endLine,
    this.endCharacter,
    this.severity = 'error',
  });

  final String message;
  final int line;
  final int character;
  final int? endLine;
  final int? endCharacter;
  final String severity;
}

class IdeHover {
  const IdeHover({required this.contents, this.line, this.character});

  final String contents;
  final int? line;
  final int? character;
}

/// Host-provided transport for an **in-process** Luau LSP (FRB/FFI).
///
/// Messages are LSP JSON-RPC strings (request or notification). Responses are
/// JSON-RPC response objects (or empty for notifications).
abstract class LspMessageTransport {
  Future<void> start();

  Future<void> stop();

  /// Send one LSP message; return the response body for requests.
  Future<String?> handle(String messageJson);

  /// Register a global definition file (`host`, `ui`, …) before initialize.
  Future<void> setDefinition(String name, String content);
}

/// Language intelligence facade — only real analyzer backends.
abstract class LanguageService extends ChangeNotifier {
  bool get isAvailable;

  Future<void> openDocument({
    required String uri,
    required String languageId,
    required int version,
    required String text,
  });

  Future<void> changeDocument({
    required String uri,
    required int version,
    required String text,
  });

  Future<void> closeDocument(String uri);

  Future<List<IdeCompletionItem>> complete({
    required String uri,
    required int line,
    required int character,
  });

  Future<List<IdeDiagnostic>> diagnostics(String uri);

  Future<IdeHover?> hover({
    required String uri,
    required int line,
    required int character,
  });

  /// Update / register a global definition file (`host`, `strings`, …).
  Future<void> setDefinition(String name, String content);

  Future<void> disposeService();
}
