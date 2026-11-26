/// Protocol 22 plugin models derived from `docs/protocol/herdr-protocol-22.json`.
library;

import 'json_helpers.dart';

/// Host OS platform supported by a Herdr plugin entry.
enum PluginPlatform {
  linux('linux'),
  macos('macos'),
  windows('windows');

  const PluginPlatform(this.wireValue);

  final String wireValue;

  static PluginPlatform fromJson(String value) {
    for (final platform in PluginPlatform.values) {
      if (platform.wireValue == value) return platform;
    }
    throw FormatException('Unknown PluginPlatform: "$value".');
  }
}

/// UI context where a plugin action may be invoked.
enum PluginActionContext {
  global('global'),
  workspace('workspace'),
  tab('tab'),
  pane('pane'),
  selection('selection');

  const PluginActionContext(this.wireValue);

  final String wireValue;

  static PluginActionContext fromJson(String value) {
    for (final ctx in PluginActionContext.values) {
      if (ctx.wireValue == value) return ctx;
    }
    throw FormatException('Unknown PluginActionContext: "$value".');
  }
}

/// Origin kind of an installed plugin.
enum PluginSourceKind {
  local('local'),
  github('github');

  const PluginSourceKind(this.wireValue);

  final String wireValue;

  static PluginSourceKind fromJson(String value) {
    for (final kind in PluginSourceKind.values) {
      if (kind.wireValue == value) return kind;
    }
    throw FormatException('Unknown PluginSourceKind: "$value".');
  }
}

/// Placement mode for plugin-declared panes.
enum PluginPanePlacement {
  overlay('overlay'),
  popup('popup'),
  split('split'),
  tab('tab'),
  zoomed('zoomed');

  const PluginPanePlacement(this.wireValue);

  final String wireValue;

  static PluginPanePlacement fromJson(String value) {
    for (final placement in PluginPanePlacement.values) {
      if (placement.wireValue == value) return placement;
    }
    throw FormatException('Unknown PluginPanePlacement: "$value".');
  }
}

/// Outer popup dimension (`0..65535` cells or `^(100|[1-9][0-9]?)%$`).
sealed class PopupSize {
  const PopupSize();

  static final RegExp _percentPattern = RegExp(r'^(100|[1-9][0-9]?)%$');

  factory PopupSize.fromJson(Object? value) {
    if (value is int && value >= 0 && value <= 65535) {
      return PopupSizeCells(value);
    }
    if (value is String && _percentPattern.hasMatch(value)) {
      return PopupSizePercent(value);
    }
    throw FormatException('Invalid PopupSize value: $value.');
  }

  Object toJson();
}

final class PopupSizeCells extends PopupSize {
  const PopupSizeCells(this.cells);

  final int cells;

  @override
  Object toJson() => cells;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PopupSizeCells &&
          runtimeType == other.runtimeType &&
          cells == other.cells;

  @override
  int get hashCode => cells.hashCode;
}

final class PopupSizePercent extends PopupSize {
  const PopupSizePercent(this.percent);

  final String percent;

  @override
  Object toJson() => percent;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PopupSizePercent &&
          runtimeType == other.runtimeType &&
          percent == other.percent;

  @override
  int get hashCode => percent.hashCode;
}

List<PluginPlatform>? _optionalPlatforms(
  Map<String, dynamic> json,
  String context,
) {
  final raw = json['platforms'];
  if (raw == null) return null;
  if (raw is! List) {
    throw FormatException('Expected array for "platforms" in $context.');
  }
  return List<PluginPlatform>.unmodifiable(
    raw.map((item) {
      if (item is String) return PluginPlatform.fromJson(item);
      throw FormatException('Expected string in "platforms" of $context.');
    }),
  );
}

List<PluginActionContext> _defaultedContexts(
  Map<String, dynamic> json,
  String context,
) {
  if (!json.containsKey('contexts')) {
    return const <PluginActionContext>[];
  }
  final raw = json['contexts'];
  if (raw is! List) {
    throw FormatException('Expected array for "contexts" in $context.');
  }
  return List<PluginActionContext>.unmodifiable(
    raw.map((item) {
      if (item is String) return PluginActionContext.fromJson(item);
      throw FormatException('Expected string in "contexts" of $context.');
    }),
  );
}

/// Source provenance for an [InstalledPluginInfo].
final class PluginSourceInfo {
  const PluginSourceInfo({
    this.kind = PluginSourceKind.local,
    this.installedUnixMs,
    this.managedPath,
    this.owner,
    this.repo,
    this.requestedRef,
    this.resolvedCommit,
    this.subdir,
  });

  factory PluginSourceInfo.fromJson(Map<String, dynamic> json) {
    final kindRaw = defaultedString(
      json,
      'kind',
      defaultValue: PluginSourceKind.local.wireValue,
      context: 'PluginSourceInfo',
    );
    return PluginSourceInfo(
      kind: PluginSourceKind.fromJson(kindRaw),
      installedUnixMs: optionalUint(
        json,
        'installed_unix_ms',
        context: 'PluginSourceInfo',
      ),
      managedPath: optionalString(
        json,
        'managed_path',
        context: 'PluginSourceInfo',
      ),
      owner: optionalString(json, 'owner', context: 'PluginSourceInfo'),
      repo: optionalString(json, 'repo', context: 'PluginSourceInfo'),
      requestedRef: optionalString(
        json,
        'requested_ref',
        context: 'PluginSourceInfo',
      ),
      resolvedCommit: optionalString(
        json,
        'resolved_commit',
        context: 'PluginSourceInfo',
      ),
      subdir: optionalString(json, 'subdir', context: 'PluginSourceInfo'),
    );
  }

  final PluginSourceKind kind;
  final int? installedUnixMs;
  final String? managedPath;
  final String? owner;
  final String? repo;
  final String? requestedRef;
  final String? resolvedCommit;
  final String? subdir;

  Map<String, dynamic> toJson() => {
    'kind': kind.wireValue,
    if (installedUnixMs != null) 'installed_unix_ms': installedUnixMs,
    if (managedPath != null) 'managed_path': managedPath,
    if (owner != null) 'owner': owner,
    if (repo != null) 'repo': repo,
    if (requestedRef != null) 'requested_ref': requestedRef,
    if (resolvedCommit != null) 'resolved_commit': resolvedCommit,
    if (subdir != null) 'subdir': subdir,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PluginSourceInfo &&
          runtimeType == other.runtimeType &&
          kind == other.kind &&
          installedUnixMs == other.installedUnixMs &&
          managedPath == other.managedPath &&
          owner == other.owner &&
          repo == other.repo &&
          requestedRef == other.requestedRef &&
          resolvedCommit == other.resolvedCommit &&
          subdir == other.subdir;

  @override
  int get hashCode => Object.hash(
    kind,
    installedUnixMs,
    managedPath,
    owner,
    repo,
    requestedRef,
    resolvedCommit,
    subdir,
  );
}

final class PluginManifestAction {
  PluginManifestAction({
    required this.id,
    required this.title,
    required List<String> command,
    List<PluginActionContext> contexts = const [],
    this.description,
    List<PluginPlatform>? platforms,
  }) : command = List<String>.unmodifiable(command),
       contexts = List<PluginActionContext>.unmodifiable(contexts),
       platforms = platforms == null
           ? null
           : List<PluginPlatform>.unmodifiable(platforms);

  factory PluginManifestAction.fromJson(Map<String, dynamic> json) {
    return PluginManifestAction(
      id: requireString(json, 'id', context: 'PluginManifestAction'),
      title: requireString(json, 'title', context: 'PluginManifestAction'),
      command: requireStringList(
        json,
        'command',
        context: 'PluginManifestAction',
      ),
      contexts: _defaultedContexts(json, 'PluginManifestAction'),
      description: optionalString(
        json,
        'description',
        context: 'PluginManifestAction',
      ),
      platforms: _optionalPlatforms(json, 'PluginManifestAction'),
    );
  }

  final String id;
  final String title;
  final List<String> command;
  final List<PluginActionContext> contexts;
  final String? description;
  final List<PluginPlatform>? platforms;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'command': command,
    if (contexts.isNotEmpty)
      'contexts': contexts.map((e) => e.wireValue).toList(),
    if (description != null) 'description': description,
    if (platforms != null)
      'platforms': platforms!.map((e) => e.wireValue).toList(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PluginManifestAction &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          title == other.title &&
          listEquals(command, other.command) &&
          listEquals(contexts, other.contexts) &&
          description == other.description &&
          listEquals(platforms, other.platforms);

  @override
  int get hashCode => Object.hash(
    id,
    title,
    Object.hashAll(command),
    Object.hashAll(contexts),
    description,
    platforms == null ? null : Object.hashAll(platforms!),
  );
}

final class PluginManifestBuild {
  PluginManifestBuild({
    required List<String> command,
    List<PluginPlatform>? platforms,
  }) : command = List<String>.unmodifiable(command),
       platforms = platforms == null
           ? null
           : List<PluginPlatform>.unmodifiable(platforms);

  factory PluginManifestBuild.fromJson(Map<String, dynamic> json) {
    return PluginManifestBuild(
      command: requireStringList(
        json,
        'command',
        context: 'PluginManifestBuild',
      ),
      platforms: _optionalPlatforms(json, 'PluginManifestBuild'),
    );
  }

  final List<String> command;
  final List<PluginPlatform>? platforms;

  Map<String, dynamic> toJson() => {
    'command': command,
    if (platforms != null)
      'platforms': platforms!.map((e) => e.wireValue).toList(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PluginManifestBuild &&
          runtimeType == other.runtimeType &&
          listEquals(command, other.command) &&
          listEquals(platforms, other.platforms);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(command),
    platforms == null ? null : Object.hashAll(platforms!),
  );
}

final class PluginManifestEventHook {
  PluginManifestEventHook({
    required this.on,
    required List<String> command,
    List<PluginPlatform>? platforms,
  }) : command = List<String>.unmodifiable(command),
       platforms = platforms == null
           ? null
           : List<PluginPlatform>.unmodifiable(platforms);

  factory PluginManifestEventHook.fromJson(Map<String, dynamic> json) {
    return PluginManifestEventHook(
      on: requireString(json, 'on', context: 'PluginManifestEventHook'),
      command: requireStringList(
        json,
        'command',
        context: 'PluginManifestEventHook',
      ),
      platforms: _optionalPlatforms(json, 'PluginManifestEventHook'),
    );
  }

  final String on;
  final List<String> command;
  final List<PluginPlatform>? platforms;

  Map<String, dynamic> toJson() => {
    'on': on,
    'command': command,
    if (platforms != null)
      'platforms': platforms!.map((e) => e.wireValue).toList(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PluginManifestEventHook &&
          runtimeType == other.runtimeType &&
          on == other.on &&
          listEquals(command, other.command) &&
          listEquals(platforms, other.platforms);

  @override
  int get hashCode => Object.hash(
    on,
    Object.hashAll(command),
    platforms == null ? null : Object.hashAll(platforms!),
  );
}

final class PluginManifestLinkHandler {
  PluginManifestLinkHandler({
    required this.id,
    required this.title,
    required this.pattern,
    required this.action,
    List<PluginPlatform>? platforms,
  }) : platforms = platforms == null
           ? null
           : List<PluginPlatform>.unmodifiable(platforms);

  factory PluginManifestLinkHandler.fromJson(Map<String, dynamic> json) {
    return PluginManifestLinkHandler(
      id: requireString(json, 'id', context: 'PluginManifestLinkHandler'),
      title: requireString(json, 'title', context: 'PluginManifestLinkHandler'),
      pattern: requireString(
        json,
        'pattern',
        context: 'PluginManifestLinkHandler',
      ),
      action: requireString(
        json,
        'action',
        context: 'PluginManifestLinkHandler',
      ),
      platforms: _optionalPlatforms(json, 'PluginManifestLinkHandler'),
    );
  }

  final String id;
  final String title;
  final String pattern;
  final String action;
  final List<PluginPlatform>? platforms;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'pattern': pattern,
    'action': action,
    if (platforms != null)
      'platforms': platforms!.map((e) => e.wireValue).toList(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PluginManifestLinkHandler &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          title == other.title &&
          pattern == other.pattern &&
          action == other.action &&
          listEquals(platforms, other.platforms);

  @override
  int get hashCode => Object.hash(
    id,
    title,
    pattern,
    action,
    platforms == null ? null : Object.hashAll(platforms!),
  );
}

final class PluginManifestPane {
  PluginManifestPane({
    required this.id,
    required this.title,
    required List<String> command,
    this.description,
    this.placement = PluginPanePlacement.overlay,
    this.width,
    this.height,
    List<PluginPlatform>? platforms,
  }) : command = List<String>.unmodifiable(command),
       platforms = platforms == null
           ? null
           : List<PluginPlatform>.unmodifiable(platforms);

  factory PluginManifestPane.fromJson(Map<String, dynamic> json) {
    final placementRaw = defaultedString(
      json,
      'placement',
      defaultValue: PluginPanePlacement.overlay.wireValue,
      context: 'PluginManifestPane',
    );
    return PluginManifestPane(
      id: requireString(json, 'id', context: 'PluginManifestPane'),
      title: requireString(json, 'title', context: 'PluginManifestPane'),
      command: requireStringList(
        json,
        'command',
        context: 'PluginManifestPane',
      ),
      description: optionalString(
        json,
        'description',
        context: 'PluginManifestPane',
      ),
      placement: PluginPanePlacement.fromJson(placementRaw),
      width: json['width'] == null ? null : PopupSize.fromJson(json['width']),
      height: json['height'] == null
          ? null
          : PopupSize.fromJson(json['height']),
      platforms: _optionalPlatforms(json, 'PluginManifestPane'),
    );
  }

  final String id;
  final String title;
  final List<String> command;
  final String? description;
  final PluginPanePlacement placement;
  final PopupSize? width;
  final PopupSize? height;
  final List<PluginPlatform>? platforms;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'command': command,
    if (description != null) 'description': description,
    'placement': placement.wireValue,
    if (width != null) 'width': width!.toJson(),
    if (height != null) 'height': height!.toJson(),
    if (platforms != null)
      'platforms': platforms!.map((e) => e.wireValue).toList(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PluginManifestPane &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          title == other.title &&
          listEquals(command, other.command) &&
          description == other.description &&
          placement == other.placement &&
          width == other.width &&
          height == other.height &&
          listEquals(platforms, other.platforms);

  @override
  int get hashCode => Object.hash(
    id,
    title,
    Object.hashAll(command),
    description,
    placement,
    width,
    height,
    platforms == null ? null : Object.hashAll(platforms!),
  );
}

final class PluginManifestStartup {
  PluginManifestStartup({
    required List<String> command,
    List<PluginPlatform>? platforms,
  }) : command = List<String>.unmodifiable(command),
       platforms = platforms == null
           ? null
           : List<PluginPlatform>.unmodifiable(platforms);

  factory PluginManifestStartup.fromJson(Map<String, dynamic> json) {
    return PluginManifestStartup(
      command: requireStringList(
        json,
        'command',
        context: 'PluginManifestStartup',
      ),
      platforms: _optionalPlatforms(json, 'PluginManifestStartup'),
    );
  }

  final List<String> command;
  final List<PluginPlatform>? platforms;

  Map<String, dynamic> toJson() => {
    'command': command,
    if (platforms != null)
      'platforms': platforms!.map((e) => e.wireValue).toList(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PluginManifestStartup &&
          runtimeType == other.runtimeType &&
          listEquals(command, other.command) &&
          listEquals(platforms, other.platforms);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(command),
    platforms == null ? null : Object.hashAll(platforms!),
  );
}

/// Installed plugin entry returned by `plugin.list` and plugin lifecycle RPCs.
final class InstalledPluginInfo {
  InstalledPluginInfo({
    required this.pluginId,
    required this.name,
    required this.version,
    required this.manifestPath,
    required this.pluginRoot,
    required this.enabled,
    this.description,
    this.minHerdrVersion = '',
    this.source = const PluginSourceInfo(),
    List<PluginPlatform>? platforms,
    List<PluginManifestAction> actions = const [],
    List<PluginManifestBuild> build = const [],
    List<PluginManifestEventHook> events = const [],
    List<PluginManifestLinkHandler> linkHandlers = const [],
    List<PluginManifestPane> panes = const [],
    List<PluginManifestStartup> startup = const [],
    List<String> warnings = const [],
  }) : platforms = platforms == null
           ? null
           : List<PluginPlatform>.unmodifiable(platforms),
       actions = List<PluginManifestAction>.unmodifiable(actions),
       build = List<PluginManifestBuild>.unmodifiable(build),
       events = List<PluginManifestEventHook>.unmodifiable(events),
       linkHandlers = List<PluginManifestLinkHandler>.unmodifiable(
         linkHandlers,
       ),
       panes = List<PluginManifestPane>.unmodifiable(panes),
       startup = List<PluginManifestStartup>.unmodifiable(startup),
       warnings = List<String>.unmodifiable(warnings);

  factory InstalledPluginInfo.fromJson(Map<String, dynamic> json) {
    final sourceJson = defaultedMap(
      json,
      'source',
      context: 'InstalledPluginInfo',
    );
    return InstalledPluginInfo(
      pluginId: requireString(
        json,
        'plugin_id',
        context: 'InstalledPluginInfo',
      ),
      name: requireString(json, 'name', context: 'InstalledPluginInfo'),
      version: requireString(json, 'version', context: 'InstalledPluginInfo'),
      manifestPath: requireString(
        json,
        'manifest_path',
        context: 'InstalledPluginInfo',
      ),
      pluginRoot: requireString(
        json,
        'plugin_root',
        context: 'InstalledPluginInfo',
      ),
      enabled: requireBool(json, 'enabled', context: 'InstalledPluginInfo'),
      description: optionalString(
        json,
        'description',
        context: 'InstalledPluginInfo',
      ),
      minHerdrVersion: defaultedString(
        json,
        'min_herdr_version',
        defaultValue: '',
        context: 'InstalledPluginInfo',
      ),
      source: sourceJson == null
          ? const PluginSourceInfo()
          : PluginSourceInfo.fromJson(sourceJson),
      platforms: _optionalPlatforms(json, 'InstalledPluginInfo'),
      actions: defaultedModelList(
        json,
        'actions',
        PluginManifestAction.fromJson,
        context: 'InstalledPluginInfo',
      ),
      build: defaultedModelList(
        json,
        'build',
        PluginManifestBuild.fromJson,
        context: 'InstalledPluginInfo',
      ),
      events: defaultedModelList(
        json,
        'events',
        PluginManifestEventHook.fromJson,
        context: 'InstalledPluginInfo',
      ),
      linkHandlers: defaultedModelList(
        json,
        'link_handlers',
        PluginManifestLinkHandler.fromJson,
        context: 'InstalledPluginInfo',
      ),
      panes: defaultedModelList(
        json,
        'panes',
        PluginManifestPane.fromJson,
        context: 'InstalledPluginInfo',
      ),
      startup: defaultedModelList(
        json,
        'startup',
        PluginManifestStartup.fromJson,
        context: 'InstalledPluginInfo',
      ),
      warnings: defaultedStringList(
        json,
        'warnings',
        context: 'InstalledPluginInfo',
      ),
    );
  }

  final String pluginId;
  final String name;
  final String version;
  final String manifestPath;
  final String pluginRoot;
  final bool enabled;
  final String? description;
  final String minHerdrVersion;
  final PluginSourceInfo source;
  final List<PluginPlatform>? platforms;
  final List<PluginManifestAction> actions;
  final List<PluginManifestBuild> build;
  final List<PluginManifestEventHook> events;
  final List<PluginManifestLinkHandler> linkHandlers;
  final List<PluginManifestPane> panes;
  final List<PluginManifestStartup> startup;
  final List<String> warnings;

  Map<String, dynamic> toJson() => {
    'plugin_id': pluginId,
    'name': name,
    'version': version,
    'manifest_path': manifestPath,
    'plugin_root': pluginRoot,
    'enabled': enabled,
    if (description != null) 'description': description,
    'min_herdr_version': minHerdrVersion,
    'source': source.toJson(),
    if (platforms != null)
      'platforms': platforms!.map((e) => e.wireValue).toList(),
    'actions': actions.map((e) => e.toJson()).toList(),
    'build': build.map((e) => e.toJson()).toList(),
    'events': events.map((e) => e.toJson()).toList(),
    'link_handlers': linkHandlers.map((e) => e.toJson()).toList(),
    'panes': panes.map((e) => e.toJson()).toList(),
    'startup': startup.map((e) => e.toJson()).toList(),
    'warnings': warnings,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is InstalledPluginInfo &&
          runtimeType == other.runtimeType &&
          pluginId == other.pluginId &&
          name == other.name &&
          version == other.version &&
          manifestPath == other.manifestPath &&
          pluginRoot == other.pluginRoot &&
          enabled == other.enabled &&
          description == other.description &&
          minHerdrVersion == other.minHerdrVersion &&
          source == other.source &&
          listEquals(platforms, other.platforms) &&
          listEquals(actions, other.actions) &&
          listEquals(build, other.build) &&
          listEquals(events, other.events) &&
          listEquals(linkHandlers, other.linkHandlers) &&
          listEquals(panes, other.panes) &&
          listEquals(startup, other.startup) &&
          listEquals(warnings, other.warnings);

  @override
  int get hashCode => Object.hash(
    pluginId,
    name,
    version,
    manifestPath,
    pluginRoot,
    enabled,
    description,
    minHerdrVersion,
    source,
    platforms == null ? null : Object.hashAll(platforms!),
    Object.hashAll(actions),
    Object.hashAll(build),
    Object.hashAll(events),
    Object.hashAll(linkHandlers),
    Object.hashAll(panes),
    Object.hashAll(startup),
    Object.hashAll(warnings),
  );
}

/// Plugin action descriptor returned by `plugin.action.list` and `plugin.action.invoke`.
final class PluginActionInfo {
  PluginActionInfo({
    required this.pluginId,
    required this.actionId,
    required this.title,
    required List<String> command,
    List<PluginActionContext> contexts = const [],
    this.description,
    List<PluginPlatform>? platforms,
  }) : command = List<String>.unmodifiable(command),
       contexts = List<PluginActionContext>.unmodifiable(contexts),
       platforms = platforms == null
           ? null
           : List<PluginPlatform>.unmodifiable(platforms);

  factory PluginActionInfo.fromJson(Map<String, dynamic> json) {
    return PluginActionInfo(
      pluginId: requireString(json, 'plugin_id', context: 'PluginActionInfo'),
      actionId: requireString(json, 'action_id', context: 'PluginActionInfo'),
      title: requireString(json, 'title', context: 'PluginActionInfo'),
      command: requireStringList(json, 'command', context: 'PluginActionInfo'),
      contexts: _defaultedContexts(json, 'PluginActionInfo'),
      description: optionalString(
        json,
        'description',
        context: 'PluginActionInfo',
      ),
      platforms: _optionalPlatforms(json, 'PluginActionInfo'),
    );
  }

  final String pluginId;
  final String actionId;
  final String title;
  final List<String> command;
  final List<PluginActionContext> contexts;
  final String? description;
  final List<PluginPlatform>? platforms;

  Map<String, dynamic> toJson() => {
    'plugin_id': pluginId,
    'action_id': actionId,
    'title': title,
    'command': command,
    if (contexts.isNotEmpty)
      'contexts': contexts.map((e) => e.wireValue).toList(),
    if (description != null) 'description': description,
    if (platforms != null)
      'platforms': platforms!.map((e) => e.wireValue).toList(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PluginActionInfo &&
          runtimeType == other.runtimeType &&
          pluginId == other.pluginId &&
          actionId == other.actionId &&
          title == other.title &&
          listEquals(command, other.command) &&
          listEquals(contexts, other.contexts) &&
          description == other.description &&
          listEquals(platforms, other.platforms);

  @override
  int get hashCode => Object.hash(
    pluginId,
    actionId,
    title,
    Object.hashAll(command),
    Object.hashAll(contexts),
    description,
    platforms == null ? null : Object.hashAll(platforms!),
  );
}

/// Response result for `plugin.list` (`{"type": "plugin_list", "plugins": [...]}`).
final class PluginListResult {
  PluginListResult({required List<InstalledPluginInfo> plugins})
    : plugins = List<InstalledPluginInfo>.unmodifiable(plugins);

  factory PluginListResult.fromResponseResult(Map<String, dynamic> result) {
    final type = requireString(result, 'type', context: 'PluginListResult');
    if (type != 'plugin_list') {
      throw FormatException('Expected result type "plugin_list", got "$type".');
    }
    return PluginListResult(
      plugins: requireModelList(
        result,
        'plugins',
        InstalledPluginInfo.fromJson,
        context: 'PluginListResult',
      ),
    );
  }

  final List<InstalledPluginInfo> plugins;

  Map<String, dynamic> toJson() => {
    'type': 'plugin_list',
    'plugins': plugins.map((e) => e.toJson()).toList(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PluginListResult &&
          runtimeType == other.runtimeType &&
          listEquals(plugins, other.plugins);

  @override
  int get hashCode => Object.hashAll(plugins);
}
