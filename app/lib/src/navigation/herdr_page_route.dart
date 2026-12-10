import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// Uses platform page transitions and their native back gestures.
class HerdrPageRoute<T> extends MaterialPageRoute<T> {
  HerdrPageRoute({
    required super.builder,
    super.settings,
    this.instant = false,
  });

  final bool instant;
  Route<dynamic>? nextRoute;

  bool get _reduceMotion {
    final context = navigator?.context;
    return context != null &&
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false);
  }

  @override
  Duration get transitionDuration =>
      instant || _reduceMotion ? Duration.zero : super.transitionDuration;

  @override
  Duration get reverseTransitionDuration =>
      navigator?.userGestureInProgress != true && (instant || _reduceMotion)
      ? Duration.zero
      : super.reverseTransitionDuration;

  @override
  TickerFuture didPush() {
    controller?.duration = transitionDuration;
    return super.didPush();
  }

  @override
  bool didPop(T? result) {
    controller?.reverseDuration = reverseTransitionDuration;
    return super.didPop(result);
  }

  @override
  void didChangeNext(Route<dynamic>? nextRoute) {
    this.nextRoute = nextRoute;
    super.didChangeNext(nextRoute);
  }
}

/// Defers stack changes while a gesture or a terminal entrance owns the
/// animation controller. A pop can interrupt the entrance permanently.
bool deferNavigation(
  NavigatorState navigator,
  Route<dynamic>? terminal,
  VoidCallback retry,
) {
  final gesture = navigator.userGestureInProgressNotifier;
  if (gesture.value) {
    void onGesture() {
      if (gesture.value) return;
      gesture.removeListener(onGesture);
      retry();
    }

    gesture.addListener(onGesture);
    return true;
  }
  final animation = terminal is TransitionRoute<dynamic> && terminal.isActive
      ? terminal.animation
      : null;
  if (animation == null || animation.status == AnimationStatus.completed) {
    return false;
  }
  var waiting = true;
  void finish(AnimationStatus status) {
    if (!waiting ||
        (status != AnimationStatus.completed &&
            status != AnimationStatus.dismissed)) {
      return;
    }
    waiting = false;
    animation.removeStatusListener(finish);
    retry();
  }

  animation.addStatusListener(finish);
  unawaited(terminal!.popped.then((_) => finish(AnimationStatus.dismissed)));
  return true;
}

class FeedTerminalRoute extends HerdrPageRoute<void> {
  FeedTerminalRoute({
    required String mode,
    required WidgetBuilder builder,
    required VoidCallback onExit,
    required this.onDiscard,
  }) : super(
         settings: RouteSettings(name: '/feed/terminal/$mode'),
         builder: (context) => PopScope<void>(
           onPopInvokedWithResult: (didPop, _) {
             if (didPop) onExit();
           },
           child: builder(context),
         ),
       );

  final VoidCallback onDiscard;
}
