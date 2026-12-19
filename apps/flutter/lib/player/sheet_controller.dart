import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show GestureBinding, TapGestureRecognizer, VelocityTracker, VerticalDragGestureRecognizer;
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

const _sheetSpring = SpringDescription(mass: 1, stiffness: 360, damping: 37);

/// Surface participating in vertical sheet drags.
enum SheetDragSurface { sheet, favorite, transport, play, timeline, queue }

/// Vertical resting detent of the player sheet.
enum SheetDetent { collapsed, expanded, detail }

/// Active detail surface when the sheet is at [SheetDetent.detail].
enum DetailPane { queue, lyrics }

/// Owns vertical detent springs, multi-pointer drag handoffs, overscroll pull,
/// snapshot freezing, and keyboard focus restoration for [PlayerSheet].
class PlayerSheetController extends ChangeNotifier {
  PlayerSheetController({
    required TickerProvider vsync,
    required this._maxDetent,
    required this.queueScroll,
    required this.isMounted,
    required this.isReduced,
  }) : motion = AnimationController(vsync: vsync, upperBound: 2),
       entrance = AnimationController(vsync: vsync, value: 1, duration: Durations.medium2),
       detailMode = AnimationController(vsync: vsync, value: 0) {
    animation = Listenable.merge([motion, entrance, detailMode, this]);
  }

  int _maxDetent;
  bool _canShowLyrics = true, _hasQueue = true;
  // A lyrics-only detail is reachable by its button, never by dragging into an empty queue.
  int get maxDetent => _hasQueue || lyrics ? _maxDetent : 1;
  int _interactionGeneration = 0, _displayedGeneration = 0;
  int get interactionGeneration => _interactionGeneration;
  final _held = <int>{};
  final ScrollController queueScroll;
  final bool Function() isMounted;
  final bool Function() isReduced;
  final AnimationController motion, entrance, detailMode;
  late final Listenable animation;
  final sheetFocus = FocusNode(debugLabel: 'PlayerSheet', skipTraversal: true);
  final openFocus = FocusNode(debugLabel: 'OpenPlayer');

  FocusNode? _returnFocus;
  double _distance = 1, _range = 180;
  int target = 0;
  bool lyrics = false, _hasTrack = false;

  final _bodyPointers = <int, VelocityTracker>{};
  PointerMoveEvent? _bodyMove;
  int? _pullPointer, _holdPointer, _sheetPointer;
  SheetDragSurface? _sheetDragOwner;

  SheetDetent get detent => switch (target) {
    0 => SheetDetent.collapsed,
    1 => SheetDetent.expanded,
    _ => SheetDetent.detail,
  };
  DetailPane get detailPane => lyrics ? DetailPane.lyrics : DetailPane.queue;

  bool get dragging => _pullPointer != null || _sheetDragOwner != null;
  bool get draggingQueue => _sheetDragOwner == .queue;
  bool get draggingTimeline => _sheetDragOwner == .timeline;
  bool get rowsSettled =>
      !dragging && motion.value == target && !motion.isAnimating && !detailMode.isAnimating;
  double get lyricsBlend => detailMode.value;
  bool get lyricsDocked => lyrics && (motion.value - 1) * detailMode.value >= .36;
  bool get isOpen => _hasTrack && (motion.value > 0 || target > 0 || dragging);

  void updateMetrics({
    required bool hasTrack,
    required double distance,
    required double range,
    required int maxDetent,
    required bool canShowLyrics,
    required bool hasQueue,
  }) {
    _maxDetent = maxDetent;
    _canShowLyrics = canShowLyrics;
    _hasQueue = hasQueue;
    if (!canShowLyrics && (lyrics || detailMode.value != 0 || detailMode.isAnimating)) {
      lyrics = false;
      detailMode.value = 0;
    }
    if (target > this.maxDetent || motion.value > this.maxDetent) {
      _invalidatePointers();
      _clearPointers();
      target = math.min(target, this.maxDetent);
      motion.value = target.toDouble();
      if (target == 0) _restoreFocus();
    }
    _hasTrack = hasTrack;
    _distance = distance;
    _range = range;
  }

  // cancelPointer queues cancellation. Reject an up event delivered before
  // the new frame has installed its hit-test and focus gates, too.
  void syncInteractionFrame() => _displayedGeneration = _interactionGeneration;

  bool get canInteract =>
      isMounted() && !dragging && _displayedGeneration == _interactionGeneration;

  VoidCallback? admit(VoidCallback? command) => command == null
      ? null
      : () {
          if (canInteract) command();
        };

  void playEntrance() {
    if (!isReduced()) entrance.forward(from: 0);
  }

  void handleTrackCleared() {
    _invalidatePointers();
    _hasTrack = false;
    target = 0;
    lyrics = false;
    _clearPointers();
    detailMode.value = 0;
    motion.reset();
    _restoreFocus();
  }

  void syncReducedMotion() {
    if (!isReduced()) return;
    if (entrance.isAnimating || entrance.value != 1) entrance.value = 1;
    if (!dragging && _holdPointer == null) {
      final modeEnd = target == 2 && lyrics ? 1.0 : 0.0;
      if (detailMode.isAnimating || detailMode.value != modeEnd) {
        detailMode.value = modeEnd;
        if (target == 2 && lyrics && queueScroll.hasClients) queueScroll.jumpTo(0);
      }
      if (motion.isAnimating || motion.value != target) {
        motion.value = target.toDouble();
        if (target < 2) {
          lyrics = false;
          if (queueScroll.hasClients) queueScroll.jumpTo(0);
        }
        if (target == 0) _restoreFocus();
      }
    }
  }

  // The root listener sees the shell, sheet controls and detail lists together.
  void onPointerDown(PointerDownEvent event) {
    if (!isMounted()) return;
    if (dragging) {
      GestureBinding.instance.cancelPointer(event.pointer);
    } else {
      _held.add(event.pointer);
    }
  }

  void _invalidatePointers([int? owner]) {
    _interactionGeneration++;
    for (final pointer in _held) {
      if (pointer != owner) GestureBinding.instance.cancelPointer(pointer);
    }
    _held.removeWhere((pointer) => pointer != owner);
  }

  void _clearPointers() {
    _bodyPointers.clear();
    _bodyMove = null;
    _pullPointer = _holdPointer = _sheetPointer = null;
    _sheetDragOwner = null;
  }

  void _focusSheet() {
    final current = FocusManager.instance.primaryFocus;
    if (_returnFocus == null &&
        current != null &&
        current != sheetFocus &&
        current.context != null) {
      _returnFocus = current;
    }
    sheetFocus.requestFocus();
  }

  void _restoreFocus() {
    final node = _returnFocus;
    if (node == null) {
      if (sheetFocus.hasPrimaryFocus) sheetFocus.unfocus();
      return;
    }
    void restore() {
      if (!isMounted() || isOpen || _returnFocus != node) return;
      _returnFocus = null;
      if (node.context != null && node.canRequestFocus) {
        node.requestFocus();
      } else if (sheetFocus.hasPrimaryFocus) {
        sheetFocus.unfocus();
      }
    }

    if (node.context != null && node.canRequestFocus) {
      restore();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => restore());
    }
  }

  void settle(int open, [double velocity = 0]) {
    final clamped = open.clamp(0, maxDetent);
    _invalidatePointers();
    if (clamped > 0 && target == 0) _focusSheet();
    _clearPointers();
    target = clamped;
    notifyListeners();
    _animateToTarget(velocity);
  }

  void _animateToTarget(double velocity) {
    final clamped = target;
    final end = clamped.toDouble();
    final modeEnd = lyrics ? 1.0 : 0.0;
    void finish() {
      if (!isMounted() || target != clamped) return;
      if (clamped < 2) {
        lyrics = false;
        detailMode.value = 0;
        if (queueScroll.hasClients) queueScroll.jumpTo(0);
      }
      if (clamped == 0) _restoreFocus();
    }

    if (isReduced()) {
      motion.value = end;
      detailMode.value = clamped == 2 ? modeEnd : 0;
      if (clamped == 2 && lyrics && queueScroll.hasClients) queueScroll.jumpTo(0);
      finish();
      return;
    }

    if (clamped < 2) {
      detailMode.stop();
    } else if (detailMode.value != modeEnd) {
      if (motion.value <= 1) {
        detailMode.value = modeEnd;
      } else {
        detailMode
            .animateWith(
              SpringSimulation(_sheetSpring, detailMode.value, modeEnd, 0, snapToEnd: true),
            )
            .then((_) {
              if (isMounted() &&
                  target == 2 &&
                  lyrics &&
                  detailMode.value == 1 &&
                  queueScroll.hasClients) {
                queueScroll.jumpTo(0);
              }
            });
      }
    }

    if (motion.value == end && !motion.isAnimating && velocity == 0) {
      finish();
      return;
    }

    motion
        .animateWith(SpringSimulation(_sheetSpring, motion.value, end, velocity, snapToEnd: true))
        .then((_) => finish());
  }

  void openDetail(bool words) {
    if (_maxDetent < 2 || (words ? !_canShowLyrics : !_hasQueue)) return;
    lyrics = words;
    settle(2);
  }

  void handleBack() => settle(target == 2 || (dragging && motion.value > 1) ? 1 : 0);

  void _dragUpdate(double dy) {
    final px =
        _distance * motion.value.clamp(0.0, 1.0) + _range * math.max(0, motion.value - 1) - dy;
    final value = px <= _distance ? px / _distance : 1 + (px - _distance) / _range;
    motion.value = math.min(value, maxDetent.toDouble());
  }

  void _dragRelease(double velocity) {
    final pos = motion.value;
    final fling = velocity.abs() > 280;
    // A stationary catch resumes its spring. A short flick still has velocity.
    if (_holdPointer != null && !fling) return settle(target);
    // A short flick from rest crosses the nearest detent; a long drag arriving shy does not skip.
    final from = (pos - target).abs() < .065 ? target.toDouble() : pos;
    final stop = fling ? (velocity < 0 ? from.floor() + 1 : from.ceil() - 1) : pos.round();
    settle(stop, (-velocity / (pos > 1 ? _range : _distance)).clamp(-3, 3));
  }

  void onBodyPointerMove(PointerMoveEvent event) {
    final tracker = _bodyPointers[event.pointer];
    if (tracker == null) return;
    tracker.addPosition(event.timeStamp, event.position);
    _bodyMove = event;
    if (_pullPointer == event.pointer) _dragUpdate(event.delta.dy);
  }

  void endBodyPull(PointerEvent event) {
    if (!isMounted()) return;
    _held.remove(event.pointer);
    final tracker = _bodyPointers.remove(event.pointer);
    if (_bodyMove?.pointer == event.pointer) _bodyMove = null;
    if (_pullPointer != event.pointer) return;
    _pullPointer = null;
    if (event is PointerCancelEvent) {
      settle(target);
    } else {
      _dragRelease(tracker?.getVelocity().pixelsPerSecond.dy ?? 0);
    }
  }

  /// Hands off leading-edge overscroll on detail lists (queue/lyrics) to the sheet pull.
  Widget wrapDetailBody({required bool active, required Widget child}) => Listener(
    onPointerDown: (e) {
      if (isMounted() && active && !dragging) {
        _bodyPointers[e.pointer] = VelocityTracker.withKind(e.kind)
          ..addPosition(e.timeStamp, e.position);
      }
    },
    child: NotificationListener<OverscrollNotification>(
      onNotification: (n) {
        final details = n.dragDetails;
        final move = _bodyMove;
        if (details != null &&
            n.overscroll < 0 &&
            move != null &&
            (move.position - details.globalPosition).distance < 1.0 &&
            !dragging) {
          _holdPointer = null;
          _pullPointer = move.pointer;
          _invalidatePointers(move.pointer);
          notifyListeners();
          motion.stop();
          detailMode.stop();
          _dragUpdate(-n.overscroll);
        }
        return false;
      },
      child: child,
    ),
  );

  void _startDrag(SheetDragSurface owner, int? pointer) {
    if (!isMounted() || pointer == null || _bodyPointers.isNotEmpty || dragging) return;
    _sheetPointer = pointer;
    _invalidatePointers(pointer);
    if (_holdPointer != _sheetPointer) _holdPointer = null;
    if (target == 0) _focusSheet();
    _sheetDragOwner = owner;
    if (motion.value <= 1 && target != 2) {
      lyrics = false;
      detailMode.value = 0;
    }
    notifyListeners();
    motion.stop();
    detailMode.stop();
  }

  /// Attaches vertical sheet drag handling and in-flight spring catch to a control surface.
  Widget wrapSheetGesture({
    required SheetDragSurface owner,
    bool tapToOpen = false,
    Widget? child,
  }) => Listener(
    onPointerDown: (e) {
      if (!isMounted() || dragging) return;
      if ((motion.isAnimating || detailMode.isAnimating) &&
          _bodyPointers.isEmpty &&
          _holdPointer == null &&
          !dragging) {
        _holdPointer = e.pointer;
        motion.stop();
        detailMode.stop();
      }
    },
    onPointerCancel: (e) {
      if (!isMounted()) return;
      if ((_sheetDragOwner == owner && _sheetPointer == e.pointer) || _holdPointer == e.pointer) {
        settle(target);
      }
    },
    onPointerUp: (e) {
      if (!isMounted()) return;
      if (!dragging && _holdPointer == e.pointer) {
        _holdPointer = null;
        final modeEnd = lyrics ? 1.0 : 0.0;
        if (motion.value != target || (target == 2 && detailMode.value != modeEnd)) {
          // A stationary catch resumes the existing transition. Its own tap
          // can still reverse that transition when the gesture arena resolves.
          _animateToTarget(0);
        }
      }
    },
    child: Builder(
      builder: (context) {
        final settings = MediaQuery.maybeGestureSettingsOf(context);
        return RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          gestures: {
            if (tapToOpen)
              TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                TapGestureRecognizer.new,
                (tap) => tap
                  ..gestureSettings = settings
                  ..onTap = admit(() => settle(1)),
              ),
            _SheetDragRecognizer: GestureRecognizerFactoryWithHandlers<_SheetDragRecognizer>(
              _SheetDragRecognizer.new,
              (drag) => drag
                ..gestureSettings = settings
                ..onStart = (_) {
                  _startDrag(owner, drag.startPointer);
                }
                ..onUpdate = (d) {
                  if (isMounted() && _sheetDragOwner == owner) {
                    _holdPointer = null;
                    _dragUpdate(d.delta.dy);
                  }
                }
                ..onCancel = () {
                  if (isMounted() && _sheetDragOwner == owner) settle(target);
                }
                ..onEnd = (d) {
                  if (isMounted() && _sheetDragOwner == owner) {
                    _dragRelease(d.velocity.pixelsPerSecond.dy);
                  }
                },
            ),
          },
          child: child,
        );
      },
    ),
  );

  @override
  void dispose() {
    sheetFocus.dispose();
    openFocus.dispose();
    detailMode.dispose();
    entrance.dispose();
    motion.dispose();
    super.dispose();
  }
}

// DragStartDetails omits the pointer. Resolving a drag can accept several
// arena entries synchronously, in a different order from the move that won.
class _SheetDragRecognizer extends VerticalDragGestureRecognizer {
  final _allowed = <int>{};
  int? _moving, _accepted;

  int? get startPointer => _moving ?? _accepted;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _allowed.add(event.pointer);
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent && _allowed.contains(event.pointer)) {
      _moving = event.pointer;
    }
    super.handleEvent(event);
    _moving = null;
  }

  @override
  void acceptGesture(int pointer) {
    // An uncontested surface can win on down, before any move.
    if (_allowed.contains(pointer)) _accepted = pointer;
    super.acceptGesture(pointer);
  }

  @override
  void stopTrackingPointer(int pointer) {
    // Covers arena rejection, changed buttons, cancellation and release.
    _allowed.remove(pointer);
    if (_moving == pointer) _moving = null;
    if (_accepted == pointer) _accepted = null;
    super.stopTrackingPointer(pointer);
  }
}
