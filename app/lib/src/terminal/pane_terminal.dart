import 'package:material_ui/material_ui.dart';

import '../design_system/design_system.dart';
import '../navigation/feed_presentation.dart';
import 'terminal_input.dart';
import 'terminal_keys.dart';
import 'terminal_output.dart';
import 'terminal_prompt.dart';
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
  late PaneTerminalInput _input;
  late TextEditingController _draft;
  late int _sentCount;
  bool _visible = false;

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
    _input = widget.settings.inputFor(
      args.key,
      args.sessionStore,
      args.transportPool,
    );
    _input.addListener(_inputChanged);
    _draft = TextEditingController(text: _input.draft);
    _sentCount = _input.sentCount;
    _output = TerminalOutput(
      key: args.key,
      session: args.sessionStore,
      transport: args.transportPool,
      coordinator: args.coordinator,
      isLive: () => widget.args.isLiveTarget?.call() ?? false,
      mode: _mode,
      parser: widget.parser,
    )..addListener(_outputChanged);
    args.visibilityChanges?.addListener(_visibilityChanged);
    args.readStatus?.retry = _retry;
    widget.settings.addListener(_settingsChanged);
    _syncAfterBuild();
  }

  void _retry() => _output.refresh();

  void _syncAfterBuild() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _visibilityChanged();
    });
  }

  void _visibilityChanged() {
    final visible = widget.args.isVisibleTarget?.call() ?? true;
    if (visible != _visible) {
      _visible = visible;
      if (visible) {
        _input.attachView();
      } else {
        _input.detachView();
        setState(() {});
      }
    }
    _output.sync();
  }

  void _settingsChanged() {
    _output.setMode(_mode);
    setState(() {});
  }

  void _inputChanged() {
    final text = _input.draft;
    if (_draft.text != text) {
      _draft.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    }
    if (_sentCount != _input.sentCount) {
      _sentCount = _input.sentCount;
      _output.refresh();
    }
    setState(() {});
  }

  void _outputChanged() {
    _input.observePrompt(_output.latestPrompt);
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
    previous.args.visibilityChanges?.removeListener(_visibilityChanged);
    previous.args.readStatus?.retry = null;
    _output.dispose();
    _input.removeListener(_inputChanged);
    if (_visible) _input.detachView();
    _visible = false;
    _draft.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final args = widget.args;
    final inline = args.isMultiOpen;
    final compact = args.isLandscape;
    final keyboardLandscape = compact && args.keyboardOpen;
    final enabled = _input.enabled;
    final drawerOpen = widget.settings.drawerOpen && !keyboardLandscape;
    final prompt = _input.blocked ? _output.displayedPrompt : null;
    final viewport = TerminalViewport(
      key: ValueKey(args.key),
      document: _output.document,
      mode: _output.mode,
      textSize: widget.settings.fontSize,
      inline: inline,
      tailRequest: _sentCount,
      onFontSizeChanged: widget.settings.finishPinch,
      onHistoryTop: _output.growHistory,
      onSelectionChanged: _output.setSelecting,
      onSwipePrevious: args.onSwipePrevious,
      onSwipeNext: args.onSwipeNext,
    );
    final failure = _input.failure;
    return Column(
      mainAxisSize: inline ? MainAxisSize.min : MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (inline) Flexible(child: viewport) else Expanded(child: viewport),
        if (failure != null) _failureBanner(failure, inline: inline),
        if (prompt != null) _replies(prompt, compact: compact),
        if (!inline) ...[
          HerdrKeyRow(
            kind: HerdrKeyRowKind.keys,
            compact: compact,
            chips: _keyChips(terminalKeyRow, compact: compact),
            more: HerdrKeyChip(
              label: terminalMoreLegend,
              selected: drawerOpen,
              compact: compact,
              onPressed: enabled
                  ? () {
                      if (!keyboardLandscape) widget.settings.toggleDrawer();
                    }
                  : null,
            ),
          ),
          if (drawerOpen)
            HerdrKeyRow(
              kind: HerdrKeyRowKind.drawer,
              compact: compact,
              chips: _keyChips(terminalKeyDrawer, compact: compact),
            ),
          TerminalComposerBar(
            controller: _draft,
            onChanged: _input.edit,
            onSend: enabled && _input.draft.trim().isNotEmpty
                ? _input.sendDraft
                : null,
            enabled: enabled,
            sending: _input.sendingDraft,
            compact: compact,
            twoLines: keyboardLandscape,
          ),
        ],
      ],
    );
  }

  Widget _failureBanner(TerminalSendFailure failure, {required bool inline}) {
    final notSent = failure == TerminalSendFailure.notSent;
    final retry = notSent && _input.hasRetry;
    return Padding(
      padding: EdgeInsets.all(
        inline ? HerdrSpacing.space8 : HerdrSpacing.space12,
      ),
      child: HerdrBanner(
        tone: notSent ? HerdrTone.danger : HerdrTone.warn,
        title: notSent ? 'NOT SENT' : 'MAYBE SENT — CHECK THE OUTPUT',
        onTap: retry && _input.enabled ? _input.retry : null,
        trailing: retry
            ? const HerdrActionCue(
                label: 'RETRY',
                icon: HerdrIconName.caretRight,
              )
            : null,
      ),
    );
  }

  Widget _replies(TerminalPrompt prompt, {required bool compact}) {
    final enabled =
        _input.enabled &&
        !_input.replyLocked(prompt) &&
        _output.canReply(prompt);
    return HerdrKeyRow(
      kind: HerdrKeyRowKind.replies,
      compact: compact,
      chips: [
        for (var index = 0; index < prompt.labels.length; index++)
          HerdrKeyChip(
            label: prompt.labels[index].replaceFirst('. ', ' '),
            clip: true,
            compact: compact,
            onPressed: !enabled
                ? null
                : () {
                    if (_output.canReply(prompt)) {
                      _input.reply(prompt, index + 1);
                    }
                  },
          ),
      ],
    );
  }

  List<HerdrKeyChip> _keyChips(
    List<TerminalKey> keys, {
    required bool compact,
  }) => [for (final key in keys) _keyChip(key, compact: compact)];

  HerdrKeyChip _keyChip(TerminalKey key, {required bool compact}) {
    final onPressed = _input.enabled ? () => _input.pressKey(key) : null;
    final icon = switch (key.name) {
      'up' => HerdrIconName.arrowUp,
      'down' => HerdrIconName.arrowDown,
      'left' => HerdrIconName.arrowLeft,
      'right' => HerdrIconName.arrowRight,
      _ => null,
    };
    if (icon != null) {
      return HerdrKeyChip.icon(
        semanticsLabel: key.legend,
        icon: icon,
        compact: compact,
        onPressed: onPressed,
      );
    }
    return HerdrKeyChip(
      label: key.legend,
      tone: switch (key.name) {
        'enter' => HerdrKeyTone.primary,
        'ctrl+c' => HerdrKeyTone.danger,
        _ => HerdrKeyTone.neutral,
      },
      compact: compact,
      onPressed: onPressed,
    );
  }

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
