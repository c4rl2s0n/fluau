import 'language_service.dart';

/// Placeholder until the embedded Luau LSP transport is wired.
class NoopLanguageService extends LanguageService {
  @override
  bool get isAvailable => false;

  @override
  Future<void> openDocument({
    required String uri,
    required String languageId,
    required int version,
    required String text,
  }) async {}

  @override
  Future<void> changeDocument({
    required String uri,
    required int version,
    required String text,
  }) async {}

  @override
  Future<void> closeDocument(String uri) async {}

  @override
  Future<List<IdeCompletionItem>> complete({
    required String uri,
    required int line,
    required int character,
  }) async =>
      const [];

  @override
  Future<List<IdeDiagnostic>> diagnostics(String uri) async => const [];

  @override
  Future<IdeHover?> hover({
    required String uri,
    required int line,
    required int character,
  }) async =>
      null;

  @override
  Future<void> setDefinition(String name, String content) async {}

  @override
  Future<void> disposeService() async {}
}
