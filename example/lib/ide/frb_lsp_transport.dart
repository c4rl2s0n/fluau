import 'package:fluau_ide/fluau_ide.dart';
import 'package:luatest/src/rust/api/ide_lsp.dart' as frb;

/// [LspMessageTransport] over the in-process FRB Luau LSP pump.
class FrbLspTransport implements LspMessageTransport {
  BigInt? _session;

  @override
  Future<void> start() async {
    _session = frb.ideLspCreate();
  }

  @override
  Future<void> stop() async {
    final id = _session;
    if (id != null) {
      frb.ideLspDestroy(sessionId: id);
      _session = null;
    }
  }

  @override
  Future<void> setDefinition(String name, String content) async {
    final id = _session;
    if (id == null) throw StateError('LSP session not started');
    frb.ideLspSetDefinition(sessionId: id, name: name, content: content);
  }

  @override
  Future<String?> handle(String messageJson) async {
    final id = _session;
    if (id == null) throw StateError('LSP session not started');
    final out = frb.ideLspHandle(sessionId: id, messageJson: messageJson);
    return out.isEmpty ? null : out;
  }
}
