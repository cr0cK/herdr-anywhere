/// Protocol 22 `events.subscribe` subscription selectors and validation.
library;

import 'core_models.dart';
import 'errors.dart';
import 'json_helpers.dart';

/// All 24 global event subscription types allowed on Channel 2 per `SSH.md` §3.3
/// and `#/schemas/request/$defs/Subscription`.
enum GlobalSubscriptionType {
  workspaceCreated('workspace.created'),
  workspaceUpdated('workspace.updated'),
  workspaceMetadataUpdated('workspace.metadata_updated'),
  workspaceRenamed('workspace.renamed'),
  workspaceMoved('workspace.moved'),
  workspaceReordered('workspace.reordered'),
  workspaceClosed('workspace.closed'),
  workspaceFocused('workspace.focused'),
  worktreeCreated('worktree.created'),
  worktreeOpened('worktree.opened'),
  worktreeRemoved('worktree.removed'),
  tabCreated('tab.created'),
  tabClosed('tab.closed'),
  tabFocused('tab.focused'),
  tabRenamed('tab.renamed'),
  tabMoved('tab.moved'),
  paneCreated('pane.created'),
  paneClosed('pane.closed'),
  paneUpdated('pane.updated'),
  paneFocused('pane.focused'),
  paneMoved('pane.moved'),
  paneExited('pane.exited'),
  paneAgentDetected('pane.agent_detected'),
  layoutUpdated('layout.updated');

  const GlobalSubscriptionType(this.wireValue);

  final String wireValue;

  static GlobalSubscriptionType? tryFromJson(String value) {
    for (final type in GlobalSubscriptionType.values) {
      if (type.wireValue == value) return type;
    }
    return null;
  }
}

/// Output match predicate for `pane.output_matched` subscriptions.
sealed class OutputMatch {
  const OutputMatch();

  factory OutputMatch.fromJson(Map<String, dynamic> json) {
    final type = requireString(json, 'type', context: 'OutputMatch');
    final value = requireString(json, 'value', context: 'OutputMatch');
    return switch (type) {
      'substring' => SubstringOutputMatch(value),
      'regex' => RegexOutputMatch(value),
      _ => throw FormatException('Unknown OutputMatch type: "$type".'),
    };
  }

  String get type;
  String get value;

  Map<String, dynamic> toJson() => {'type': type, 'value': value};
}

final class SubstringOutputMatch extends OutputMatch {
  const SubstringOutputMatch(this.value);

  @override
  final String value;

  @override
  String get type => 'substring';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SubstringOutputMatch &&
          runtimeType == other.runtimeType &&
          value == other.value;

  @override
  int get hashCode => Object.hash(type, value);
}

final class RegexOutputMatch extends OutputMatch {
  const RegexOutputMatch(this.value);

  @override
  final String value;

  @override
  String get type => 'regex';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RegexOutputMatch &&
          runtimeType == other.runtimeType &&
          value == other.value;

  @override
  int get hashCode => Object.hash(type, value);
}

/// Sealed union covering all 27 `#/schemas/request/$defs/Subscription` variants.
sealed class HerdrSubscription {
  const HerdrSubscription();

  /// All 24 exact global selector objects for Channel 2 `events.subscribe`.
  static final List<GlobalSubscription> allGlobal =
      List<GlobalSubscription>.unmodifiable(
        GlobalSubscriptionType.values.map(GlobalSubscription.new),
      );

  factory HerdrSubscription.fromJson(Map<String, dynamic> json) {
    final type = requireString(json, 'type', context: 'HerdrSubscription');
    final global = GlobalSubscriptionType.tryFromJson(type);
    if (global != null) {
      return GlobalSubscription(global);
    }
    switch (type) {
      case 'pane.output_matched':
        final paneId = requireString(
          json,
          'pane_id',
          context: 'PaneOutputMatchedSubscription',
        );
        if (paneId.isEmpty) {
          throw const FormatException('pane_id must be non-empty.');
        }
        return PaneOutputMatchedSubscription(
          paneId: paneId,
          source: ReadSource.fromJson(
            requireString(
              json,
              'source',
              context: 'PaneOutputMatchedSubscription',
            ),
          ),
          match: OutputMatch.fromJson(
            requireMap(
              json,
              'match',
              context: 'PaneOutputMatchedSubscription',
            ),
          ),
          lines: optionalUint32(
            json,
            'lines',
            context: 'PaneOutputMatchedSubscription',
          ),
          stripAnsi: defaultedBool(
            json,
            'strip_ansi',
            defaultValue: true,
            context: 'PaneOutputMatchedSubscription',
          ),
        );
      case 'pane.agent_status_changed':
        final paneId = requireString(
          json,
          'pane_id',
          context: 'PaneAgentStatusChangedSubscription',
        );
        if (paneId.isEmpty) {
          throw const FormatException('pane_id must be non-empty.');
        }
        final statusRaw = optionalString(
          json,
          'agent_status',
          context: 'PaneAgentStatusChangedSubscription',
        );
        return PaneAgentStatusChangedSubscription(
          paneId: paneId,
          agentStatus: statusRaw == null
              ? null
              : AgentStatus.fromJson(statusRaw),
        );
      case 'pane.scroll_changed':
        final paneId = requireString(
          json,
          'pane_id',
          context: 'PaneScrollChangedSubscription',
        );
        if (paneId.isEmpty) {
          throw const FormatException('pane_id must be non-empty.');
        }
        return PaneScrollChangedSubscription(paneId: paneId);
      default:
        throw FormatException('Unsupported Subscription type: "$type".');
    }
  }

  Map<String, dynamic> toJson();

  /// Validates an outgoing `events.subscribe` `params` map against the schema.
  ///
  /// Throws [HerdrTransportError] with [HerdrTransportErrorKind.invalidConfig]
  /// if `subscriptions` is missing, not a list, or contains any invalid item.
  static List<HerdrSubscription> validateParams(Map<String, dynamic> params) {
    final raw = params['subscriptions'];
    if (raw is! List) {
      throw const HerdrTransportError(
        kind: HerdrTransportErrorKind.invalidConfig,
        message: 'events.subscribe requires a "subscriptions" array.',
        isRetryable: false,
      );
    }
    try {
      return List<HerdrSubscription>.unmodifiable(
        raw.map((item) {
          if (item is Map<String, dynamic>) {
            return HerdrSubscription.fromJson(item);
          }
          if (item is Map) {
            return HerdrSubscription.fromJson(item.cast<String, dynamic>());
          }
          throw const FormatException('Subscription item must be an object.');
        }),
      );
    } on FormatException catch (e) {
      throw HerdrTransportError(
        kind: HerdrTransportErrorKind.invalidConfig,
        message: 'Invalid events.subscribe selector: ${e.message}',
        isRetryable: false,
      );
    }
  }
}

final class GlobalSubscription extends HerdrSubscription {
  const GlobalSubscription(this.subscriptionType);

  final GlobalSubscriptionType subscriptionType;

  @override
  Map<String, dynamic> toJson() => {'type': subscriptionType.wireValue};

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GlobalSubscription &&
          runtimeType == other.runtimeType &&
          subscriptionType == other.subscriptionType;

  @override
  int get hashCode => subscriptionType.hashCode;
}

final class PaneOutputMatchedSubscription extends HerdrSubscription {
  PaneOutputMatchedSubscription({
    required this.paneId,
    required this.source,
    required this.match,
    this.lines,
    this.stripAnsi = true,
  }) {
    if (paneId.isEmpty) {
      throw const FormatException('pane_id must be non-empty.');
    }
    if (lines != null && (lines! < 0 || lines! > 4294967295)) {
      throw const FormatException('lines must be uint32 (0..4294967295).');
    }
  }

  final String paneId;
  final ReadSource source;
  final OutputMatch match;
  final int? lines;
  final bool stripAnsi;

  @override
  Map<String, dynamic> toJson() => {
    'type': 'pane.output_matched',
    'pane_id': paneId,
    'source': source.wireValue,
    'match': match.toJson(),
    if (lines != null) 'lines': lines,
    'strip_ansi': stripAnsi,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneOutputMatchedSubscription &&
          runtimeType == other.runtimeType &&
          paneId == other.paneId &&
          source == other.source &&
          match == other.match &&
          lines == other.lines &&
          stripAnsi == other.stripAnsi;

  @override
  int get hashCode => Object.hash(paneId, source, match, lines, stripAnsi);
}

final class PaneAgentStatusChangedSubscription extends HerdrSubscription {
  const PaneAgentStatusChangedSubscription({
    required this.paneId,
    this.agentStatus,
  });

  final String paneId;
  final AgentStatus? agentStatus;

  @override
  Map<String, dynamic> toJson() => {
    'type': 'pane.agent_status_changed',
    'pane_id': paneId,
    if (agentStatus != null) 'agent_status': agentStatus!.wireValue,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneAgentStatusChangedSubscription &&
          runtimeType == other.runtimeType &&
          paneId == other.paneId &&
          agentStatus == other.agentStatus;

  @override
  int get hashCode => Object.hash(paneId, agentStatus);
}

final class PaneScrollChangedSubscription extends HerdrSubscription {
  const PaneScrollChangedSubscription({required this.paneId});

  final String paneId;

  @override
  Map<String, dynamic> toJson() => {
    'type': 'pane.scroll_changed',
    'pane_id': paneId,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneScrollChangedSubscription &&
          runtimeType == other.runtimeType &&
          paneId == other.paneId;

  @override
  int get hashCode => paneId.hashCode;
}
