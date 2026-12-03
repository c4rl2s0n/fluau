import 'package:flutter/widgets.dart';

/// Host-owned chrome copy for fluau UI (grant sheet, plugin view loading/error).
///
/// Distinct from the Lua plugin global `strings` (ARB). Override via [copyWith]
/// or wrap the tree in [Fluau].
@immutable
class FluauStrings {
  const FluauStrings({
    this.allowPluginTitle = _defaultAllowPluginTitle,
    this.versionLine = _defaultVersionLine,
    this.requiredApisHint =
        'Required APIs cannot be turned off.',
    this.noHostApisMessage = 'This plugin does not request host APIs.',
    this.requiredLabel = 'Required',
    this.optionalLabel = 'Optional',
    this.cancelLabel = 'Cancel',
    this.allowAndRunLabel = 'Allow & run',
    this.apiPrefix = 'API: ',
    this.domainsPrefix = 'Domains: ',
    this.pluginErrorPrefix = 'Plugin error: ',
    this.hostApiLabels = const {},
  });

  /// English defaults.
  static const FluauStrings en = FluauStrings();

  /// `Allow {name}?` — [pluginName] is the manifest display name.
  final String Function(String pluginName) allowPluginTitle;

  /// `Version {version}. …` body under the title (without the required-APIs hint).
  final String Function(String version) versionLine;

  final String requiredApisHint;

  /// Shown on the grant sheet when [PluginManifestDto.permissions.host] is empty.
  final String noHostApisMessage;
  final String requiredLabel;
  final String optionalLabel;
  final String cancelLabel;
  final String allowAndRunLabel;
  final String apiPrefix;
  final String domainsPrefix;
  final String pluginErrorPrefix;

  /// Optional id → localized grant-row title. Falls back to HostAPI `summary`,
  /// then `host.$id`.
  final Map<String, String> hostApiLabels;

  String hostApiTitle(String id, String? registrySummary) {
    return hostApiLabels[id] ?? registrySummary ?? 'host.$id';
  }

  FluauStrings copyWith({
    String Function(String pluginName)? allowPluginTitle,
    String Function(String version)? versionLine,
    String? requiredApisHint,
    String? noHostApisMessage,
    String? requiredLabel,
    String? optionalLabel,
    String? cancelLabel,
    String? allowAndRunLabel,
    String? apiPrefix,
    String? domainsPrefix,
    String? pluginErrorPrefix,
    Map<String, String>? hostApiLabels,
  }) {
    return FluauStrings(
      allowPluginTitle: allowPluginTitle ?? this.allowPluginTitle,
      versionLine: versionLine ?? this.versionLine,
      requiredApisHint: requiredApisHint ?? this.requiredApisHint,
      noHostApisMessage: noHostApisMessage ?? this.noHostApisMessage,
      requiredLabel: requiredLabel ?? this.requiredLabel,
      optionalLabel: optionalLabel ?? this.optionalLabel,
      cancelLabel: cancelLabel ?? this.cancelLabel,
      allowAndRunLabel: allowAndRunLabel ?? this.allowAndRunLabel,
      apiPrefix: apiPrefix ?? this.apiPrefix,
      domainsPrefix: domainsPrefix ?? this.domainsPrefix,
      pluginErrorPrefix: pluginErrorPrefix ?? this.pluginErrorPrefix,
      hostApiLabels: hostApiLabels ?? this.hostApiLabels,
    );
  }

  static String _defaultAllowPluginTitle(String name) => 'Allow $name?';

  static String _defaultVersionLine(String version) => 'Version $version.';
}

/// Scopes [FluauStrings] and an optional [locale] for plugin ARB resolution.
class Fluau extends InheritedWidget {
  const Fluau({
    super.key,
    this.strings = FluauStrings.en,
    this.locale,
    required super.child,
  });

  final FluauStrings strings;

  /// Preferred plugin ARB locale (e.g. `en`, `de`). Resolved at session start.
  final Locale? locale;

  static Fluau? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<Fluau>();
  }

  static FluauStrings stringsOf(BuildContext context) {
    return maybeOf(context)?.strings ?? FluauStrings.en;
  }

  static Locale? localeOf(BuildContext context) {
    return maybeOf(context)?.locale;
  }

  @override
  bool updateShouldNotify(Fluau oldWidget) =>
      strings != oldWidget.strings || locale != oldWidget.locale;
}
