import 'package:material_ui/material_ui.dart';

import '../design_system/design_system.dart';
import '../navigation/feed_presentation.dart';
import 'terminal_output.dart';
import 'terminal_settings.dart';
import 'terminal_viewport.dart';

class PaneTerminal extends StatefulWidget {
  const PaneTerminal({
    super.key,
    required this.args,
    required this.settings,
    this.parser = parseTerminalOutput,
  });

  final PaneTerminalSlotArgs args;
  final TerminalSettings settings;
  final TerminalParser parser;

  @override
  State<PaneTerminal> createState() => _PaneTerminalState();
}

class _PaneTerminalState extends State<PaneTerminal> {
  late TerminalOutput _output;

  TerminalMode get _mode => widget.settings.modeFor(
    widget.args.key,
    agent: widget.args.agent != null,
  );

  @override
  void initState() {
    super.initState();
    _attach();
  }

  void _attach() {
    final args = widget.args;
    _output = TerminalOutput(
      key: args.key,
      session: args.sessionStore,
      transport: args.transportPool,
      coordinator: args.coordinator,
      isLive: () => widget.args.isLiveTarget?.call() ?? false,
      mode: _mode,
      parser: widget.parser,
    )..addListener(_outputChanged);
    args.visibilityChanges?.addListener(_output.sync);
    args.readStatus?.retry = _retry;
    widget.settings.addListener(_settingsChanged);
    _syncAfterBuild();
  }

  void _retry() => _output.refresh();

  void _syncAfterBuild() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _output.sync();
    });
  }

  void _settingsChanged() {
    _output.setMode(_mode);
    setState(() {});
  }

  void _outputChanged() {
    widget.args.readStatus?.update(
      error: _output.error,
      hasOutput: _output.document != null,
    );
    setState(() {});
  }

  @override
  void didUpdateWidget(PaneTerminal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.args.key != widget.args.key ||
        oldWidget.args.transportPool != widget.args.transportPool ||
        oldWidget.args.sessionStore != widget.args.sessionStore ||
        oldWidget.args.coordinator != widget.args.coordinator ||
        oldWidget.args.visibilityChanges != widget.args.visibilityChanges ||
        oldWidget.settings != widget.settings) {
      _detach(oldWidget);
      _attach();
    } else {
      _syncAfterBuild();
    }
  }

  void _detach(PaneTerminal previous) {
    previous.settings.removeListener(_settingsChanged);
    previous.args.visibilityChanges?.removeListener(_output.sync);
    previous.args.readStatus?.retry = null;
    _output.dispose();
  }

  @override
  Widget build(BuildContext context) => TerminalViewport(
    key: ValueKey(widget.args.key),
    document: _output.document,
    mode: _output.mode,
    textSize: widget.settings.fontSize,
    inline: widget.args.isMultiOpen,
    onFontSizeChanged: widget.settings.finishPinch,
    onHistoryTop: _output.growHistory,
    onSelectionChanged: _output.setSelecting,
    onSwipePrevious: widget.args.onSwipePrevious,
    onSwipeNext: widget.args.onSwipeNext,
  );

  @override
  void dispose() {
    _detach(widget);
    super.dispose();
  }
}

class PaneTerminalModeCell extends StatelessWidget {
  const PaneTerminalModeCell({
    super.key,
    required this.args,
    required this.settings,
  });

  final PaneTerminalSlotArgs args;
  final TerminalSettings settings;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: settings,
    builder: (context, _) => HerdrTopBarIconCell(
      icon: HerdrIconName.raw,
      selected:
          settings.modeFor(args.key, agent: args.agent != null) ==
          TerminalMode.raw,
      semanticLabel: 'RAW terminal',
      onPressed: () => settings.toggle(args.key),
    ),
  );
}
