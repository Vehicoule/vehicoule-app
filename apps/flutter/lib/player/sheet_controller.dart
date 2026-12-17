import 'dart:math' as math;

import 'package:flutter/gestures.dart' show VelocityTracker;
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
    required this.maxDetent,
    required this.queueScroll,
    required this.isMounted,
    required this.isReduced,
  }) : motion = AnimationController(vsync: vsync, upperBound: maxDetent.toDouble()),
       entrance = AnimationController(vsync: vsync, value: 1, duration: Durations.medium2),
       detailMode = AnimationController(vsync: vsync, value: 0) {
    animation = Listenable.merge([motion, entrance, detailMode, this]);
  }

  final int maxDetent;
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
  bool get draggingTimeline => _sheetDragOwner == .timeline;
  bool get rowsSettled =>
      !dragging && motion.value == target && !motion.isAnimating && !detailMode.isAnimating;
  double get lyricsBlend => detailMode.value;
  bool get lyricsDocked => lyrics && (motion.value - 1) * detailMode.value >= .36;
  bool get isOpen => _hasTrack && (motion.value > 0 || target > 0 || dragging);

  void updateMetrics({required bool hasTrack, required double distance, required double range}) {
    _hasTrack = hasTrack;
    _distance = distance;
    _range = range;
  }

  void playEntrance() {
    if (!isReduced()) entrance.forward(from: 0);
  }

  void handleTrackCleared() {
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
    if (clamped > 0 && target == 0) _focusSheet();
    _clearPointers();
    target = clamped;
    notifyListeners();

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
    lyrics = words;
    settle(2);
  }

  void handleBack() => settle(target == 2 || (dragging && motion.value > 1) ? 1 : 0);

  void _dragUpdate(double dy) {
    final px =
        _distance * motion.value.clamp(0.0, 1.0) + _range * math.max(0, motion.value - 1) - dy;
    motion.value = px <= _distance ? px / _distance : 1 + (px - _distance) / _range;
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
      if (active && !dragging) {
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
            move.position == details.globalPosition &&
            !dragging) {
          _holdPointer = null;
          _pullPointer = move.pointer;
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

  /// Attaches vertical sheet drag handling and in-flight spring catch to a control surface.
  Widget wrapSheetGesture({
    required SheetDragSurface owner,
    bool tapToOpen = false,
    Widget? child,
  }) => Listener(
    onPointerDown: (e) {
      if (!dragging) _sheetPointer = e.pointer;
      if ((motion.isAnimating || detailMode.isAnimating) &&
          _bodyPointers.isEmpty &&
          _holdPointer == null &&
          !dragging) {
        _holdPointer = e.pointer;
        motion.stop();
        detailMode.stop();
      }
    },
    onPointerMove: (e) {
      if (!dragging) _sheetPointer = e.pointer;
    },
    onPointerCancel: (e) {
      if ((_sheetDragOwner == owner && _sheetPointer == e.pointer) || _holdPointer == e.pointer) {
        settle(target);
      }
    },
    onPointerUp: (e) {
      if (!dragging && _holdPointer == e.pointer) {
        _holdPointer = null;
        final modeEnd = lyrics ? 1.0 : 0.0;
        if (motion.value != target || (target == 2 && detailMode.value != modeEnd)) {
          settle(target);
        }
      }
    },
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: tapToOpen ? () => settle(1) : null,
      onVerticalDragStart: (_) {
        if (_bodyPointers.isNotEmpty || dragging) return;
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
      },
      onVerticalDragUpdate: (d) {
        if (_sheetDragOwner == owner) {
          _holdPointer = null;
          _dragUpdate(d.delta.dy);
        }
      },
      onVerticalDragCancel: () {
        if (_sheetDragOwner == owner) settle(target);
      },
      onVerticalDragEnd: (d) {
        if (_sheetDragOwner == owner) _dragRelease(d.velocity.pixelsPerSecond.dy);
      },
      child: child,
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
