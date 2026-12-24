import 'package:material_ui/material_ui.dart';

import '../strings.dart';

/// English and French copy for Explore provider attribution and the offline
/// no-plugins empty state. Kept beside the Explore sources so the shared
/// [Strings] class stays untouched.
final class ExploreStrings {
  const ExploreStrings._(this._fr);

  final bool _fr;

  static ExploreStrings of(BuildContext context) => ExploreStrings._(Strings.of(context).isFrench);

  /// Shown as a subtle monochrome badge on shelves supplied by a remote
  /// provider plugin, e.g. "Deezer" or "Qobuz".
  String providerBadge(String providerName) => providerName;

  /// Accessibility hint announcing that a shelf comes from a remote provider.
  String providerAttribution(String providerName) =>
      _fr ? 'Fourni par $providerName' : 'Provided by $providerName';

  /// Offline empty state shown in release builds when no catalog plugin is
  /// installed. Local files stay available in Library.
  String get offlineTitle => _fr ? 'Aucune source en ligne activée' : 'No online source enabled';

  String get offlineExplanation => _fr
      ? 'Aucune source en ligne activée — vos fichiers locaux restent dans la Bibliothèque.'
      : 'No online source enabled — local files stay available in Library.';

  /// Call-to-action pill opening the Sources & Plugins settings page.
  String get openSources => _fr ? 'Ouvrir Sources & Plugins' : 'Open Sources & Plugins';

  /// Loading copy shown while a remote catalog plugin is fetching shelves.
  String get loading => _fr ? 'Chargement du catalogue…' : 'Loading catalog…';

  /// Error copy shown when a remote catalog plugin load fails.
  String get loadFailed =>
      _fr ? 'Impossible de charger le catalogue en ligne.' : 'Could not load online catalog.';

  /// Action label to retry loading the remote catalog.
  String get retry => _fr ? 'Réessayer' : 'Retry';

  /// Loading copy shown while a category drill-down page is fetching.
  String get loadingCategory => _fr ? 'Chargement de la catégorie…' : 'Loading category…';

  /// Error copy shown when a category drill-down load fails.
  String get categoryLoadFailed => _fr
      ? 'Impossible de charger cette catégorie.'
      : 'Could not load this category.';

  /// Detail copy shown when the provider rate-limits a category drill-down.
  String get categoryRateLimited => _fr
      ? 'Trop de requêtes — veuillez réessayer dans quelques instants.'
      : 'Too many requests — please retry in a moment.';

  /// Detail copy shown when the provider browse response is too large.
  String get categoryBrowseTooLarge => _fr
      ? 'Le contenu de cette catégorie est trop volumineux.'
      : 'This category content is too large to load.';
}
