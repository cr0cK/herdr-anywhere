import 'package:material_ui/material_ui.dart';

import 'src/design_system/design_system.dart';

void main() {
  runApp(const MyApp());
}

/// Root application shell configured with [ThemeMode.system] and the
/// [HerdrTheme] token extension.
///
/// Temporary restriction (`SSH-P4`): feature screens (`Machines`,
/// `Add/Edit Machine`, `TOFU`/`Auth Check` modals, and `Diagnostics`) are
/// wired in `SSH-P5`.
class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'herdr-anywhere',
      theme: HerdrTheme.light(),
      darkTheme: HerdrTheme.dark(),
      themeMode: ThemeMode.system,
      themeAnimationDuration: Duration.zero,
      home: const _DesignSystemPlaceholderScreen(),
    );
  }
}

class _DesignSystemPlaceholderScreen extends StatelessWidget {
  const _DesignSystemPlaceholderScreen();

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    return HerdrScaffold(
      appBar: const HerdrAppBar(
        title: 'herdr-anywhere',
        subtitle: 'Tailscale SSH • Protocol 22',
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(HerdrSpacing.space16),
          child: HerdrCard(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const HerdrStatusPill(
                  tone: HerdrTone.neutral,
                  label: 'Design System Ready',
                ),
                const SizedBox(height: HerdrSpacing.space12),
                Text(
                  'Herdr Anywhere',
                  style: TextStyle(
                    color: tokens.fg,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: HerdrSpacing.space6),
                Text(
                  'Machine management screens will be wired in SSH-P5.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: tokens.muted, fontSize: 13),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
