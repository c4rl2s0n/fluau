import 'package:fluau_ide/fluau_ide.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('DocumentStore open applyEdit dirty', () {
    final store = DocumentStore();
    final doc = store.open(
      uri: 'fluau:///p/main.lua',
      path: 'main.lua',
      text: 'local a = 1\n',
    );
    expect(doc.dirty, isFalse);
    doc.applyEdit(startOffset: 10, endOffset: 11, newText: '2');
    expect(doc.text, 'local a = 2\n');
    expect(doc.dirty, isTrue);
    expect(store.dirtyDocuments, hasLength(1));
  });
}
