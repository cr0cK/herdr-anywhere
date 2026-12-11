/// `NAV-P7` chrome of the `/hosts/manage` and `/keys` families (`NAV.md` §4.0):
/// header per screen, footers, Tailscale form, modals without badge, banners in
/// the gutter. Navigation-free: the screens are mounted directly.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/crypto/ssh_key_crypto_service.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/machines/key_detail_screen.dart';
import 'package:herdr_anywhere/src/machines/key_file_picker.dart';
import 'package:herdr_anywhere/src/machines/key_generate_screen.dart';
import 'package:herdr_anywhere/src/machines/key_import_screen.dart';
import 'package:herdr_anywhere/src/machines/keys_list_screen.dart';
import 'package:herdr_anywhere/src/machines/machines.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import 'harness_core.dart';

final class _NoPicker implements KeyFilePicker {
  @override
  Future<PickedKeyFile?> pick() async => null;
}

const _sizes = <Size>[
  Size(390, 780),
  Size(768, 1024),
  Size(844, 390),
  Size(1024, 768),
];

MachineProfile _machine(String id, String name, {AuthMode? authMode}) =>
    MachineProfile(
      keyId: authMode == AuthMode.privateKey ? _keyId : null,
      id: id,
      name: name,
      host: '$name.tail91a.ts.net',
      port: 22,
      username: 'alexis',
      authMode: authMode ?? AuthMode.tailscaleSsh,
      createdAt: DateTime.utc(2026, 11, 22),
    );

const _keyId = '33333333-3333-4333-8333-333333333333';
const _m1 = '11111111-1111-4111-8111-111111111111';
const _m2 = '22222222-2222-4222-8222-222222222222';

String _encode(List<MachineProfile> machines) => jsonEncode({
  'schemaVersion': 1,
  'machines': machines.map((m) => m.toJson()).toList(),
  'quarantined': const <Object?>[],
});

void _matrix(
  String name,
  Future<void> Function(WidgetTester tester, Size size, Brightness brightness)
  body,
) {
  for (final brightness in Brightness.values) {
    for (final size in _sizes) {
      testWidgets(
        '$name [${brightness.name} ${size.width.toInt()}x${size.height.toInt()}]',
        (tester) async {
          await tester.binding.setSurfaceSize(size);
          addTearDown(() => tester.binding.setSurfaceSize(null));
          await body(tester, size, brightness);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}

Future<void> _pump(
  WidgetTester tester,
  Widget home,
  Brightness brightness, {
  Map<String, WidgetBuilder> routes = const {},
  bool settle = true,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: brightness == Brightness.dark
          ? HerdrTheme.dark()
          : HerdrTheme.light(),
      home: home,
      routes: routes,
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<MachineUiHarness> _harness(
  WidgetTester tester, {
  List<MachineProfile> machines = const [],
  String? rawMachines,
}) async {
  final harness = MachineUiHarness(
    initialKv: {
      machinesStorageKey:
          ?(rawMachines ?? (machines.isEmpty ? null : _encode(machines))),
    },
  );
  addTearDown(harness.dispose);
  await harness.controller.initialize();
  return harness;
}

Finder _footerButton(String label) => find.descendant(
  of: find.byType(HerdrFooterBar),
  matching: find.text(label),
);

List<String> _footerLabels(WidgetTester tester) {
  final texts = find
      .descendant(of: find.byType(HerdrFooterBar), matching: find.byType(Text))
      .evaluate()
      .map((e) => (e.widget as Text).data!)
      .toList();
  return texts;
}

void _expectTitleCentered(WidgetTester tester, Size size, String title) {
  final center = tester.getCenter(find.text(title)).dx;
  expect(
    center,
    closeTo(size.width / 2, 1.0),
    reason:
        'the title is centered on the bar, not between differently wide cells',
  );
}

void _expectFooterPinned(WidgetTester tester, Size size) {
  expect(tester.getRect(find.byType(HerdrFooterBar)).bottom, size.height);
}

MachinesScreen _machinesScreen(
  MachineUiHarness harness, {
  VoidCallback? onOpenFeed,
  MachinesTriageOpener? onOpenTriage,
}) => MachinesScreen(
  controller: harness.controller,
  onOpenFeed: onOpenFeed,
  onOpenTriage: onOpenTriage,
);

void main() {
  group('/hosts/manage header', () {
    _matrix(
      'SSH-EMPTY: title MANAGE HOSTS (0) alone, no back, no !N, no count bar',
      (tester, size, brightness) async {
        final harness = await _harness(tester);
        await _pump(
          tester,
          _machinesScreen(harness, onOpenFeed: () {}),
          brightness,
        );

        expect(find.text('MANAGE HOSTS (0)'), findsOneWidget);
        expect(find.byType(HerdrBackButton), findsNothing);
        expect(find.byType(HerdrPopoverButton), findsNothing);
        expect(find.byType(HerdrBarTitle), findsOneWidget);
        _expectTitleCentered(tester, size, 'MANAGE HOSTS (0)');
        // The retired top-bar buttons and telemetry bar are gone.
        expect(find.text('KEYS'), findsNothing);
        expect(find.text('+ ADD'), findsNothing);
        expect(find.text('RECONNECT'), findsNothing);
        expect(
          find.text('TAILSCALE SSH · PASSWORD · KEY │ PROTOCOL 22'),
          findsNothing,
        );
        expect(find.text('MULTI-AUTH'), findsNothing);
        expect(find.text('NO HOSTS'), findsOneWidget);
        expect(find.text('Connect a Herdr host'), findsOneWidget);
      },
    );

    _matrix('SSH-EMPTY footer: SSH KEYS + + ADD HOST, pinned, ADD only there', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await _harness(tester);
      await _pump(tester, _machinesScreen(harness), brightness);

      expect(_footerLabels(tester), ['SSH KEYS', '+ ADD HOST']);
      expect(
        find.text('+ ADD HOST'),
        findsOneWidget,
        reason: 'never duplicated',
      );
      _expectFooterPinned(tester, size);
      expect(find.text('CLEAR SECRETS (1)'), findsNothing);
    });

    _matrix(
      'with hosts and a feed: back first, MANAGE HOSTS (n) centered, !0',
      (tester, size, brightness) async {
        final harness = await _harness(
          tester,
          machines: [
            _machine(_m1, 'mbp'),
            _machine(_m2, 'homelab-with-a-long-name'),
          ],
        );
        var feedOpened = 0;
        await _pump(
          tester,
          _machinesScreen(harness, onOpenFeed: () => feedOpened++),
          brightness,
        );

        expect(find.text('MANAGE HOSTS (2)'), findsOneWidget);
        final back = find.byType(HerdrBackButton);
        expect(back, findsOneWidget);
        expect(tester.getTopLeft(back).dx, 0, reason: 'back is the first cell');
        expect(
          find.descendant(of: back, matching: find.byType(Text)),
          findsNothing,
          reason: 'the back cell carries no label',
        );
        expect(find.text('!0'), findsOneWidget);
        expect(find.text('‹ FEED'), findsNothing);
        _expectTitleCentered(tester, size, 'MANAGE HOSTS (2)');

        await tester.tap(back);
        await tester.pumpAndSettle();
        expect(feedOpened, 1);
      },
    );

    _matrix('without a feed to open: no back and no !N', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await _harness(tester, machines: [_machine(_m1, 'mbp')]);
      await _pump(tester, _machinesScreen(harness), brightness);

      expect(find.text('MANAGE HOSTS (1)'), findsOneWidget);
      expect(find.byType(HerdrBackButton), findsNothing);
      expect(find.byType(HerdrPopoverButton), findsNothing);
      _expectTitleCentered(tester, size, 'MANAGE HOSTS (1)');
    });

    _matrix('storage corrupt hides back and !N even with a feed callback', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await _harness(tester, rawMachines: '{not valid json');
      await _pump(
        tester,
        _machinesScreen(harness, onOpenFeed: () {}),
        brightness,
      );

      expect(find.byType(HerdrBackButton), findsNothing);
      expect(find.byType(HerdrPopoverButton), findsNothing);
      expect(find.text('Saved machine store is corrupted'), findsOneWidget);
    });

    _matrix('!N opens NAV-TRIAGE with this header and the !N tab open', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await _harness(tester, machines: [_machine(_m1, 'mbp')]);
      MachinesHeaderBuilder? topBar;
      final cells = <MachinesHeaderCell>[];
      var feedOpened = 0;
      await _pump(
        tester,
        _machinesScreen(
          harness,
          onOpenFeed: () => feedOpened++,
          onOpenTriage: (context, builder) async => topBar = builder,
        ),
        brightness,
      );
      expect(
        tester.widget<HerdrPopoverButton>(find.byType(HerdrPopoverButton)).open,
        isFalse,
      );

      await tester.tap(find.text('!0'));
      await tester.pumpAndSettle();
      expect(topBar, isNotNull, reason: 'the root app opens the sheet');

      // The backdrop header the sheet draws: same cells, `!N` joined.
      await _pump(
        tester,
        Builder(
          builder: (context) => Align(
            alignment: Alignment.topCenter,
            child: Material(
              child: topBar!(context, triageOpen: true, onCell: cells.add),
            ),
          ),
        ),
        brightness,
      );
      expect(find.byType(HerdrBackButton), findsOneWidget);
      expect(find.text('MANAGE HOSTS (1)'), findsOneWidget);
      expect(
        tester.widget<HerdrPopoverButton>(find.byType(HerdrPopoverButton)).open,
        isTrue,
      );
      // Over the sheet every cell reports instead of acting.
      await tester.tap(find.byType(HerdrBackButton));
      await tester.tap(find.text('!0'));
      expect(cells, [MachinesHeaderCell.back, MachinesHeaderCell.triage]);
      expect(feedOpened, 0);
    });
  });

  group('/hosts/manage footer', () {
    _matrix('CLEAR SECRETS (n) follows secretCount live: 0 -> 1 -> 2 -> 1', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await _harness(
        tester,
        machines: [_machine(_m1, 'mbp'), _machine(_m2, 'homelab')],
      );
      final cache = harness.coordinator.sessionCredentialCache;
      // A disk-passphrase bypass flag alone is not a secret: no button.
      cache.bypassDiskPassphrase('key-1');
      await _pump(
        tester,
        _machinesScreen(harness, onOpenFeed: () {}),
        brightness,
      );
      expect(find.textContaining('CLEAR SECRETS'), findsNothing);
      expect(_footerLabels(tester), ['RECONNECT', 'SSH KEYS', '+ ADD HOST']);

      cache.setMachinePassword(_m1, 'pw');
      await tester.pumpAndSettle();
      expect(_footerLabels(tester), [
        'CLEAR SECRETS (1)',
        'RECONNECT',
        'SSH KEYS',
        '+ ADD HOST',
      ]);

      cache.setKeyPassphrase('key-1', 'pp');
      await tester.pumpAndSettle();
      expect(find.text('CLEAR SECRETS (2)'), findsOneWidget);

      cache.clearMachinePassword(_m1);
      await tester.pumpAndSettle();
      expect(find.text('CLEAR SECRETS (1)'), findsOneWidget);

      // 4 buttons take 2 rows, pinned at the bottom.
      Rect button(String label) => tester.getRect(
        find.ancestor(
          of: _footerButton(label),
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        ),
      );
      final clear = button('CLEAR SECRETS (1)');
      final reconnect = button('RECONNECT');
      final keys = button('SSH KEYS');
      final add = button('+ ADD HOST');
      bool sameRow(Rect a, Rect b) => a.top < b.bottom && b.top < a.bottom;
      expect(sameRow(clear, reconnect), isTrue);
      expect(sameRow(keys, add), isTrue);
      expect(sameRow(reconnect, keys), isFalse, reason: '4 buttons, 2 rows');
      expect(keys.top, greaterThan(reconnect.bottom - 1));
      _expectFooterPinned(tester, size);
      expect(find.text('SESSION SECRETS IN RAM'), findsNothing);
      expect(find.text('CLEAR SESSION SECRETS'), findsNothing);
    });

    _matrix('CLEAR SECRETS clears the RAM cache and the button goes away', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await _harness(tester, machines: [_machine(_m1, 'mbp')]);
      final cache = harness.coordinator.sessionCredentialCache
        ..setMachinePassword(_m1, 'pw')
        ..bypassDiskPassphrase('key-1');
      await _pump(tester, _machinesScreen(harness), brightness);

      await tester.tap(find.text('CLEAR SECRETS (1)'));
      await tester.pumpAndSettle();
      expect(cache.secretCount, 0);
      expect(find.textContaining('CLEAR SECRETS'), findsNothing);
    });

    _matrix('SSH-EMPTY shows CLEAR SECRETS while a key passphrase is cached', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await _harness(tester);
      harness.coordinator.sessionCredentialCache.setKeyPassphrase('k', 'pp');
      await _pump(tester, _machinesScreen(harness), brightness);

      expect(_footerLabels(tester), [
        'CLEAR SECRETS (1)',
        'SSH KEYS',
        '+ ADD HOST',
      ]);
    });

    _matrix('SSH KEYS opens /keys and + ADD HOST opens NEW HOST', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await _harness(tester, machines: [_machine(_m1, 'mbp')]);
      await _pump(
        tester,
        _machinesScreen(harness),
        brightness,
        routes: {
          '/keys': (_) => KeysListScreen(controller: harness.controller),
        },
      );
      await tester.tap(find.text('SSH KEYS'));
      await tester.pumpAndSettle();
      expect(find.text('SSH KEYS (0)'), findsOneWidget);
      await tester.tap(find.byType(HerdrBackButton));
      await tester.pumpAndSettle();

      await tester.tap(find.text('+ ADD HOST'));
      await tester.pumpAndSettle();
      expect(find.text('NEW HOST'), findsOneWidget);
    });

    _matrix('host rows end in a row chevron, not a glyph', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await _harness(tester, machines: [_machine(_m1, 'mbp')]);
      await _pump(tester, _machinesScreen(harness), brightness);
      expect(find.byType(HerdrRowChevron), findsOneWidget);
      expect(find.text('▸'), findsNothing);
    });
  });

  group('banners in the gutter', () {
    _matrix('storage banner has a 12dp margin on every side', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await _harness(tester, rawMachines: '{not valid json');
      await _pump(tester, _machinesScreen(harness), brightness);

      final banner = find.byType(HerdrBanner);
      expect(banner, findsOneWidget);
      expect(tester.widget<HerdrBanner>(banner).inset, 12);
      final outer = tester.getRect(banner);
      final box = tester.getRect(
        find.descendant(of: banner, matching: find.byType(Container)).first,
      );
      expect(box.left - outer.left, 12);
      expect(outer.right - box.right, 12);
      expect(box.top - outer.top, 12);
      expect(outer.bottom - box.bottom, 12);
      expect(
        outer.left,
        0,
        reason: 'never full-bleed: the gutter is the inset',
      );
      expect(outer.width, size.width);
    });
  });

  group('/keys family', () {
    late ParsedSshKey plain;
    setUpAll(() async {
      plain = await const SshKeyCryptoService().generateEd25519();
    });

    Future<MachineUiHarness> keysHarness(
      WidgetTester tester, {
      int keys = 0,
    }) async {
      final harness = MachineUiHarness();
      addTearDown(harness.dispose);
      await harness.controller.initialize();
      for (var i = 0; i < keys; i++) {
        await harness.controller.saveNewKey(
          name: 'key-$i',
          key: plain,
          origin: SshKeyOrigin.importedPaste,
        );
      }
      return harness;
    }

    _matrix('SSH KEYS (n) header, footer IMPORT KEY + + GENERATE KEY', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await tester.runAsync(() => keysHarness(tester, keys: 2));
      await _pump(
        tester,
        KeysListScreen(controller: harness!.controller),
        brightness,
      );

      expect(find.text('SSH KEYS (2)'), findsOneWidget);
      expect(find.byType(HerdrBackButton), findsOneWidget);
      _expectTitleCentered(tester, size, 'SSH KEYS (2)');
      expect(_footerLabels(tester), ['IMPORT KEY', '+ GENERATE KEY']);
      _expectFooterPinned(tester, size);
      expect(find.text('IMPORT'), findsNothing);
      expect(find.text('GENERATE'), findsNothing);
      expect(find.byType(HerdrRowChevron), findsNWidgets(2));
      expect(find.text('›'), findsNothing);
    });

    _matrix('empty vault with a cached password keeps CLEAR SECRETS (n)', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await tester.runAsync(() => keysHarness(tester));
      harness!.coordinator.sessionCredentialCache.setMachinePassword(_m1, 'pw');
      await _pump(
        tester,
        KeysListScreen(controller: harness.controller),
        brightness,
      );

      expect(find.text('SSH KEYS (0)'), findsOneWidget);
      expect(find.text('NO KEYS'), findsOneWidget);
      expect(_footerLabels(tester), [
        'CLEAR SECRETS (1)',
        'IMPORT KEY',
        '+ GENERATE KEY',
      ]);
      expect(find.text('GENERATE ED25519 KEY'), findsNothing);
    });

    _matrix('empty vault without secrets: no CLEAR SECRETS', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await tester.runAsync(() => keysHarness(tester));
      await _pump(
        tester,
        KeysListScreen(controller: harness!.controller),
        brightness,
      );
      expect(_footerLabels(tester), ['IMPORT KEY', '+ GENERATE KEY']);
    });

    for (final locked in [false, true]) {
      _matrix(
        '${locked ? 'locked' : 'corrupt'} vault: no count, CLEAR SECRETS only, gutter banner',
        (tester, size, brightness) async {
          final harness = MachineUiHarness(
            initialKv: {if (!locked) keysStorageKey: '{corrupt'},
          );
          addTearDown(harness.dispose);
          if (locked) {
            harness.kvStore.simulatedKeyReadErrors[keysStorageKey] =
                PlatformException(code: 'keystore locked');
          }
          await harness.controller.initialize();
          harness.coordinator.sessionCredentialCache.setKeyPassphrase(
            'k',
            'pp',
          );
          await _pump(
            tester,
            KeysListScreen(controller: harness.controller),
            brightness,
          );

          expect(find.text('SSH KEYS'), findsOneWidget);
          expect(find.textContaining('SSH KEYS ('), findsNothing);
          expect(_footerLabels(tester), ['CLEAR SECRETS (1)']);
          expect(find.text('IMPORT KEY'), findsNothing);
          final banner = find.byType(HerdrBanner);
          expect(tester.widget<HerdrBanner>(banner).inset, 12);
          expect(
            tester
                .getRect(
                  find
                      .descendant(of: banner, matching: find.byType(Container))
                      .first,
                )
                .left,
            (size.width - (size.width > 720 ? 720 : size.width)) / 2 + 12,
          );
        },
      );
    }

    _matrix('GENERATE / IMPORT / DETAIL titles and footer actions', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await tester.runAsync(() => keysHarness(tester, keys: 1));
      final controller = harness!.controller;
      await _pump(
        tester,
        KeyGenerateScreen(controller: controller),
        brightness,
      );
      expect(find.text('GENERATE ED25519'), findsOneWidget);
      _expectTitleCentered(tester, size, 'GENERATE ED25519');
      expect(_footerLabels(tester), ['GENERATE KEY']);

      await _pump(
        tester,
        KeyImportScreen(controller: controller, picker: _NoPicker()),
        brightness,
      );
      expect(find.text('IMPORT KEY'), findsOneWidget);
      expect(find.text('IMPORT SSH KEY'), findsNothing);
      expect(_footerLabels(tester), ['VERIFY & SAVE KEY']);

      final key = controller.keyLoad.keys.single;
      await _pump(
        tester,
        KeyDetailScreen(controller: controller, keyId: key.id),
        brightness,
      );
      expect(find.text('KEY: key-0'), findsOneWidget);
      expect(find.byType(HerdrBackButton), findsOneWidget);
      expect(find.text('‹ KEYS'), findsNothing);
    });
  });

  group('forms', () {
    _matrix('Tailscale form: NEW HOST, no Port, no Method, no tag', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await _harness(tester);
      await _pump(
        tester,
        MachineFormScreen(controller: harness.controller),
        brightness,
      );

      expect(find.text('NEW HOST'), findsOneWidget);
      _expectTitleCentered(tester, size, 'NEW HOST');
      expect(find.byType(HerdrBackButton), findsOneWidget);
      expect(find.text('Port'), findsNothing);
      expect(find.text('Tailscale Method'), findsNothing);
      expect(find.text('FIXED'), findsNothing);
      expect(find.text('Tailscale SSH (Keyless)'), findsNothing);
      expect(find.text('SSH Username'), findsOneWidget);
      expect(find.byType(HerdrReadOnlyBadge), findsNothing);
      expect(find.text('‹ HOSTS'), findsNothing);
    });

    _matrix('PASSWORD and KEY modes bring Port back', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await _harness(tester);
      await _pump(
        tester,
        MachineFormScreen(controller: harness.controller),
        brightness,
      );

      await tester.tap(find.text('PASSWORD'));
      await tester.pumpAndSettle();
      expect(find.text('Port'), findsOneWidget);
      await tester.tap(find.text('KEY'));
      await tester.pumpAndSettle();
      expect(find.text('Port'), findsOneWidget);
      expect(find.text('MANAGE KEYS'), findsOneWidget);
      expect(find.text('MANAGE KEYS →'), findsNothing);
      await tester.tap(find.text('TAILSCALE'));
      await tester.pumpAndSettle();
      expect(find.text('Port'), findsNothing);
    });

    _matrix('Tailscale save still stores port 22 + keyless method + hint', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await _harness(tester);
      await _pump(
        tester,
        MachineFormScreen(controller: harness.controller),
        brightness,
      );
      Finder field(String label) => find.descendant(
        of: find.widgetWithText(HerdrTextField, label),
        matching: find.byType(EditableText),
      );
      await tester.enterText(field('Display Name'), 'Mac Studio');
      await tester.enterText(field('Tailscale Host'), '8.8.8.8');
      await tester.enterText(field('SSH Username'), 'alexis');
      await tester.pumpAndSettle();
      expect(find.text(tailscaleHostWarningHint), findsOneWidget);

      await tester.enterText(field('Tailscale Host'), 'studio.tail91a.ts.net');
      await tester.pumpAndSettle();
      expect(find.text(tailscaleHostWarningHint), findsNothing);
      await tester.ensureVisible(find.byType(HerdrSwitch));
      await tester.tap(find.byType(HerdrSwitch)); // auto-connect off
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'SAVE'));
      await tester.pumpAndSettle();

      final saved = (await harness.machineRepo.load()).machines.single;
      expect(saved.port, 22);
      expect(saved.authMode, AuthMode.tailscaleSsh);
      expect(saved.hostPortKey, 'studio.tail91a.ts.net:22');
      expect(saved.keyId, isNull);
    });

    _matrix('EDIT: <name> title', (tester, size, brightness) async {
      final existing = _machine(_m1, 'mbp');
      final harness = await _harness(tester, machines: [existing]);
      await _pump(
        tester,
        MachineFormScreen(
          controller: harness.controller,
          existingProfile: existing,
        ),
        brightness,
      );
      expect(find.text('EDIT: mbp'), findsOneWidget);
      _expectTitleCentered(tester, size, 'EDIT: mbp');
    });
  });

  group('Host Details', () {
    _matrix('title is the host name, back only, no status pill and no FEED ›', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await _harness(tester, machines: [_machine(_m1, 'mbp')]);
      await _pump(
        tester,
        MachineDiagnosticsScreen(
          controller: harness.controller,
          machineId: _m1,
        ),
        brightness,
      );
      expect(find.text('mbp'), findsWidgets);
      expect(find.byType(HerdrBarTitle), findsOneWidget);
      expect(
        tester.widget<HerdrBarTitle>(find.byType(HerdrBarTitle)).text,
        'mbp',
      );
      _expectTitleCentered(tester, size, 'mbp');
      expect(find.byType(HerdrBackButton), findsOneWidget);
      expect(find.text('‹ HOSTS'), findsNothing);
      expect(find.text('FEED ›'), findsNothing);
      expect(find.text('KEY VAULT'), findsNothing);
      // Disconnected: EDIT PROFILE + CONNECT (primary last), no OPEN FEED.
      expect(_footerLabels(tester), ['EDIT PROFILE', 'CONNECT']);
    });

    _matrix('machine == null falls back to HOST DETAILS', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await _harness(tester);
      await _pump(
        tester,
        MachineDiagnosticsScreen(
          controller: harness.controller,
          machineId: _m1,
        ),
        brightness,
        settle: false,
      );
      expect(find.text('HOST DETAILS'), findsOneWidget);
      expect(find.byType(HerdrBackButton), findsOneWidget);
    });

    _matrix(
      'connected: 4-button footer with OPEN FEED last, inline KEY VAULT for key hosts',
      (tester, size, brightness) async {
        final host = _machine(_m1, 'prod', authMode: AuthMode.privateKey);
        final harness = await _harness(tester, machines: [host]);
        var opened = 0;
        harness.gateway.emitState(
          const MachineTransportState(
            machineId: _m1,
            phase: ConnectionPhase.connected,
            intent: ConnectionIntent.manualActive,
            serverVersion: '0.9.0',
          ),
        );
        await _pump(
          tester,
          MachineDiagnosticsScreen(
            controller: harness.controller,
            machineId: _m1,
            onOpenFeedForHost: (_) => opened++,
          ),
          brightness,
        );
        await tester.pumpAndSettle();

        expect(_footerLabels(tester), [
          'DISCONNECT',
          'PING NOW',
          'EDIT PROFILE',
          'OPEN FEED',
        ]);
        final inline = find.widgetWithText(HerdrInlineCliButton, 'KEY VAULT');
        expect(inline, findsOneWidget);
        expect(
          tester.widget<HerdrInlineCliButton>(inline).icon,
          HerdrIconName.caretRight,
        );
        expect(
          tester.widget<HerdrInlineCliButton>(inline).variant,
          HerdrInlineCliButtonVariant.accent,
        );
        // It sits in the Auth Mode value cell.
        final authRow = find.ancestor(
          of: find.text('Auth Mode'),
          matching: find.byType(IntrinsicHeight),
        );
        expect(
          find.descendant(of: authRow.first, matching: inline),
          findsOneWidget,
        );
        _expectFooterPinned(tester, size);

        await tester.tap(find.text('OPEN FEED'));
        await tester.pumpAndSettle();
        expect(opened, 1);
      },
    );

    _matrix('connected key host: kit rows, KEY VAULT opens /keys', (
      tester,
      size,
      brightness,
    ) async {
      final host = _machine(_m1, 'prod', authMode: AuthMode.privateKey);
      final harness = await _harness(tester, machines: [host]);
      harness.gateway.emitState(
        const MachineTransportState(
          machineId: _m1,
          phase: ConnectionPhase.connected,
          intent: ConnectionIntent.manualActive,
          lastPingRtt: Duration(milliseconds: 21),
          activeRpcCount: 6,
          queuedRpcCount: 2,
        ),
      );
      await _pump(
        tester,
        MachineDiagnosticsScreen(
          controller: harness.controller,
          machineId: _m1,
        ),
        brightness,
        routes: {'/keys': (_) => const Scaffold(body: Text('KEYS ROUTE'))},
      );
      await tester.pumpAndSettle();
      expect(find.text('CONNECTED'), findsOneWidget);
      expect(find.text('Channels'), findsOneWidget);
      expect(find.textContaining('CH2 24 kinds'), findsOneWidget);
      // SSH.md 7.4 diagnostics contract: capabilities, queue and keepalive stay.
      expect(find.text('Capabilities'), findsOneWidget);
      expect(find.text('Keepalive'), findsOneWidget);
      expect(find.textContaining('RPC 6/6 (2 queued)'), findsOneWidget);
      // SSH.md 7.4 order: Server (with capabilities) before Auth.
      double top(String t) => tester.getTopLeft(find.text(t)).dy;
      expect(top('Server'), lessThan(top('Capabilities')));
      expect(top('Capabilities'), lessThan(top('Auth Mode')));
      // Ping RTT reads like the other plain values.
      double size(String t) =>
          tester.widget<Text>(find.text(t)).style!.fontSize!;
      expect(size('21 ms'), size('herdr (proto 22)'));
      // No invented version when the server reported none.
      expect(find.text('herdr (proto 22)'), findsOneWidget);
      expect(find.textContaining('0.9.0'), findsNothing);
      await tester.tap(find.widgetWithText(HerdrInlineCliButton, 'KEY VAULT'));
      await tester.pumpAndSettle();
      expect(find.text('KEYS ROUTE'), findsOneWidget);
    });

    _matrix('awaitingCredential key host: no OPEN KEY VAULT (NAV.md 4.0)', (
      tester,
      size,
      brightness,
    ) async {
      final host = _machine(_m1, 'prod', authMode: AuthMode.privateKey);
      final harness = await _harness(tester, machines: [host]);
      harness.gateway.emitState(
        const MachineTransportState(
          machineId: _m1,
          phase: ConnectionPhase.awaitingCredential,
          intent: ConnectionIntent.manualActive,
        ),
      );
      await _pump(
        tester,
        MachineDiagnosticsScreen(
          controller: harness.controller,
          machineId: _m1,
        ),
        brightness,
      );
      await tester.pumpAndSettle();
      expect(_footerLabels(tester), ['CANCEL', 'EDIT PROFILE', 'UNLOCK']);
    });

    _matrix('connected without a feed hook: no OPEN FEED', (
      tester,
      size,
      brightness,
    ) async {
      final harness = await _harness(tester, machines: [_machine(_m1, 'mbp')]);
      harness.gateway.emitState(
        const MachineTransportState(
          machineId: _m1,
          phase: ConnectionPhase.connected,
          intent: ConnectionIntent.manualActive,
          serverVersion: '0.9.0',
        ),
      );
      await _pump(
        tester,
        MachineDiagnosticsScreen(
          controller: harness.controller,
          machineId: _m1,
        ),
        brightness,
      );
      await tester.pumpAndSettle();
      expect(_footerLabels(tester), ['DISCONNECT', 'PING NOW', 'EDIT PROFILE']);
      expect(find.text('KEY VAULT'), findsNothing, reason: 'not a key host');
    });
  });

  group('modals carry no badge', () {
    _matrix('confirm modal: no badge, status in Semantics', (
      tester,
      size,
      brightness,
    ) async {
      await _pump(
        tester,
        Builder(
          builder: (context) => Center(
            child: HerdrPrimaryButton(
              label: 'OPEN',
              onPressed: () => unawaited(
                showHerdrConfirmModal(
                  context: context,
                  title: 'Reset Known Hosts?',
                  message: 'Wipe it.',
                  confirmLabel: 'Reset',
                  semanticLabel: 'Irreversible: reset known hosts',
                ),
              ),
            ),
          ),
        ),
        brightness,
      );
      await tester.tap(find.text('OPEN'));
      await tester.pumpAndSettle();

      expect(find.text('Reset Known Hosts?'), findsOneWidget);
      expect(find.text('IRREVERSIBLE'), findsNothing);
      expect(find.byType(HerdrStatusPill), findsNothing);
      expect(
        find.bySemanticsLabel('Irreversible: reset known hosts'),
        findsOneWidget,
      );
    });
  });

  group('/hosts/manage CLEAR SECRETS', () {
    testWidgets('is disabled while the clear runs, then shows the result', (
      tester,
    ) async {
      final harness = await _harness(tester);
      harness.pool.sessionCredentialCache.setMachinePassword('m', 'pw');
      final gate = Completer<void>();
      await _pump(
        tester,
        MachinesScreen(
          controller: harness.controller,
          clearSecretsOverride: () => gate.future,
        ),
        Brightness.dark,
      );
      final button = find.widgetWithText(
        HerdrSecondaryButton,
        'CLEAR SECRETS (1)',
      );
      expect(tester.widget<HerdrSecondaryButton>(button).onPressed, isNotNull);
      await tester.tap(button);
      await tester.pump();
      expect(tester.widget<HerdrSecondaryButton>(button).onPressed, isNull);
      gate.complete();
      await tester.pumpAndSettle();
      expect(tester.widget<HerdrSecondaryButton>(button).onPressed, isNotNull);
    });

    testWidgets(
      'a second activation before the rebuild starts no second clear',
      (tester) async {
        final harness = await _harness(tester);
        harness.pool.sessionCredentialCache.setMachinePassword('m', 'pw');
        final gate = Completer<void>();
        var calls = 0;
        await _pump(
          tester,
          MachinesScreen(
            controller: harness.controller,
            clearSecretsOverride: () {
              calls++;
              return gate.future;
            },
          ),
          Brightness.dark,
        );
        final onPressed = tester
            .widget<HerdrSecondaryButton>(
              find.widgetWithText(HerdrSecondaryButton, 'CLEAR SECRETS (1)'),
            )
            .onPressed!;
        onPressed();
        onPressed(); // same frame: the button has not rebuilt as disabled yet
        expect(calls, 1);
        gate.complete();
        await tester.pumpAndSettle();
      },
    );

    testWidgets('a failing clear shows the storage-action banner', (
      tester,
    ) async {
      final harness = await _harness(tester);
      harness.pool.sessionCredentialCache.setMachinePassword('m', 'pw');
      await _pump(
        tester,
        MachinesScreen(
          controller: harness.controller,
          clearSecretsOverride: () async => throw StateError('keychain'),
        ),
        Brightness.dark,
      );
      await tester.tap(find.text('CLEAR SECRETS (1)'));
      await tester.pumpAndSettle();
      expect(find.text('Storage action failed'), findsOneWidget);
      expect(find.text('Could not clear session secrets.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
