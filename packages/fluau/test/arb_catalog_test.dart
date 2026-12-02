import 'package:fluau/fluau.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('MessageFormat formats named args', () {
    final catalog = PluginArbCatalog(
      locale: 'en',
      arb: {
        'hello': 'Hello, {name}!',
        '@hello': {
          'placeholders': {
            'name': {'type': 'String'},
          },
        },
        'title': 'Settings',
      },
    );
    expect(catalog.format('title'), 'Settings');
    expect(catalog.format('hello', {'name': 'Ada'}), 'Hello, Ada!');
    expect(catalog.hasPlaceholders('hello'), isTrue);
    expect(catalog.hasPlaceholders('title'), isFalse);
  });

  test('bundle locale fallback', () {
    final bundle = PluginArbBundle.fromManifestAndArbs(
      manifestMap: {
        'locales': {
          'default': 'en',
          'supported': ['en', 'de'],
        },
      },
      localeToArbJson: {
        'en': '{"title":"Hello"}',
        'de': '{"title":"Hallo"}',
      },
    )!;
    expect(bundle.resolveLocale('de_DE'), 'de');
    expect(bundle.catalogFor('de').format('title'), 'Hallo');
  });
}
