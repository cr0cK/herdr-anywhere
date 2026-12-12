/// Fixed terminal legends and the corresponding Protocol 22 inputs.
const terminalKeyRow = [
  TerminalKey('Up', 'up'),
  TerminalKey('Down', 'down'),
  TerminalKey('Left', 'left'),
  TerminalKey('Right', 'right'),
  TerminalKey('ENTER', 'enter'),
  TerminalKey('ESC', 'esc'),
  TerminalKey('TAB', 'tab'),
  TerminalKey('^C', 'ctrl+c'),
];
const terminalMoreLegend = 'MORE';
const terminalKeyDrawer = [
  TerminalKey('⇧TAB', 'shift+tab'),
  TerminalKey('^D', 'ctrl+d'),
  TerminalKey('^Z', 'ctrl+z'),
  TerminalKey('^L', 'ctrl+l'),
  TerminalKey('^R', 'ctrl+r'),
  TerminalKey('^A', 'ctrl+a'),
  TerminalKey('^E', 'ctrl+e'),
  TerminalKey('^U', 'ctrl+u'),
  TerminalKey('^W', 'ctrl+w'),
  TerminalKey('BKSP', 'backspace'),
  TerminalKey('HOME', 'home', escape: '\x1b[H'),
  TerminalKey('END', 'end', escape: '\x1b[F'),
  TerminalKey('PGUP', 'pageup', escape: '\x1b[5~'),
  TerminalKey('PGDN', 'pagedown', escape: '\x1b[6~'),
  TerminalKey('SPACE', 'space'),
];

final class TerminalKey {
  const TerminalKey(this.legend, this.name, {this.escape});

  final String legend;
  final String name;
  final String? escape;
}
