import 'package:fluau_strings/fluau_strings.dart';
import 'package:test/test.dart';

void main() {
  test('zero-arg messages are strings', () {
    final out = generateStub(
      arb: {'title': 'Settings', '@@locale': 'en'},
      sourceLabel: 'strings/en.arb',
    );
    expect(out, contains('title: string,'));
  });

  test('placeholders become callables', () {
    final out = generateStub(
      arb: {
        'hello': 'Hello, {name}!',
        '@hello': {
          'placeholders': {
            'name': {'type': 'String'},
          },
        },
        'itemsCount': '{count, plural, one {# item} other {# items}}',
        '@itemsCount': {
          'placeholders': {
            'count': {'type': 'int'},
          },
        },
      },
      sourceLabel: 'strings/en.arb',
    );
    expect(out, contains('hello: (args: { name: string }) -> string,'));
    expect(out, contains('itemsCount: (args: { count: number }) -> string,'));
  });

  test('rejects hostile ARB message ids', () {
    expect(
      () => generateStub(
        arb: {'evil"; os.execute': 'x'},
        sourceLabel: 'strings/en.arb',
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test('resolvePathUnderPluginRoot rejects escape', () {
    expect(
      () => resolvePathUnderPluginRoot('/tmp/plugin', '../outside.d.luau'),
      throwsA(isA<ArgumentError>()),
    );
  });
}
