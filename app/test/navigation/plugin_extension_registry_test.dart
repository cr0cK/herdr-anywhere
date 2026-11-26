import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/navigation/navigation.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:material_ui/material_ui.dart';

final class _TestPluginExtension implements PluginExtension {
  _TestPluginExtension({
    required this.pluginId,
    required this.displayName,
    this.badgeLabel,
    this.onOpenCallback,
  });

  @override
  final String pluginId;

  @override
  final String displayName;

  @override
  final String? badgeLabel;

  final void Function(String machineId, InstalledPluginInfo plugin)?
  onOpenCallback;

  @override
  void onOpen(
    BuildContext context, {
    required String machineId,
    required InstalledPluginInfo plugin,
  }) {
    onOpenCallback?.call(machineId, plugin);
  }
}

InstalledPluginInfo _installedPlugin({
  required String id,
  bool enabled = true,
  String name = 'Plugin',
}) {
  return InstalledPluginInfo(
    pluginId: id,
    name: name,
    version: '1.0.0',
    manifestPath: '/tmp/$id/plugin.toml',
    pluginRoot: '/tmp/$id',
    enabled: enabled,
  );
}

void main() {
  group('PluginExtensionRegistry', () {
    test('empty registry resolves nothing', () {
      const registry = PluginExtensionRegistry.empty();
      expect(registry.extensions, isEmpty);
      expect(
        registry.resolveEnabled([_installedPlugin(id: 'greenlight')]),
        isEmpty,
      );
    });

    test(
      'deduplicates by pluginId first-wins preserving registration order',
      () {
        final ext1First = _TestPluginExtension(
          pluginId: 'greenlight',
          displayName: 'Greenlight First',
          badgeLabel: 'PR',
        );
        final ext2 = _TestPluginExtension(
          pluginId: 'metrics',
          displayName: 'Metrics',
        );
        final ext1Dup = _TestPluginExtension(
          pluginId: 'greenlight',
          displayName: 'Greenlight Duplicate',
          badgeLabel: 'DUP',
        );

        final registry = PluginExtensionRegistry([ext1First, ext2, ext1Dup]);
        expect(registry.extensions, [ext1First, ext2]);
        expect(() => registry.extensions.add(ext1Dup), throwsUnsupportedError);
      },
    );

    test('resolveEnabled filters enabled == true, preserves registration order, and dispatches onOpen', () {
      String? openedMachineId;
      InstalledPluginInfo? openedPlugin;

      final extA = _TestPluginExtension(
        pluginId: 'alpha',
        displayName: 'Alpha',
        badgeLabel: 'V2',
        onOpenCallback: (machineId, plugin) {
          openedMachineId = machineId;
          openedPlugin = plugin;
        },
      );
      final extB = _TestPluginExtension(pluginId: 'beta', displayName: 'Beta');
      final extC = _TestPluginExtension(
        pluginId: 'gamma',
        displayName: 'Gamma',
      );

      final registry = PluginExtensionRegistry([extA, extB, extC]);
      final installedGamma = _installedPlugin(id: 'gamma', enabled: true);
      final installedBetaDisabled = _installedPlugin(
        id: 'beta',
        enabled: false,
      );
      final installedAlpha = _installedPlugin(id: 'alpha', enabled: true);
      final installedUnknown = _installedPlugin(id: 'other', enabled: true);

      final resolved = registry.resolveEnabled([
        installedGamma,
        installedBetaDisabled,
        installedUnknown,
        installedAlpha,
      ]);

      expect(resolved.length, 2);
      expect(resolved[0].extension, extA);
      expect(resolved[0].plugin, installedAlpha);
      expect(resolved[1].extension, extC);
      expect(resolved[1].plugin, installedGamma);

      expect(openedMachineId, isNull);
      expect(openedPlugin, isNull);
    });

    testWidgets('onOpen receives BuildContext, machineId, and plugin', (
      tester,
    ) async {
      String? openedMachine;
      String? openedPluginId;
      final ext = _TestPluginExtension(
        pluginId: 'greenlight',
        displayName: 'herdr-greenlight',
        onOpenCallback: (machineId, plugin) {
          openedMachine = machineId;
          openedPluginId = plugin.pluginId;
        },
      );
      final registry = PluginExtensionRegistry([ext]);
      final plugin = _installedPlugin(id: 'greenlight', enabled: true);
      final resolved = registry.resolveEnabled([plugin]).single;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              return ElevatedButton(
                onPressed: () => resolved.extension.onOpen(
                  context,
                  machineId: 'm1',
                  plugin: resolved.plugin,
                ),
                child: const Text('Open'),
              );
            },
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      expect(openedMachine, 'm1');
      expect(openedPluginId, 'greenlight');
    });
  });
}
