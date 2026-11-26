import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:material_ui/material_ui.dart';

/// V2 UI extension hook for plugins reported by Herdr (`plugin.list`) per
/// `NAV.md` §5.
abstract interface class PluginExtension {
  String get pluginId;
  String get displayName;
  String? get badgeLabel;

  void onOpen(
    BuildContext context, {
    required String machineId,
    required InstalledPluginInfo plugin,
  });
}

/// Immutable registry of V2 [PluginExtension]s deduplicated by `pluginId`
/// (first-wins, preserving registration order).
final class PluginExtensionRegistry {
  const PluginExtensionRegistry.empty()
    : _extensions = const <PluginExtension>[];

  factory PluginExtensionRegistry(List<PluginExtension> extensions) {
    if (extensions.isEmpty) {
      return const PluginExtensionRegistry.empty();
    }
    final seen = <String>{};
    final deduped = <PluginExtension>[];
    for (final ext in extensions) {
      if (seen.add(ext.pluginId)) {
        deduped.add(ext);
      }
    }
    return PluginExtensionRegistry._(
      List<PluginExtension>.unmodifiable(deduped),
    );
  }

  const PluginExtensionRegistry._(this._extensions);

  final List<PluginExtension> _extensions;

  /// Registered extensions in deterministic registration order.
  List<PluginExtension> get extensions => _extensions;

  /// Matches enabled [InstalledPluginInfo] records against registered
  /// extensions, preserving registration order.
  List<({PluginExtension extension, InstalledPluginInfo plugin})>
  resolveEnabled(List<InstalledPluginInfo> installed) {
    if (_extensions.isEmpty || installed.isEmpty) {
      return const <
        ({PluginExtension extension, InstalledPluginInfo plugin})
      >[];
    }
    final enabledById = <String, InstalledPluginInfo>{};
    for (final plugin in installed) {
      if (plugin.enabled) {
        enabledById.putIfAbsent(plugin.pluginId, () => plugin);
      }
    }
    final resolved =
        <({PluginExtension extension, InstalledPluginInfo plugin})>[];
    for (final ext in _extensions) {
      final match = enabledById[ext.pluginId];
      if (match != null) {
        resolved.add((extension: ext, plugin: match));
      }
    }
    return List<
      ({PluginExtension extension, InstalledPluginInfo plugin})
    >.unmodifiable(resolved);
  }
}
