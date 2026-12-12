import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../session/session.dart';
import 'terminal_output.dart';

final class TerminalSettings extends ChangeNotifier {
  TerminalSettings() {
    unawaited(_restoreSize());
  }

  static const sizes = [11.0, 13.0, 15.0];
  static const _textSizeKey = 'terminalTextSize';

  final _modes = <PaneKey, TerminalMode>{};
  SessionStoreController? _session;
  bool _disposed = false;
  bool _sizeChanged = false;
  double _fontSize = sizes.first;

  double get fontSize => _fontSize;

  TerminalMode modeFor(PaneKey key, {required bool agent}) => _modes
      .putIfAbsent(key, () => agent ? TerminalMode.readable : TerminalMode.raw);

  void toggle(PaneKey key) {
    _modes[key] = _modes[key] == TerminalMode.raw
        ? TerminalMode.readable
        : TerminalMode.raw;
    notifyListeners();
  }

  void attach(SessionStoreController session) {
    if (identical(_session, session)) return;
    _session?.removePaneIdChangeListener(_move);
    _session = session;
    session.addPaneIdChangeListener(_move);
  }

  void _move(PaneKey from, PaneKey to) {
    final mode = _modes.remove(from);
    if (mode != null) _modes[to] = mode;
  }

  Future<void> _restoreSize() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final stored = preferences.getInt(_textSizeKey);
      if (!_disposed &&
          !_sizeChanged &&
          stored != null &&
          sizes.contains(stored.toDouble())) {
        _fontSize = stored.toDouble();
        notifyListeners();
      }
    } on MissingPluginException {
      // The widget can run in a Flutter engine without a platform host.
    } on PlatformException {
      // Keep the default size if local preferences cannot be read.
    }
  }

  void finishPinch(double size) {
    final snapped = sizes.reduce(
      (a, b) => (size - a).abs() <= (size - b).abs() ? a : b,
    );
    _sizeChanged = true;
    if (snapped == _fontSize) return;
    _fontSize = snapped;
    notifyListeners();
    unawaited(_saveSize(snapped.toInt()));
  }

  Future<void> _saveSize(int size) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setInt(_textSizeKey, size);
    } on MissingPluginException {
      // The active session still uses the selected size.
    } on PlatformException {
      // The active session still uses the selected size.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _session?.removePaneIdChangeListener(_move);
    super.dispose();
  }
}
