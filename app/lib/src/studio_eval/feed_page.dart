import 'dart:math' as math;

import 'package:flutter/widgets.dart' hide Banner;

import 'data.dart';
import 'icons.dart';
import 'kit.dart';
import 'tokens.dart';

// ---------------------------------------------------------------------------
// Entity views (entities.json)
// ---------------------------------------------------------------------------

typedef Navigate = void Function(String stateId);

Widget _status(Record r, String label, String icon, String kind) =>
    Status(label: r[label] as String, icon: r[icon] as String, kind: r[kind] as String);

/// `workspace` view `header`.
Widget workspaceHeader(Record r) {
  return StudioStack(
    gap: StudioSpace.s8,
    children: [
      StudioInline(
        gap: StudioSpace.s8,
        children: [
          StudioText(r['name'] as String, role: 'heading'),
          StudioText(r['context'] as String, role: 'caption'),
        ],
      ),
      KeyValue(label: 'Repo', value: r['repo'] as String),
      KeyValue(label: 'Checkout', value: r['checkout'] as String, mono: true),
      KeyValue(label: 'Session', value: r['session'] as String),
    ],
  );
}

/// `agent` view `row`.
Widget agentRow(Record r) {
  const iconTagHeight = StudioSize.iconSm + StudioSpace.s4 * 2 + StudioSize.borderThin * 2;
  return ListItem(
    title: r['name'] as String,
    subtitle: r['context'] as String,
    monoSubtitle: true,
    meta: r['summary'] as String,
    icon: r['toolIcon'] as String,
    chevron: true,
    trailing: _status(r, 'status', 'statusIcon', 'statusKind'),
    tags: [
      Tag(label: r['tool'] as String, minHeight: iconTagHeight),
      Tag(label: r['ci'] as String, icon: 'ci', minHeight: iconTagHeight),
      Tag(label: r['pr'] as String, icon: 'pull-request', minHeight: iconTagHeight),
      Tag(label: r['reason'] as String),
    ],
  );
}

/// `shell` view `row`.
Widget shellRow(Record r) {
  return ListItem(
    title: r['name'] as String,
    subtitle: r['summary'] as String,
    monoSubtitle: true,
    icon: 'terminal',
    chevron: true,
    trailing: _status(r, 'status', 'statusIcon', 'statusKind'),
  );
}

/// `host` view `row`.
Widget hostRow(Record r, Navigate navigate) {
  return ListItem(
    title: r['name'] as String,
    subtitle: r['target'] as String,
    monoSubtitle: true,
    meta: r['summary'] as String,
    icon: 'host',
    chevron: true,
    onPress: () => navigate('SSH-DIAG-OK'),
    trailing: _status(r, 'status', 'statusIcon', 'statusKind'),
    tags: [Tag(label: r['authTag'] as String)],
  );
}

// ---------------------------------------------------------------------------
// Collection with groupBy
// ---------------------------------------------------------------------------

/// A `Collection` of `layout: stack`, grouped by `workspaceId`: one group per
/// workspace, titled with the `header` view of the workspace the key points to.
class GroupedCollection extends StatelessWidget {
  const GroupedCollection({super.key, required this.records, required this.workspaces, required this.row});

  final List<Record> records;
  final List<Record> workspaces;
  final Widget Function(Record) row;

  @override
  Widget build(BuildContext context) {
    final groups = <String, List<Record>>{};
    for (final r in records) {
      groups.putIfAbsent(r['workspaceId'] as String, () => []).add(r);
    }
    return StudioStack(
      gap: StudioSpace.s8,
      children: [
        for (final group in groups.entries)
          StudioStack(
            gap: StudioSpace.s8,
            children: [
              for (final w in workspaces)
                if (w['id'] == group.key) workspaceHeader(w),
              for (final r in group.value) row(r),
            ],
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Layout (layout/app.json): the main zone holds the page, the footer the NavBar
// ---------------------------------------------------------------------------

class _ScreenLayout extends MultiChildLayoutDelegate {
  @override
  void performLayout(Size size) {
    final main = layoutChild(
      #main,
      BoxConstraints(minWidth: size.width, maxWidth: size.width, maxHeight: double.infinity),
    );
    positionChild(#main, Offset.zero);
    final footer = layoutChild(#footer, BoxConstraints.tightFor(width: size.width));
    // The main zone grows to fill the viewport; a taller page pushes the
    // footer below the viewport.
    positionChild(#footer, Offset(0, math.max(main.height, size.height - footer.height)));
  }

  @override
  bool shouldRelayout(_ScreenLayout old) => false;
}

/// The app skeleton at the compact size class: the page over a bottom bar.
class StudioScreen extends StatelessWidget {
  const StudioScreen({super.key, required this.colors, required this.page, required this.navigate});

  final StudioColors colors;
  final Widget page;
  final Navigate navigate;

  @override
  Widget build(BuildContext context) {
    return StudioScope(
      colors: colors,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: ColoredBox(
          color: colors.background,
          child: DefaultTextStyle(
            style: StudioType.body.copyWith(color: colors.onSurface),
            child: ClipRect(
              child: CustomMultiChildLayout(
                delegate: _ScreenLayout(),
                children: [
                  LayoutId(id: #main, child: page),
                  LayoutId(
                    id: #footer,
                    child: NavBar(
                      items: [
                        IconButton.visible(icon: 'agent', label: 'Feed', onPress: () => navigate('FEED-BY-WS')),
                        IconButton.visible(icon: 'host', label: 'Hosts', onPress: () => navigate('SSH-MACHINES')),
                        IconButton.visible(icon: 'key', label: 'Keys', onPress: () => navigate('AUT-KEYS-LIST')),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// The page (pages/feed.json)
// ---------------------------------------------------------------------------

/// The `feed` page in the state [state], with the fixtures it names.
///
/// Draws the nodes of the tree whose `when` holds for the state: the feed bar,
/// the sync failure, the empty feed, the Agents/Shells switch, the grouped
/// lists and the open buttons.
class FeedPage extends StatelessWidget {
  const FeedPage({super.key, required this.state, required this.fixtures, required this.colors, this.navigate = _ignore});

  final FeedState state;
  final Fixtures fixtures;
  final StudioColors colors;
  final Navigate navigate;

  static void _ignore(String _) {}

  @override
  Widget build(BuildContext context) {
    return StudioScreen(colors: colors, navigate: navigate, page: _FeedContent(state: state, fixtures: fixtures, navigate: navigate));
  }
}

class _FeedContent extends StatelessWidget {
  const _FeedContent({required this.state, required this.fixtures, required this.navigate});

  final FeedState state;
  final Fixtures fixtures;
  final Navigate navigate;

  @override
  Widget build(BuildContext context) {
    final b = FeedBindings(state: state, fixtures: fixtures);
    final onFeed = state.flag('screen', 'feed');

    final summary = <Widget>[
      if (state.flag('screen', ['feed', 'land', 'tab']))
        AppBar.feed(
          actions: [
            Button(kind: ButtonKind.ghost, label: 'Hosts', icon: 'host', onPress: () => navigate('NAV-HOST-SWITCHER')),
            Button(kind: ButtonKind.ghost, label: 'Agents', icon: 'agent', onPress: () => navigate('NAV-AGENTS')),
          ],
          triage: [Button(kind: ButtonKind.secondary, label: 'Triage', icon: 'blocked', onPress: () => navigate('NAV-TRIAGE'))],
        ),
    ];

    final sections = <Widget>[
      if (b.is_('agents', 'error'))
        Banner(
          kind: BannerKind.danger,
          title: 'Session sync failed',
          label: 'SSH and Channel 2 are open, but the initial snapshot timed out after retries.',
          icon: 'error',
          actions: [Button(kind: ButtonKind.secondary, label: 'Details', onPress: () => navigate('SSH-DIAG-OK'))],
        ),
      if (b.is_('agents', 'error'))
        StudioStack(
          gap: StudioSpace.s8,
          children: [
            if (b.one('hostDev') case final host?) hostRow(host, navigate),
            Button(kind: ButtonKind.primary, label: 'Resync', icon: 'refresh', onPress: () => navigate('FEED-SYNCING')),
          ],
        ),
      if (b.is_('workspaces', 'empty'))
        StudioStack(
          gap: StudioSpace.s12,
          children: [
            // An Icon in a Stack is stretched; it draws at its own size, at the start.
            const Align(alignment: Alignment.centerLeft, child: StudioIcon('workspace')),
            const StudioText('No open workspaces on active hosts', role: 'heading'),
            const StudioText('Create a workspace in Herdr on your desktop or server, or trigger a manual resync.', role: 'body'),
            Button(kind: ButtonKind.primary, label: 'Resync', icon: 'refresh', onPress: () => navigate('FEED-SYNCING')),
          ],
        ),
      if (onFeed && state.flag('tab', 'agents'))
        Segmented(options: const ['Agents', 'Shells'], value: 'Agents', onChange: (_) => navigate('FEED-SHELLS')),
      if (onFeed && state.flag('tab', 'shells'))
        Segmented(options: const ['Agents', 'Shells'], value: 'Shells', onChange: (_) => navigate('FEED-BY-WS')),
      if (onFeed && state.flag('list', 'agents') && b.is_('agents', 'typical'))
        GroupedCollection(records: b.many('agents'), workspaces: b.many('workspaces'), row: agentRow),
      if (onFeed && state.flag('list', 'shells') && b.is_('shells', 'typical'))
        GroupedCollection(records: b.many('shells'), workspaces: b.many('workspaces'), row: shellRow),
      if (onFeed && state.flag('list', ['agents', 'shells']))
        StudioInline(
          gap: StudioSpace.s8,
          children: [
            Button(kind: ButtonKind.ghost, label: 'Open terminal', icon: 'fullscreen', onPress: () => navigate('TERM-FULL-PREVIEW')),
            Button(kind: ButtonKind.ghost, label: 'Expand inline', icon: 'chevron-down', onPress: () => navigate('FEED-INLINE-OPEN')),
          ],
        ),
    ];

    return Padding(
      padding: const EdgeInsets.all(StudioSpace.s16),
      child: StudioStack(
        gap: StudioSpace.s16,
        children: [
          const StudioText('Feed', role: 'title'),
          if (summary.isNotEmpty) StudioStack(gap: StudioSpace.s8, children: summary),
          if (sections.isNotEmpty) StudioStack(gap: StudioSpace.s8, children: sections),
        ],
      ),
    );
  }
}
