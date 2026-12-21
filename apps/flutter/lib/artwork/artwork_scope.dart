import 'package:flutter/widgets.dart';

import 'artwork_store.dart';

/// Mounts the [ArtworkStore] for a subtree.
///
/// The store identity is stable for the scope's lifetime: [maybeOf] reads it
/// without registering an inherited dependency, so scrolling lists never
/// rebuild because of the scope. When replacing the store, mount a new subtree
/// (for example a keyed [ArtworkScope]) so covers resolve the new store.
class ArtworkScope extends InheritedWidget {
  const ArtworkScope({super.key, required this.store, required super.child});

  final ArtworkStore store;

  /// Returns the nearest mounted [ArtworkStore], or null when no [ArtworkScope]
  /// is above [context] (for example in isolated widget tests).
  static ArtworkStore? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ArtworkScope>()?.store;

  /// Returns the nearest mounted [ArtworkStore], asserting one exists.
  static ArtworkStore of(BuildContext context) {
    final store = maybeOf(context);
    assert(store != null, 'No ArtworkScope found in the given context');
    return store!;
  }

  @override
  bool updateShouldNotify(ArtworkScope oldWidget) => oldWidget.store != store;
}
