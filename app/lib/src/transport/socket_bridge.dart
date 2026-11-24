/// Remote socket discovery and stdio-to-Unix-socket bridge builder & parser.
library;

import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';

/// Remote bridge tool selected on the target host.
enum BridgeTool {
  python3('python3'),
  socat('socat'),
  nc('nc');

  const BridgeTool(this.wireValue);

  final String wireValue;

  static BridgeTool? tryParse(String raw) {
    for (final tool in BridgeTool.values) {
      if (tool.wireValue == raw) return tool;
    }
    return null;
  }
}

/// Metadata parsed from a confirmed `HERDR_BRIDGE_OK:<tool>:<socketPath>` line.
final class BridgeHandshakeOk {
  const BridgeHandshakeOk({required this.tool, required this.socketPath});

  final BridgeTool tool;
  final String socketPath;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BridgeHandshakeOk &&
          runtimeType == other.runtimeType &&
          tool == other.tool &&
          socketPath == other.socketPath;

  @override
  int get hashCode => Object.hash(tool, socketPath);
}

/// Quotes [value] safely for POSIX `sh` single-quoted positional arguments.
String posixSingleQuote(String value) {
  if (value.contains('\x00')) {
    throw const HerdrTransportError(
      kind: HerdrTransportErrorKind.invalidConfig,
      message: 'Remote shell argument must not contain NUL bytes.',
      isRetryable: false,
    );
  }
  final escaped = value.replaceAll("'", r"'\''");
  return "'$escaped'";
}

/// Validates whether [socketPath] is safe for `socat UNIX-CONNECT:<path>`.
bool isSocatSafePath(String socketPath) {
  if (socketPath.isEmpty) return false;
  return !RegExp(r'''[,:!\\"'\r\n\x00]''').hasMatch(socketPath);
}

/// Builds the POSIX `sh -c '...' _ "$arg"` command per `SSH.md` §4.
///
/// User-provided inputs (`sessionName` or `customSocketPath`) are passed
/// strictly as single-quoted positional arguments (`$1` / `$2`), never
/// interpolated into shell syntax.
String buildSocketBridgeCommand({
  String? sessionName,
  String? customSocketPath,
}) {
  final String mode;
  final String arg;

  if (customSocketPath != null && customSocketPath.isNotEmpty) {
    try {
      arg = validateCustomSocketPath(customSocketPath)!;
    } on ModelValidationException catch (e) {
      throw HerdrTransportError(
        kind: HerdrTransportErrorKind.invalidConfig,
        message: e.message,
        isRetryable: false,
      );
    }
    mode = 'custom';
  } else if (sessionName != null &&
      sessionName.isNotEmpty &&
      sessionName != 'default') {
    try {
      arg = validateSessionName(sessionName)!;
    } on ModelValidationException catch (e) {
      throw HerdrTransportError(
        kind: HerdrTransportErrorKind.invalidConfig,
        message: e.message,
        isRetryable: false,
      );
    }
    mode = 'session';
  } else {
    mode = 'default';
    arg = '';
  }

  return 'sh -c ${posixSingleQuote(_remoteBridgeScript)} _ '
      '${posixSingleQuote(mode)} ${posixSingleQuote(arg)}';
}

const String _remoteBridgeScript = r'''
MODE="$1"
ARG="$2"
SOCK=""
if [ "$MODE" = "custom" ]; then
  case "$ARG" in
    '~/'*)
      PREFIX='~/'
      SOCK="$HOME/${ARG#"$PREFIX"}"
      ;;
    *) SOCK="$ARG" ;;
  esac
  if [ ! -S "$SOCK" ]; then
    printf 'HERDR_BRIDGE_ERROR:SOCKET_NOT_FOUND:%s\n' "$SOCK" >&2
    exit 2
  fi
elif [ "$MODE" = "session" ]; then
  P1="${XDG_CONFIG_HOME:-$HOME/.config}/herdr/sessions/$ARG/herdr.sock"
  P2="$HOME/Library/Application Support/herdr/sessions/$ARG/herdr.sock"
  if [ -S "$P1" ]; then
    SOCK="$P1"
  elif [ -S "$P2" ]; then
    SOCK="$P2"
  else
    printf 'HERDR_BRIDGE_ERROR:SOCKET_NOT_FOUND:%s|%s\n' "$P1" "$P2" >&2
    exit 2
  fi
else
  P1="${XDG_CONFIG_HOME:-$HOME/.config}/herdr/herdr.sock"
  P2="$HOME/Library/Application Support/herdr/herdr.sock"
  if [ -S "$P1" ]; then
    SOCK="$P1"
  elif [ -S "$P2" ]; then
    SOCK="$P2"
  else
    printf 'HERDR_BRIDGE_ERROR:SOCKET_NOT_FOUND:%s|%s\n' "$P1" "$P2" >&2
    exit 2
  fi
fi

if command -v python3 >/dev/null 2>&1; then
  exec python3 -u -c '
import os, selectors, socket, sys, time
path = sys.argv[1]
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
try:
    s.connect(path)
except PermissionError:
    sys.stderr.write("HERDR_BRIDGE_ERROR:PERMISSION_DENIED:" + path + "\n")
    sys.stderr.flush()
    sys.exit(4)
except OSError as e:
    sys.stderr.write("HERDR_BRIDGE_ERROR:CONNECT_FAILED:" + path + ":" + str(e) + "\n")
    sys.stderr.flush()
    sys.exit(5)
sys.stderr.buffer.write(("HERDR_BRIDGE_OK:python3:" + path + "\n").encode("utf-8"))
sys.stderr.buffer.flush()
s.setblocking(False)
sel = selectors.DefaultSelector()
stdin_fd = sys.stdin.buffer.fileno()
stdout_fd = sys.stdout.buffer.fileno()
os.set_blocking(stdin_fd, False)
sel.register(stdin_fd, selectors.EVENT_READ, "in")
sel.register(s, selectors.EVENT_READ, "sock")
stdin_open = True
stdout_open = True
sock_read_open = True
sock_write_open = True
half_close_deadline = None
out_buf = bytearray()
def close_stdout():
    global stdout_open
    if stdout_open:
        stdout_open = False
        try:
            os.close(stdout_fd)
        except OSError:
            pass
def refresh():
    ev = (selectors.EVENT_READ if sock_read_open else 0) | (selectors.EVENT_WRITE if (sock_write_open and out_buf) else 0)
    try:
        sel.get_key(s)
        has_sock = True
    except KeyError:
        has_sock = False
    if ev:
        if has_sock:
            sel.modify(s, ev, "sock")
        else:
            sel.register(s, ev, "sock")
    elif has_sock:
        sel.unregister(s)
while (sock_read_open or (sock_write_open and (stdin_open or out_buf))) and sel.get_map():
    sel_timeout = None
    if not sock_read_open and half_close_deadline is not None:
        sel_timeout = max(0.0, half_close_deadline - time.monotonic())
    events = sel.select(timeout=sel_timeout)
    if not sock_read_open and (not events or (half_close_deadline is not None and time.monotonic() >= half_close_deadline)):
        if sock_write_open and not out_buf:
            try:
                s.shutdown(socket.SHUT_WR)
            except OSError:
                pass
        sock_write_open = False
        break
    for key, mask in events:
        if key.data == "in":
            try:
                chunk = os.read(stdin_fd, 65536)
            except BlockingIOError:
                continue
            if not chunk:
                stdin_open = False
                sel.unregister(stdin_fd)
                if not out_buf and sock_write_open:
                    try:
                        s.shutdown(socket.SHUT_WR)
                    except OSError:
                        pass
                    sock_write_open = False
                    refresh()
                    if not sock_read_open:
                        break
            else:
                out_buf.extend(chunk)
                refresh()
        elif key.data == "sock":
            if (mask & selectors.EVENT_WRITE) and out_buf and sock_write_open:
                try:
                    n = s.send(out_buf)
                    del out_buf[:n]
                except BlockingIOError:
                    pass
                except OSError:
                    out_buf.clear()
                    sock_write_open = False
                    refresh()
                    if not sock_read_open:
                        break
                if not out_buf:
                    if not stdin_open and sock_write_open:
                        try:
                            s.shutdown(socket.SHUT_WR)
                        except OSError:
                            pass
                        sock_write_open = False
                    refresh()
            if sock_read_open and (mask & selectors.EVENT_READ):
                try:
                    data = s.recv(65536)
                except BlockingIOError:
                    continue
                except OSError:
                    data = b""
                if not data:
                    sock_read_open = False
                    close_stdout()
                    if not (stdin_open or out_buf):
                        sock_write_open = False
                        refresh()
                        break
                    half_close_deadline = time.monotonic() + 0.25
                    refresh()
                    continue
                view = memoryview(data)
                while view:
                    try:
                        written = os.write(stdout_fd, view)
                        view = view[written:]
                    except BrokenPipeError:
                        sys.exit(0)
' "$SOCK"
fi

SOCAT_UNSAFE=0
case "$SOCK" in
  *[,:!\\\"\']* ) SOCAT_UNSAFE=1 ;;
esac
if [ "$SOCAT_UNSAFE" = "0" ] && command -v socat >/dev/null 2>&1; then
  printf 'HERDR_BRIDGE_OK:socat:%s\n' "$SOCK" >&2
  exec socat - "UNIX-CONNECT:$SOCK"
fi

if command -v nc >/dev/null 2>&1 && nc -h 2>&1 | grep -q -- '-U'; then
  printf 'HERDR_BRIDGE_OK:nc:%s\n' "$SOCK" >&2
  exec nc -U "$SOCK"
fi

printf 'HERDR_BRIDGE_ERROR:NO_BRIDGE_TOOL\n' >&2
exit 3
''';

/// Parses `HERDR_BRIDGE_OK:<tool>:<socketPath>` from a stdout line, or returns
/// `null` if [line] is not a bridge readiness marker.
BridgeHandshakeOk? parseBridgeOkLine(String line) {
  final trimmed = line.endsWith('\r') ? line.substring(0, line.length - 1) : line;
  if (!trimmed.startsWith('HERDR_BRIDGE_OK:')) return null;
  final rest = trimmed.substring('HERDR_BRIDGE_OK:'.length);
  final colonIdx = rest.indexOf(':');
  if (colonIdx <= 0) return null;
  final toolName = rest.substring(0, colonIdx);
  final socketPath = rest.substring(colonIdx + 1);
  final tool = BridgeTool.tryParse(toolName);
  if (tool == null || socketPath.isEmpty) return null;
  return BridgeHandshakeOk(tool: tool, socketPath: socketPath);
}

/// Maps remote bridge stderr output and exit status into a typed
/// [HerdrTransportError] when a channel fails before receiving a valid JSON
/// protocol frame.
HerdrTransportError? parseBridgeFailure({
  required String stderrText,
  int? exitCode,
  bool isOutcomeUnknown = false,
}) {
  final normalized = stderrText.trim();
  for (final rawLine in normalized.split('\n')) {
    final line = rawLine.trim();
    if (!line.startsWith('HERDR_BRIDGE_ERROR:')) continue;
    final payload = line.substring('HERDR_BRIDGE_ERROR:'.length);
    final colonIdx = payload.indexOf(':');
    final code = colonIdx == -1 ? payload : payload.substring(0, colonIdx);
    final detail = colonIdx == -1 ? '' : payload.substring(colonIdx + 1);
    switch (code) {
      case 'SOCKET_NOT_FOUND':
        return HerdrTransportError(
          kind: HerdrTransportErrorKind.socketNotFound,
          message:
              'Herdr Unix socket was not found on the remote host. Start `herdr` on the host or check the session/custom socket path.',
          isRetryable: false,
          isOutcomeUnknown: false,
          diagnostics: detail.isEmpty ? line : 'Attempted paths: $detail',
        );
      case 'NO_BRIDGE_TOOL':
        return const HerdrTransportError(
          kind: HerdrTransportErrorKind.noBridgeTool,
          message:
              'No Unix-socket bridge tool (`python3`, `socat`, or `nc -U`) is available on the remote host.',
          isRetryable: false,
          isOutcomeUnknown: false,
        );
      case 'PERMISSION_DENIED':
        return HerdrTransportError(
          kind: HerdrTransportErrorKind.permissionDenied,
          message:
              'Permission denied accessing the remote Herdr Unix socket.',
          isRetryable: false,
          isOutcomeUnknown: false,
          diagnostics: detail.isEmpty ? line : detail,
        );
      case 'CONNECT_FAILED':
        return HerdrTransportError(
          kind: HerdrTransportErrorKind.connectFailed,
          message:
              'Failed to connect to the remote Herdr Unix socket. Start `herdr` on the host.',
          isRetryable: true,
          isOutcomeUnknown: isOutcomeUnknown,
          diagnostics: detail.isEmpty ? line : detail,
        );
    }
  }

  final lower = normalized.toLowerCase();
  if (lower.contains('permission denied')) {
    return HerdrTransportError(
      kind: HerdrTransportErrorKind.permissionDenied,
      message: 'Permission denied accessing the remote Herdr Unix socket.',
      isRetryable: false,
      isOutcomeUnknown: false,
      diagnostics: normalized.isEmpty ? null : normalized,
    );
  }

  if (lower.contains('connection refused') ||
      (exitCode != null && exitCode != 0)) {
    return HerdrTransportError(
      kind: HerdrTransportErrorKind.connectFailed,
      message:
          'Remote bridge failed to connect to Herdr Unix socket (exit $exitCode).',
      isRetryable: true,
      isOutcomeUnknown: isOutcomeUnknown,
      diagnostics: normalized.isEmpty ? null : normalized,
    );
  }

  return null;
}
