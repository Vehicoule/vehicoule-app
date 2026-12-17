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
  String get listen => _fr ? 'Écouter' : 'Listen';
  String get discovery => _fr ? 'Découverte du jour' : 'A new find';
  String get repeat => _fr ? 'En boucle' : 'On repeat';
  String get quickPicks => _fr ? 'Accès rapide' : 'Quick picks';
  String get forYou => _fr ? 'Pour toi' : 'For you';
  String get more => _fr ? 'Hors des radars' : 'Off the radar';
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

  String get openPlayer => _fr ? 'Ouvrir le lecteur' : 'Open player';
  String get collapse => _fr ? 'Réduire' : 'Collapse';
  String get next => _fr ? 'Suivant' : 'Next';
  String get previous => _fr ? 'Précédent' : 'Previous';
  String get coming => _fr ? 'À suivre' : 'Up next';
  String get addToPlaylist => _fr ? 'Ajouter à une playlist' : 'Add to playlist';
  String get download => _fr ? 'Télécharger' : 'Download';
  String get shuffle => _fr ? 'Aléatoire' : 'Shuffle';
  String get repeatMode => _fr ? 'Répéter' : 'Repeat';
  String get repeatAll => _fr ? 'Répéter tout' : 'Repeat all';
  String get repeatOne => _fr ? 'Répéter le titre' : 'Repeat one';
  String get lyrics => _fr ? 'Paroles' : 'Lyrics';
  String get closeLyrics => _fr ? 'Fermer les paroles' : 'Close lyrics';
  List<String> get previewLyrics => _fr
      ? const [
          'Quand la nuit descend',
          'Les lumières du port',
          'Dessinent sur la mer',
          'Une ville à l’envers',
          'On remonte le quai',
          'Sans regarder l’heure',
          'Au bout de la jetée',
          'Il reste un peu de jour',
        ]
      : const [
          'When the evening falls',
          'All the harbour lights',
          'Draw across the water',
          'An upside-down town',
          'We walk up the quay',
          'Losing track of time',
          'At the end of the pier',
          'A little daylight stays',
        ];
}
