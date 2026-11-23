/// Saved machine profile model (`schemaVersion: 1`) per `SSH.md` §6.
library;

import 'dart:math';

import 'connection_state.dart';
import 'host_validation.dart';

final RegExp _uuidV4Regex = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-4[0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$',
);

/// Immutable configuration for a remote Herdr host accessed over Tailscale SSH.
final class MachineProfile {
  static const int schemaVersion = 1;
  static final Random _secureRandom = Random.secure();

  /// Creates and validates a [MachineProfile].
  factory MachineProfile({
    required String id,
    required String name,
    required String host,
    int port = 22,
    required String username,
    AuthMode authMode = AuthMode.tailscaleSsh,
    String? sessionName,
    String? customSocketPath,
    bool autoConnect = true,
    required DateTime createdAt,
    DateTime? lastConnectedAt,
  }) {
    return MachineProfile._validated(
      id: id,
      name: name,
      host: host,
      port: port,
      username: username,
      authMode: authMode,
      sessionName: sessionName,
      customSocketPath: customSocketPath,
      autoConnect: autoConnect,
      createdAt: createdAt,
      lastConnectedAt: lastConnectedAt,
      preserveIdCase: true,
    );
  }

  const MachineProfile._({
    required this.id,
    required this.name,
    required this.host,
    required this.port,
    required this.username,
    required this.authMode,
    required this.sessionName,
    required this.customSocketPath,
    required this.autoConnect,
    required this.createdAt,
    required this.lastConnectedAt,
  });

  /// Generates a random RFC 4122 UUID v4 string.
  static String generateUuidV4() {
    final bytes = List<int>.generate(16, (_) => _secureRandom.nextInt(256));
    bytes[6] = (bytes[6] & 0x0F) | 0x40;
    bytes[8] = (bytes[8] & 0x3F) | 0x80;
    String hex(int b) => b.toRadixString(16).padLeft(2, '0');
    final b = bytes.map(hex).join();
    return '${b.substring(0, 8)}-${b.substring(8, 12)}-'
        '${b.substring(12, 16)}-${b.substring(16, 20)}-${b.substring(20, 32)}';
  }

  /// Creates and validates a [MachineProfile], normalizing `id`, `name`, `host`,
  /// and `username` and converting empty optional strings to `null`.
  factory MachineProfile.validated({
    String? id,
    required String name,
    required String host,
    int port = 22,
    required String username,
    AuthMode authMode = AuthMode.tailscaleSsh,
    String? sessionName,
    String? customSocketPath,
    bool autoConnect = true,
    DateTime? createdAt,
    DateTime? lastConnectedAt,
  }) => MachineProfile._validated(
    id: id,
    name: name,
    host: host,
    port: port,
    username: username,
    authMode: authMode,
    sessionName: sessionName,
    customSocketPath: customSocketPath,
    autoConnect: autoConnect,
    createdAt: createdAt,
    lastConnectedAt: lastConnectedAt,
    preserveIdCase: false,
  );

  factory MachineProfile._validated({
    String? id,
    required String name,
    required String host,
    int port = 22,
    required String username,
    AuthMode authMode = AuthMode.tailscaleSsh,
    String? sessionName,
    String? customSocketPath,
    bool autoConnect = true,
    DateTime? createdAt,
    DateTime? lastConnectedAt,
    required bool preserveIdCase,
  }) {
    final trimmedId = (id ?? generateUuidV4()).trim();
    final resolvedId = preserveIdCase ? trimmedId : trimmedId.toLowerCase();
    if (!_uuidV4Regex.hasMatch(resolvedId)) {
      throw const ModelValidationException(
        'id',
        'Machine id must be a valid UUID v4.',
      );
    }
    final normalizedName = validateName(name);
    final normalizedHost = parseAndValidateHost(host).host;
    final validPort = validatePort(port, authMode);
    final normalizedUsername = validateUsername(username);
    final validSessionName = validateSessionName(sessionName);
    final validSocketPath = validateCustomSocketPath(customSocketPath);

    return MachineProfile._(
      id: resolvedId,
      name: normalizedName,
      host: normalizedHost,
      port: validPort,
      username: normalizedUsername,
      authMode: authMode,
      sessionName: validSessionName,
      customSocketPath: validSocketPath,
      autoConnect: autoConnect,
      createdAt: (createdAt ?? DateTime.now()).toUtc(),
      lastConnectedAt: lastConnectedAt?.toUtc(),
    );
  }

  /// Parses and validates a persisted JSON record.
  factory MachineProfile.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final name = json['name'];
    final host = json['host'];
    final port = json['port'];
    final username = json['username'];
    final authModeRaw = json['authMode'];
    final sessionName = json['sessionName'];
    final customSocketPath = json['customSocketPath'];
    final autoConnect = json['autoConnect'];
    final createdAtRaw = json['createdAt'];
    final lastConnectedAtRaw = json['lastConnectedAt'];

    if (id is! String ||
        name is! String ||
        host is! String ||
        port is! int ||
        username is! String ||
        authModeRaw is! String ||
        autoConnect is! bool ||
        createdAtRaw is! String) {
      throw const FormatException(
        'MachineProfile JSON missing required field or has invalid type.',
      );
    }
    if (sessionName != null && sessionName is! String) {
      throw const FormatException('MachineProfile.sessionName must be string.');
    }
    if (customSocketPath != null && customSocketPath is! String) {
      throw const FormatException(
        'MachineProfile.customSocketPath must be string.',
      );
    }
    if (lastConnectedAtRaw != null && lastConnectedAtRaw is! String) {
      throw const FormatException(
        'MachineProfile.lastConnectedAt must be ISO-8601 string.',
      );
    }

    return MachineProfile.validated(
      id: id,
      name: name,
      host: host,
      port: port,
      username: username,
      authMode: AuthMode.fromJson(authModeRaw),
      sessionName: sessionName as String?,
      customSocketPath: customSocketPath as String?,
      autoConnect: autoConnect,
      createdAt: DateTime.parse(createdAtRaw).toUtc(),
      lastConnectedAt: lastConnectedAtRaw == null
          ? null
          : DateTime.parse(lastConnectedAtRaw as String).toUtc(),
    );
  }

  final String id;
  final String name;
  final String host;
  final int port;
  final String username;
  final AuthMode authMode;
  final String? sessionName;
  final String? customSocketPath;
  final bool autoConnect;
  final DateTime createdAt;
  final DateTime? lastConnectedAt;

  /// Validates all fields of this instance and returns a normalized copy.
  MachineProfile validated() => MachineProfile.validated(
    id: id,
    name: name,
    host: host,
    port: port,
    username: username,
    authMode: authMode,
    sessionName: sessionName,
    customSocketPath: customSocketPath,
    autoConnect: autoConnect,
    createdAt: createdAt,
    lastConnectedAt: lastConnectedAt,
  );

  /// Canonical TOFU lookup key (`<host>:<port>` or `[<ipv6>]:<port>`).
  String get hostPortKey => formatHostPortKey(host, port);

  /// Non-blocking Tailscale IP range warning hint, or `null` if none.
  String? get hostWarningHint => parseAndValidateHost(host).warningHint;

  MachineProfile copyWith({
    String? name,
    String? host,
    int? port,
    String? username,
    AuthMode? authMode,
    String? Function()? sessionName,
    String? Function()? customSocketPath,
    bool? autoConnect,
    DateTime? createdAt,
    DateTime? Function()? lastConnectedAt,
  }) {
    return MachineProfile._validated(
      id: id,
      name: name ?? this.name,
      host: host ?? this.host,
      port: port ?? this.port,
      username: username ?? this.username,
      authMode: authMode ?? this.authMode,
      sessionName: sessionName != null ? sessionName() : this.sessionName,
      customSocketPath: customSocketPath != null
          ? customSocketPath()
          : this.customSocketPath,
      autoConnect: autoConnect ?? this.autoConnect,
      createdAt: createdAt ?? this.createdAt,
      lastConnectedAt: lastConnectedAt != null
          ? lastConnectedAt()
          : this.lastConnectedAt,
      preserveIdCase: true,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'host': host,
    'port': port,
    'username': username,
    'authMode': authMode.wireValue,
    if (sessionName != null && sessionName!.isNotEmpty)
      'sessionName': sessionName,
    if (customSocketPath != null && customSocketPath!.isNotEmpty)
      'customSocketPath': customSocketPath,
    'autoConnect': autoConnect,
    'createdAt': createdAt.toUtc().toIso8601String(),
    if (lastConnectedAt != null)
      'lastConnectedAt': lastConnectedAt!.toUtc().toIso8601String(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MachineProfile &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          name == other.name &&
          host == other.host &&
          port == other.port &&
          username == other.username &&
          authMode == other.authMode &&
          sessionName == other.sessionName &&
          customSocketPath == other.customSocketPath &&
          autoConnect == other.autoConnect &&
          createdAt.toUtc() == other.createdAt.toUtc() &&
          lastConnectedAt?.toUtc() == other.lastConnectedAt?.toUtc();

  @override
  int get hashCode => Object.hash(
    id,
    name,
    host,
    port,
    username,
    authMode,
    sessionName,
    customSocketPath,
    autoConnect,
    createdAt.toUtc(),
    lastConnectedAt?.toUtc(),
  );
}
