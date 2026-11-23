/// Internal JSON validation and value-equality helpers for pure Dart models.
library;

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

bool optionalBool(
  Map<String, dynamic> json,
  String key, {
  bool defaultValue = false,
  String context = 'object',
}) {
  if (!json.containsKey(key) || json[key] == null) {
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

double requireDouble(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  final value = json[key];
  if (value is num) {
    return value.toDouble();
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

List<T> optionalModelList<T>(
  Map<String, dynamic> json,
  String key,
  T Function(Map<String, dynamic>) parser, {
  String context = 'object',
}) {
  if (!json.containsKey(key) || json[key] == null) {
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

List<String> optionalStringList(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  if (!json.containsKey(key) || json[key] == null) {
    return const <String>[];
  }
  return requireStringList(json, key, context: context);
}

Map<String, String> optionalStringMap(
  Map<String, dynamic> json,
  String key, {
  String context = 'object',
}) {
  if (!json.containsKey(key) || json[key] == null) {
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
