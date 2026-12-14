import 'package:material_ui/material_ui.dart';

final class Strings {
  const Strings._(this._fr);

  final bool _fr;

  static Strings of(BuildContext context) =>
      Strings._(Localizations.localeOf(context).languageCode == 'fr');

  String get home => _fr ? 'Accueil' : 'Home';
  String get explore => _fr ? 'Explorer' : 'Explore';
  String get library => _fr ? 'Bibliothèque' : 'Library';
  List<String> get universes => _fr ? ['Musique', 'Vidéo', 'Livres'] : ['Music', 'Video', 'Books'];
  String get search => _fr ? 'Rechercher' : 'Search';
  String get settings => _fr ? 'Réglages' : 'Settings';
  String get system => _fr ? 'Système' : 'System';
  String get listen => _fr ? 'Écouter' : 'Listen';
  String get discovery => _fr ? 'Découverte du jour' : 'A new find';
  String get repeat => _fr ? 'En boucle' : 'On repeat';
  String get forYou => _fr ? 'Pour toi' : 'For you';
  String get more => _fr ? 'Hors des radars' : 'Off the radar';
  String get favorites => _fr ? 'Favoris' : 'Favorites';
  String get all => _fr ? 'Tout' : 'All';
  String get noResults => _fr ? 'Aucun résultat' : 'No results';
  String get noContent => _fr ? 'Aucun contenu pour le moment' : 'No content yet';
  String get play => _fr ? 'Lire' : 'Play';
  String get playing => _fr ? 'En lecture' : 'Now playing';
  String get pause => 'Pause';
  String get addFavorite => _fr ? 'Ajouter aux favoris' : 'Add to favorites';
  String get removeFavorite => _fr ? 'Retirer des favoris' : 'Remove from favorites';
  String get disconnected => _fr ? 'Lecteur déconnecté' : 'Player disconnected';
  String get storage => _fr ? 'Bibliothèque inaccessible' : 'Cannot access library';
  String get favoriteFailed =>
      _fr ? 'Impossible de modifier les favoris' : 'Could not update favorites';
  String get offline => _fr ? 'Hors connexion' : 'Offline';
  String get unavailable => _fr ? 'Piste indisponible' : 'Track unavailable';
  String get failed => _fr ? 'Échec de la lecture' : 'Playback failed';
  String get empty => _fr ? 'Aucune piste sélectionnée' : 'No track selected';
  String get progress => _fr ? 'Progression de la lecture' : 'Playback progress';
}
