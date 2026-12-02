/// A record of an entity: its fields, as the fixture sets of `data/` hold them.
typedef Record = Map<String, dynamic>;

/// The fixture sets of `data/<entity>.json`: entity, then set name, then the
/// records of the set.
class Fixtures {
  Fixtures(this.sets);

  /// [json] maps an entity name to the decoded content of its `data/` file.
  factory Fixtures.fromJson(Map<String, Map<String, dynamic>> json) {
    return Fixtures({
      for (final entity in json.entries)
        entity.key: {
          for (final set in entity.value.entries)
            set.key: [for (final r in set.value as List) Map<String, dynamic>.from(r as Map)],
        },
    });
  }

  final Map<String, Map<String, List<Record>>> sets;
}

/// A state of the feed page: its flags, and the value each binding takes.
class FeedState {
  const FeedState({required this.id, required this.flags, required this.data});

  /// [json] is an entry of `states` in `pages/feed.json`.
  factory FeedState.fromJson(Map<String, dynamic> json) {
    return FeedState(
      id: json['id'] as String,
      flags: Map<String, dynamic>.from(json['flags'] as Map),
      data: Map<String, String>.from(json['data'] as Map),
    );
  }

  final String id;
  final Map<String, dynamic> flags;
  final Map<String, String> data;

  /// Whether the flag [name] holds [expected] (one value, or one of a list).
  bool flag(String name, Object expected) {
    final actual = flags[name];
    return expected is List ? expected.contains(actual) : actual == expected;
  }
}

/// The bindings of the feed page, read through its state and the fixtures.
class FeedBindings {
  const FeedBindings({required this.state, required this.fixtures});

  final FeedState state;
  final Fixtures fixtures;

  static const Map<String, String> entities = {
    'workspaces': 'workspace',
    'agents': 'agent',
    'shells': 'shell',
    'panes': 'pane',
    'hosts': 'host',
    'hostDev': 'host',
    'hostRig': 'host',
  };

  /// The value of a binding: a set name, `<set>/<id>`, `loading` or `error`.
  String value(String binding) => state.data[binding] ?? 'empty';

  /// Whether the binding is `@<name>` in the set [expected].
  bool is_(String binding, String expected) => value(binding) == expected;

  /// A `many` binding reads every record of its set; `loading` and `error`
  /// hold no record.
  List<Record> many(String binding) {
    final v = value(binding);
    if (v == 'loading' || v == 'error') return const [];
    return fixtures.sets[entities[binding]]?[v] ?? const [];
  }

  /// A `one` binding reads `<set>/<id>`, or the first record of its set.
  Record? one(String binding) {
    final v = value(binding);
    if (v == 'loading' || v == 'error') return null;
    final slash = v.indexOf('/');
    final records = fixtures.sets[entities[binding]]?[slash < 0 ? v : v.substring(0, slash)] ?? const [];
    if (slash < 0) return records.isEmpty ? null : records.first;
    final id = v.substring(slash + 1);
    for (final r in records) {
      if (r['id'] == id) return r;
    }
    return null;
  }
}
