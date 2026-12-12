import 'package:flutter/widgets.dart';

enum _TwoFingerGesture { undecided, swipe, pinch }

/// A single listener arbitrates two-finger gestures without claiming the
/// one-finger scroll, selection or back gesture.
class TerminalGestureHost extends StatefulWidget {
  const TerminalGestureHost({
    super.key,
    required this.child,
    this.onSwipePrevious,
    this.onSwipeNext,
    this.onPinch,
    this.onPinchEnd,
    this.onScrollLock,
  });

  final Widget child;
  final VoidCallback? onSwipePrevious;
  final VoidCallback? onSwipeNext;
  final void Function(double scale, Offset start, Offset current)? onPinch;
  final VoidCallback? onPinchEnd;
  final ValueChanged<bool>? onScrollLock;

  @override
  State<TerminalGestureHost> createState() => _TerminalGestureHostState();
}

class _TerminalGestureHostState extends State<TerminalGestureHost> {
  final _pointers = <int, Offset>{};
  (int, int)? _pair;
  _TwoFingerGesture _gesture = _TwoFingerGesture.undecided;
  bool _locked = false;
  double _startDistance = 0;
  Offset _startCenter = Offset.zero;

  void _down(PointerDownEvent event) {
    _pointers[event.pointer] = event.localPosition;
    if (_gesture != _TwoFingerGesture.undecided ||
        _pair != null ||
        _pointers.length != 2) {
      return;
    }
    final a = _pointers.keys.first;
    final b = event.pointer;
    _pair = (a, b);
    _startCenter = (_pointers[a]! + _pointers[b]!) / 2;
    _startDistance = (_pointers[a]! - _pointers[b]!).distance;
    if (!_locked) {
      setState(() => _locked = true);
      widget.onScrollLock?.call(true);
    }
  }

  void _move(PointerMoveEvent event) {
    if (!_pointers.containsKey(event.pointer)) return;
    _pointers[event.pointer] = event.localPosition;
    final pair = _pair;
    if (pair == null || _gesture == _TwoFingerGesture.swipe) return;
    final a = _pointers[pair.$1]!;
    final b = _pointers[pair.$2]!;
    final center = (a + b) / 2;
    final delta = center - _startCenter;
    final scale = _startDistance == 0 ? 1.0 : (a - b).distance / _startDistance;
    if (_gesture == _TwoFingerGesture.undecided) {
      final canSwipe =
          widget.onSwipePrevious != null || widget.onSwipeNext != null;
      if (canSwipe &&
          delta.dx.abs() >= 48 &&
          delta.dx.abs() > delta.dy.abs() * 1.3) {
        _gesture = _TwoFingerGesture.swipe;
        final swipe = delta.dx > 0
            ? widget.onSwipePrevious
            : widget.onSwipeNext;
        swipe?.call();
        return;
      }
      if (widget.onPinch != null && (scale <= 0.8 || scale >= 1.2)) {
        _gesture = _TwoFingerGesture.pinch;
      }
    }
    if (_gesture == _TwoFingerGesture.pinch) {
      widget.onPinch?.call(scale, _startCenter, center);
    }
  }

  void _end(int pointer) {
    _pointers.remove(pointer);
    final pair = _pair;
    if (pair != null && (pointer == pair.$1 || pointer == pair.$2)) {
      _pair = null;
    }
    if (_pointers.isNotEmpty || !_locked) return;
    if (_gesture == _TwoFingerGesture.pinch) widget.onPinchEnd?.call();
    _gesture = _TwoFingerGesture.undecided;
    setState(() => _locked = false);
    widget.onScrollLock?.call(false);
  }

  @override
  Widget build(BuildContext context) {
    final behavior = ScrollConfiguration.of(context);
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _down,
      onPointerMove: _move,
      onPointerUp: (event) => _end(event.pointer),
      onPointerCancel: (event) => _end(event.pointer),
      child: ScrollConfiguration(
        behavior: behavior.copyWith(
          physics: _locked ? const NeverScrollableScrollPhysics() : null,
        ),
        child: widget.child,
      ),
    );
  }
}
