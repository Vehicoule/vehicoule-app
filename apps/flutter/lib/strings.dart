import 'package:material_ui/material_ui.dart';

final class Strings {
  const Strings._(this._fr);

  final bool _fr;

  static Strings of(BuildContext context) =>
      Strings._(Localizations.localeOf(context).languageCode == 'fr');

  String get localMusic => _fr ? 'Musique locale' : 'Local music';
  String get play => _fr ? 'Lire' : 'Play';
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
