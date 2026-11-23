/// Protocol 22 constants, method catalog, and read-only vs. mutating guards.
library;

/// Supported Herdr socket protocol version (`herdr 0.9.0`).
const int herdrProtocolVersion = 22;

/// Maximum outbound NDJSON request line length in UTF-8 bytes (1 MiB).
const int maxOutboundLineBytes = 1048576;

/// Maximum inbound NDJSON frame line length in UTF-8 bytes (16 MiB).
const int maxInboundLineBytes = 16777216;

/// Canonical Protocol 22 method names and safety classification.
abstract final class HerdrMethods {
  /// Canonical read-only methods derived from `docs/protocol/herdr-protocol-22.json`.
  ///
  /// Only methods in this allowlist have `isMutating == false`. All other
  /// known or unknown methods default fail-safe to `isMutating == true`.
  static const Set<String> readOnlyMethods = <String>{
    'ping',
    'session.snapshot',
    'server.agent_manifests',
    'events.subscribe',
    'events.wait',
    'workspace.list',
    'workspace.get',
    'worktree.list',
    'tab.list',
    'tab.get',
    'agent.list',
    'agent.get',
    'agent.read',
    'agent.explain',
    'agent.wait',
    'pane.layout',
    'pane.process_info',
    'pane.neighbor',
    'pane.edges',
    'pane.selection.read',
    'pane.list',
    'pane.current',
    'pane.get',
    'pane.read',
    'pane.graphics.info',
    'pane.wait_for_output',
    'layout.export',
    'integration.list',
    'plugin.list',
    'plugin.action.list',
    'plugin.log.list',
  };

  /// All 102 methods defined in `docs/protocol/herdr-protocol-22.json`.
  static const Set<String> knownMethods = <String>{
    ...readOnlyMethods,
    'server.stop',
    'server.live_handoff',
    'server.reload_config',
    'server.reload_agent_manifests',
    'notification.show',
    'product_announcement.dismiss',
    'release_notes.dismiss',
    'command.invoke',
    'client.window_title.set',
    'client.window_title.clear',
    'client_shell.surface.set',
    'workspace.create',
    'workspace.focus',
    'workspace.rename',
    'workspace.move',
    'workspace.move_block',
    'workspace.report_metadata',
    'workspace.close',
    'worktree.create',
    'worktree.open',
    'worktree.remove',
    'tab.create',
    'tab.focus',
    'tab.rename',
    'tab.move',
    'tab.close',
    'agent.send_keys',
    'agent.rename',
    'agent.view.set',
    'agent.view.clear',
    'agent.focus',
    'agent.start',
    'agent.prompt',
    'pane.split',
    'pane.swap',
    'pane.move',
    'pane.zoom',
    'layout.apply',
    'layout.set_split_ratio',
    'pane.focus_direction',
    'pane.resize',
    'pane.scroll',
    'pane.edit_scrollback',
    'pane.copy_motion',
    'pane.copy_search',
    'pane.focus',
    'pane.input.set',
    'pane.link.activate',
    'pane.rename',
    'pane.send_text',
    'pane.send_keys',
    'pane.send_input',
    'pane.graphics.set',
    'pane.graphics.clear',
    'pane.report_agent',
    'pane.report_agent_session',
    'pane.report_metadata',
    'pane.clear_agent_authority',
    'pane.release_agent',
    'pane.close',
    'popup.close',
    'integration.install',
    'integration.uninstall',
    'plugin.link',
    'plugin.unlink',
    'plugin.enable',
    'plugin.disable',
    'plugin.action.invoke',
    'plugin.pane.open',
    'plugin.pane.focus',
    'plugin.pane.close',
  };

  /// Returns `true` if [method] may mutate remote state (fail-safe default).
  static bool isMutating(String method) => !readOnlyMethods.contains(method);

  /// Returns `true` if [method] is in the canonical read-only allowlist.
  static bool isReadOnly(String method) => readOnlyMethods.contains(method);
}
