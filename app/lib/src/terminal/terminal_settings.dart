import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../session/session.dart';
import '../transport/transport.dart';
import 'terminal_input.dart';
import 'terminal_output.dart';

final class TerminalSettings extends ChangeNotifier {
  TerminalSettings() {
    unawaited(_restorePreferences());
  }

  static const sizes = [11.0, 13.0, 15.0];
  static const _textSizeKey = 'terminalTextSize';

  static const _drawerKey = 'terminalKeyDrawerOpen';

  final _inputs = <PaneKey, PaneTerminalInput>{};
  final _modes = <PaneKey, TerminalMode>{};
  SessionStoreController? _session;
  bool _disposed = false;
  bool _sizeChanged = false;
  bool _drawerChanged = false;
  bool _drawerOpen = false;
  double _fontSize = sizes.first;

  double get fontSize => _fontSize;

  bool get drawerOpen => _drawerOpen;

  PaneTerminalInput inputFor(
    PaneKey key,
    SessionStoreController session,
    TransportPoolController transport,
  ) {
    attach(session);
    return _inputs.putIfAbsent(
      key,
      () => PaneTerminalInput(key, session, transport),
    );
  }

  void toggleDrawer() {
    _drawerChanged = true;
    _drawerOpen = !_drawerOpen;
    notifyListeners();
    final open = _drawerOpen;
    unawaited(_save((preferences) => preferences.setBool(_drawerKey, open)));
  }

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
    _detachSession();
    _session = session;
    session.addPaneIdChangeListener(_move);
    session.addListener(_evictClosedInputs);
  }

  void _evictClosedInputs() {
    final session = _session!;
    final tombstones = session.closedPaneTombstones;
    _inputs.removeWhere((key, input) {
      final graph = session.stateFor(key.machineId)?.snapshot;
      final missingFromSnapshot =
          graph != null && graph.paneById(key.paneId) == null;
      if (!tombstones.containsKey(key) && !missingFromSnapshot) {
        return false;
      }
      input.dispose();
      return true;
    });
  }

  void _detachSession() {
    _session?.removePaneIdChangeListener(_move);
    _session?.removeListener(_evictClosedInputs);
    for (final input in _inputs.values) {
      input.dispose();
    }
    _inputs.clear();
  }

  void _move(PaneKey from, PaneKey to) {
    final mode = _modes.remove(from);
    if (mode != null) _modes[to] = mode;
    final input = _inputs.remove(from);
    if (input != null) {
      _inputs.remove(to)?.dispose();
      _inputs[to] = input;
      input.moveTo(to);
    }
  }

  Future<void> _restorePreferences() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      if (_disposed) return;
      var changed = false;
      final drawer = preferences.getBool(_drawerKey);
      if (!_drawerChanged && drawer != null && _drawerOpen != drawer) {
        _drawerOpen = drawer;
        changed = true;
      }
      final stored = preferences.getInt(_textSizeKey);
      if (!_sizeChanged &&
          stored != null &&
          sizes.contains(stored.toDouble())) {
        _fontSize = stored.toDouble();
        changed = true;
      }
      if (changed) notifyListeners();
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
    unawaited(
      _save((preferences) => preferences.setInt(_textSizeKey, snapped.toInt())),
    );
  }

  Future<void> _save(Future<bool> Function(SharedPreferences) write) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      await write(preferences);
    } on MissingPluginException {
      // The active session still uses the selected size.
    } on PlatformException {
      // The active session still uses the selected size.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _detachSession();
    super.dispose();
  }
}
