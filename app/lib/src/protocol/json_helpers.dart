/// Internal JSON validation and value-equality helpers for pure Dart models.
library;

final RegExp _tokenKeyRegex = RegExp(r'^[A-Za-z0-9_-]{1,32}$');
const int _maxTokenEntries = 32;
const int _maxUint16 = 65535;
const int _maxUint32 = 4294967295;

Map<String, dynamic> requireMap(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  final value = json[key];
  if (value is Map<String, dynamic>) {
    return value;
  }
  if (value is Map) {
    return value.cast<String, dynamic>();
  }
  throw FormatException('Expected object for "$key" in $context.');
}

Map<String, dynamic>? optionalMap(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  if (!json.containsKey(key) || json[key] == null) {
    return null;
  }
  return requireMap(json, key, context: context);
}

Map<String, dynamic>? defaultedMap(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  if (!json.containsKey(key)) {
    return null;
  }
  return requireMap(json, key, context: context);
}

String requireString(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  final value = json[key];
  if (value is String) {
    return value;
  }
  throw FormatException('Expected string for "$key" in $context.');
}

String? optionalString(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  if (!json.containsKey(key) || json[key] == null) {
    return null;
  }
  return requireString(json, key, context: context);
}

String defaultedString(
  Map<String, dynamic> json,
  String key, {
  required String defaultValue,
  String context = 'object',
}) {
  if (!json.containsKey(key)) {
    return defaultValue;
  }
  return requireString(json, key, context: context);
}

bool requireBool(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  final value = json[key];
  if (value is bool) {
    return value;
  }
  throw FormatException('Expected boolean for "$key" in $context.');
}

bool? optionalStrictBool(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  if (!json.containsKey(key)) {
    return null;
  }
  return requireBool(json, key, context: context);
}

bool defaultedBool(
  Map<String, dynamic> json,
  String key, {
  bool defaultValue = false,
  String context = 'object',
}) {
  if (!json.containsKey(key)) {
    return defaultValue;
  }
  return requireBool(json, key, context: context);
}

int requireUint(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  final value = json[key];
  if (value is int && value >= 0) {
    return value;
  }
  throw FormatException(
    'Expected non-negative integer for "$key" in $context.',
  );
}

int requireUint16(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  final value = json[key];
  if (value is int && value >= 0 && value <= _maxUint16) {
    return value;
  }
  throw FormatException(
    'Expected uint16 (0..$_maxUint16) for "$key" in $context.',
  );
}

int requireUint32(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  final value = json[key];
  if (value is int && value >= 0 && value <= _maxUint32) {
    return value;
  }
  throw FormatException(
    'Expected uint32 (0..$_maxUint32) for "$key" in $context.',
  );
}

int? optionalUint32(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  if (!json.containsKey(key) || json[key] == null) {
    return null;
  }
  return requireUint32(json, key, context: context);
}

int? optionalUint(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  if (!json.containsKey(key) || json[key] == null) {
    return null;
  }
  return requireUint(json, key, context: context);
}

int defaultedUint(
  Map<String, dynamic> json,
  String key, {
  int defaultValue = 0,
  String context = 'object',
}) {
  if (!json.containsKey(key)) {
    return defaultValue;
  }
  return requireUint(json, key, context: context);
}

double requireDouble(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  final value = json[key];
  if (value is num) {
    final result = value.toDouble();
    if (!result.isFinite) {
      throw FormatException(
        'Expected finite number for "$key" in $context, got $value.',
      );
    }
    return result;
  }
  throw FormatException('Expected number for "$key" in $context.');
}

List<T> requireModelList<T>(
  Map<String, dynamic> json,
  String key,
  T Function(Map<String, dynamic>) parser, {
  String context = 'object',
}) {
  final raw = json[key];
  if (raw is! List) {
    throw FormatException('Expected array for "$key" in $context.');
  }
  return List<T>.unmodifiable(
    raw.map((item) {
      if (item is Map<String, dynamic>) {
        return parser(item);
      }
      if (item is Map) {
        return parser(item.cast<String, dynamic>());
      }
      throw FormatException('Expected object element in "$key" of $context.');
    }),
  );
}

List<T> defaultedModelList<T>(
  Map<String, dynamic> json,
  String key,
  T Function(Map<String, dynamic>) parser, {
  String context = 'object',
}) {
  if (!json.containsKey(key)) {
    return List<T>.unmodifiable(const []);
  }
  return requireModelList(json, key, parser, context: context);
}

List<String> requireStringList(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  final raw = json[key];
  if (raw is! List) {
    throw FormatException('Expected string array for "$key" in $context.');
  }
  return List<String>.unmodifiable(
    raw.map((item) {
      if (item is String) {
        return item;
      }
      throw FormatException('Expected string element in "$key" of $context.');
    }),
  );
}

List<String> defaultedStringList(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  if (!json.containsKey(key)) {
    return const <String>[];
  }
  return requireStringList(json, key, context: context);
}

Map<String, String> defaultedStringMap(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  if (!json.containsKey(key)) {
    return const <String, String>{};
  }
  final raw = requireMap(json, key, context: context);
  final result = <String, String>{};
  for (final entry in raw.entries) {
    final value = entry.value;
    if (value is! String) {
      throw FormatException(
        'Expected string value for "$key.${entry.key}" in $context.',
      );
    }
    result[entry.key] = value;
  }
  return Map<String, String>.unmodifiable(result);
}

Map<String, String> defaultedTokenMap(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  final map = defaultedStringMap(json, key, context: context);
  return validateTokenMap(map, context: context);
}

Map<String, String> validateTokenMap(
  Map<String, String> tokens, {
  String context = 'object',
}) {
  if (tokens.length > _maxTokenEntries) {
    throw FormatException(
      'Token map in $context exceeds $_maxTokenEntries entries (${tokens.length}).',
    );
  }
  for (final key in tokens.keys) {
    if (!_tokenKeyRegex.hasMatch(key)) {
      throw FormatException(
        'Invalid token key "$key" in $context: must match ^[A-Za-z0-9_-]{1,32}\$.',
      );
    }
  }
  return Map<String, String>.unmodifiable(tokens);
}

bool listEquals<T>(List<T>? a, List<T>? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool mapEquals<K, V>(Map<K, V>? a, Map<K, V>? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null || a.length != b.length) return false;
  for (final entry in a.entries) {
    if (!b.containsKey(entry.key) || b[entry.key] != entry.value) {
      return false;
    }
  }
  return true;
}

int hashMap(Map<Object?, Object?> map) {
  var hash = 0;
  for (final entry in map.entries) {
    hash ^= Object.hash(entry.key, entry.value);
  }
  return hash;
}
