import 'package:material_ui/material_ui.dart';

import '../strings.dart';

/// English and French copy for the live Home surfaces: attributed remote
/// shelves, offline hints and the shelf detail page.
final class HomeStrings {
  const HomeStrings._(this._fr);

  final bool _fr;

  static HomeStrings of(BuildContext context) => HomeStrings._(Strings.of(context).isFrench);

  // ── Attributed remote shelves ──

  /// Accessibility label tying a shelf to its provider (PLAN.md §2).
  String providerAttribution(String provider) =>
      _fr ? 'Fourni par $provider' : 'Provided by $provider';

  String get pullToRefresh => _fr ? 'Tirez pour actualiser' : 'Pull to refresh';

  String get refresh => _fr ? 'Actualiser' : 'Refresh';

  String get offlineEmptyHint => _fr
      ? 'Aucun catalogue à afficher. Installez une source ou réessayez plus tard.'
      : 'No catalog to show. Install a source or try again later.';

  String get manageSources => _fr ? 'Gérer les sources' : 'Manage sources';

  String openShelf(String title) => _fr ? 'Ouvrir $title' : 'Open $title';

  // ── Shelf detail page ──

  String get play => _fr ? 'Lire' : 'Play';
  String get tracks => _fr ? 'Titres' : 'Tracks';
  String get loading => _fr ? 'Chargement…' : 'Loading…';
  String get retry => _fr ? 'Réessayer' : 'Retry';
  String get empty => _fr ? 'Aucun titre dans cette sélection.' : 'No tracks in this selection.';
  String get loadFailed =>
      _fr ? 'Impossible de charger cette sélection.' : 'Could not load this selection.';
  String get refreshFailed =>
      _fr ? 'Impossible d’actualiser l’accueil.' : 'Could not refresh Home.';
  String get explicit => _fr ? 'Explicite' : 'Explicit';
  String get back => _fr ? 'Retour' : 'Back';
  String get playlist => _fr ? 'Playlist' : 'Playlist';

  String playTrack(String title) => _fr ? 'Lire $title' : 'Play $title';
}
