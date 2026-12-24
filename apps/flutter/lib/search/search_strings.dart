import 'package:material_ui/material_ui.dart';

import '../strings.dart';
import 'search_models.dart';

/// English and French copy for the unified and local-only Search surfaces.
final class SearchStrings {
  const SearchStrings._(this._fr);

  final bool _fr;

  static SearchStrings of(BuildContext context) => SearchStrings._(Strings.of(context).isFrench);

  // ── Hints ──

  String get hintUnified => _fr
      ? 'Rechercher titres, albums, artistes, paroles…'
      : 'Search tracks, albums, artists, lyrics…';
  String get hintLocal => _fr ? 'Rechercher dans votre bibliothèque…' : 'Search your library…';

  // ── Section headers ──

  String get sectionLocal => _fr ? 'Dans votre bibliothèque' : 'In your library';
  String get sectionOnline => _fr ? 'En ligne' : 'Online';
  String get sectionLyrics => _fr ? 'Paroles' : 'Lyrics';
  String get sectionRecent => _fr ? 'Recherches récentes' : 'Recent searches';

  // ── Kind filter pills ──

  String kindLabel(SearchKind kind) => switch (kind) {
    SearchKind.all => _fr ? 'Tout' : 'All',
    SearchKind.tracks => _fr ? 'Titres' : 'Tracks',
    SearchKind.albums => _fr ? 'Albums' : 'Albums',
    SearchKind.artists => _fr ? 'Artistes' : 'Artists',
    SearchKind.playlists => _fr ? 'Playlists' : 'Playlists',
    SearchKind.lyrics => _fr ? 'Paroles' : 'Lyrics',
  };

  // ── Actions ──

  String get save => _fr ? 'Enregistrer' : 'Save';
  String get saved => _fr ? 'Enregistré' : 'Saved';
  String get retry => _fr ? 'Réessayer' : 'Retry';
  String get clear => _fr ? 'Effacer' : 'Clear';
  String get clearHistory => _fr ? 'Tout effacer' : 'Clear all';
  String get back => _fr ? 'Retour' : 'Back';

  // ── Empty states ──

  String get emptyPrompt => _fr
      ? 'Trouve des titres, albums, artistes et paroles dans toutes tes sources.'
      : 'Find tracks, albums, artists and lyrics across all your sources.';
  String get emptyPromptLocal => _fr
      ? 'Retrouve la musique enregistrée dans ta bibliothèque.'
      : 'Find music saved in your library.';
  String noResultsFor(String query) =>
      _fr ? 'Aucun résultat pour « $query »' : 'No results for “$query”';

  // ── Partial failure banner ──

  String partialFailureNames(List<String> names) => _fr
      ? 'Certaines sources sont indisponibles : ${names.join(', ')}'
      : 'Some sources are unavailable: ${names.join(', ')}';

  // ── Kind capability-gap hint ──

  String kindGapNames(List<String> names, SearchKind kind) => _fr
      ? 'La recherche « ${kindLabel(kind)} » n’est pas prise en charge par : ${names.join(', ')}'
      : '${kindLabel(kind)} search isn’t supported by: ${names.join(', ')}';

  // ── Typed error messages for every SearchProblem ──

  String problemMessage(SearchProblem problem) => switch (problem) {
    SearchProblem.disconnected =>
      _fr
          ? 'Connexion à l’application interrompue.'
          : 'Connection to the app service was interrupted.',
    SearchProblem.offline =>
      _fr
          ? 'Hors connexion. Connecte-toi à Internet et réessaie.'
          : 'You are offline. Connect to the internet and try again.',
    SearchProblem.timeout =>
      _fr ? 'La requête a expiré. Réessaie.' : 'The request timed out. Try again.',
    SearchProblem.revoked =>
      _fr ? 'L’accès à une source a été révoqué.' : 'Access to a source was revoked.',
    SearchProblem.noProvider =>
      _fr
          ? 'Aucune source active. Installe un plugin ou importe des fichiers.'
          : 'No active source. Install a plugin or import files.',
    SearchProblem.storage => _fr ? 'Stockage local inaccessible.' : 'Local storage is unavailable.',
    SearchProblem.failed =>
      _fr ? 'Une erreur est survenue. Réessaie.' : 'Something went wrong. Try again.',
  };

  // ── Semantic labels ──

  String get searchFieldLabel => _fr ? 'Champ de recherche' : 'Search field';
  String get clearSearchLabel => _fr ? 'Effacer la recherche' : 'Clear search';
  String removeHistoryLabel(String query) => _fr
      ? 'Supprimer « $query » de l’historique'
      : 'Remove “$query” from history';
  String saveSemantics(String title) =>
      _fr ? 'Enregistrer $title dans la bibliothèque' : 'Save $title to your library';
  String savedSemantics(String title) =>
      _fr ? '$title enregistré dans la bibliothèque' : '$title saved to your library';
  String providerBadge(String providerName) =>
      _fr ? 'Source : $providerName' : 'Source: $providerName';
  String get explicitLabel => _fr ? 'Contenu explicite' : 'Explicit content';
}
