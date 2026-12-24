import 'package:material_ui/material_ui.dart';

final class Strings {
  const Strings._(this._fr);

  final bool _fr;

  bool get isFrench => _fr;

  static Strings of(BuildContext context) =>
      Strings._(Localizations.localeOf(context).languageCode == 'fr');

  String get home => _fr ? 'Accueil' : 'Home';
  String get explore => _fr ? 'Explorer' : 'Explore';
  String get library => _fr ? 'Bibliothèque' : 'Library';
  List<String> get universes => _fr ? ['Musique', 'Vidéo', 'Livres'] : ['Music', 'Video', 'Books'];
  String get libraryReadFailed => _fr ? 'Titres aimés indisponibles' : 'Liked tracks unavailable';
  String get loadingLibrary => _fr ? 'Chargement de la bibliothèque…' : 'Loading library…';
  String get downloads => _fr ? 'Téléchargements' : 'Downloads';
  String get downloadsEntrySubtitle =>
      _fr ? 'Copies hors ligne et transferts' : 'Offline copies and transfers';
  String get earlierListening => _fr ? 'Plus tôt' : 'Earlier';
  String get listeningHistory => _fr ? 'Historique' : 'History';
  String get myTop => _fr ? 'Mon Top 50' : 'My Top 50';
  String get noListening => _fr ? 'Aucune écoute sur cette période.' : 'No plays in this period.';
  String get listeningFailed => _fr ? 'Écoutes indisponibles' : 'Listening activity unavailable';
  String get days30 => _fr ? '30 jours' : '30 days';
  String get months6 => _fr ? '6 mois' : '6 months';
  String get year => _fr ? '1 an' : '1 year';
  String playCount(int count) =>
      _fr ? (count == 1 ? '1 écoute' : '$count écoutes') : (count == 1 ? '1 play' : '$count plays');
  String get likedTracks => _fr ? 'Titres aimés' : 'Liked tracks';
  String get noLikes => _fr
      ? 'Touche le cœur d’un titre pour le retrouver ici.'
      : 'Tap the heart on a track to find it here.';
  String get retry => _fr ? 'Réessayer' : 'Try again';
  String get bloodHostUnavailableTitle =>
      _fr ? 'Hôte Blood indisponible' : 'Blood Core Host Unavailable';
  String get bloodHostUnavailableGuidance => _fr
      ? 'Installe le SDK Blood natif avec `sh tool/stage_blood_sdk.sh macos` ou définis `VEHICOULE_BLOOD_SDK_DIR`.'
      : 'Stage the native Blood SDK with `sh tool/stage_blood_sdk.sh macos` or set `VEHICOULE_BLOOD_SDK_DIR`.';
  String get bloodHostRetry => _fr ? 'Réessayer' : 'Retry';
  String get moreLikes => _fr ? 'Afficher la suite' : 'Show more';
  String get undo => _fr ? 'Annuler' : 'Undo';
  String removedLike(String title) =>
      _fr ? '« $title » retiré des titres aimés' : 'Removed “$title” from liked tracks';
  String get localAudio => _fr ? 'Musique locale' : 'Local music';
  String get audioCopy => _fr
      ? 'Une copie sera enregistrée dans l’application. Le fichier original restera intact.'
      : 'A copy will be saved in the app. Your original file stays untouched.';
  String get chooseAudio => _fr ? 'Choisir un fichier audio' : 'Choose an audio file';
  String get importing => _fr ? 'Import en cours…' : 'Importing…';
  String get recentImports => _fr ? 'Imports récents' : 'Recent imports';
  String get invalidAudio =>
      _fr ? 'Choisis un fichier audio lisible.' : 'Choose a playable audio file.';
  String get importFailed => _fr
      ? 'Import impossible. Vérifie le fichier et l’espace disponible.'
      : 'Import failed. Check the file and available storage.';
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
  String get queueActions => _fr ? 'Actions de la file' : 'Queue actions';
  String get moveUp => _fr ? 'Monter' : 'Move up';
  String get moveDown => _fr ? 'Descendre' : 'Move down';
  String get removeFromQueue => _fr ? 'Retirer de la file' : 'Remove from queue';
  String get clearQueue => _fr ? 'Vider la file' : 'Clear queue';
  String get addToPlaylist => _fr ? 'Ajouter à une playlist' : 'Add to playlist';
  String get download => _fr ? 'Télécharger' : 'Download';
  String get shuffle => _fr ? 'Aléatoire' : 'Shuffle';
  String get repeatMode => _fr ? 'Répéter' : 'Repeat';
  String get repeatAll => _fr ? 'Répéter tout' : 'Repeat all';
  String get repeatOne => _fr ? 'Répéter le titre' : 'Repeat one';
  String get lyrics => _fr ? 'Paroles' : 'Lyrics';
  String get closeLyrics => _fr ? 'Fermer les paroles' : 'Close lyrics';
  String get loadingLyrics => _fr ? 'Chargement des paroles…' : 'Loading lyrics…';
  String get lyricsInstrumental => _fr ? 'Instrumental' : 'Instrumental';
  String get lyricsOffline =>
      _fr ? 'Paroles indisponibles hors connexion' : 'Lyrics unavailable offline';
  String get lyricsUnavailable => _fr ? 'Aucune parole disponible' : 'No lyrics available';
  String get lyricsFailed => _fr ? 'Impossible de charger les paroles' : 'Could not load lyrics';

  String get back => _fr ? 'Retour' : 'Back';
  String get all => _fr ? 'Tout' : 'All';
  String get following => _fr ? 'Abonnements' : 'Following';
  String get newReleases => _fr ? 'Nouveautés' : 'New releases';
  String get charts => _fr ? 'Classements' : 'Charts';
  String get discover => _fr ? 'À découvrir' : 'Discover';
  String get essentials => _fr ? 'Incontournables' : 'Essentials';
  String get recentReleases => _fr ? 'Sorties récentes' : 'Recent releases';
  String get artists => _fr ? 'Artistes' : 'Artists';
  String get relatedGenres => _fr ? 'Genres proches' : 'Related genres';
  String get newSingles => _fr ? 'Nouveaux singles' : 'New singles';
  String get albumsAndEps => _fr ? 'Albums et EP' : 'Albums & EPs';
  String get followedArtists => _fr ? 'Artistes suivis' : 'Followed artists';
  String get france => 'France';
  String get world => _fr ? 'Monde' : 'World';
  String get region => _fr ? 'Région' : 'Region';
  String get selectRegion => _fr ? 'Choisir la région' : 'Select region';
  String get byCountry => _fr ? 'Par pays' : 'By country';
  String get topTracks => _fr ? 'Top titres' : 'Top tracks';
  String get topAlbums => _fr ? 'Top albums' : 'Top albums';
  String get byGenre => _fr ? 'Par genre' : 'By genre';
  String get shufflePlay => _fr ? 'Lecture aléatoire' : 'Shuffle play';
  String get exploreEmpty => _fr ? 'Aucun élément à explorer' : 'Nothing to explore yet';

  String get badgeEssential => _fr ? 'Essentiel' : 'Essential';
  String get badgeNewRelease => _fr ? 'Nouveauté' : 'New';
  String get badgeTrending => _fr ? 'Tendance' : 'Trending';

  String get kindAlbum => 'Album';
  String get kindEp => 'EP';
  String get kindSingle => 'Single';

  String get genreRock => 'Rock';
  String get genreReggae => 'Reggae';
  String get genreHipHop => 'Hip-Hop';
  String get genreElectro => _fr ? 'Électro' : 'Electronic';
  String get genreJazzSoul => 'Jazz & Soul';
  String get genreMetal => 'Metal';
  String get genreIndie => 'Indie';
  String get genrePop => 'Pop';
  String get genreFunk => 'Funk';
  String get genreAfrobeat => 'Afrobeat';
  String get genreClassical => _fr ? 'Classique' : 'Classical';
  String get genreSoundtracks => _fr ? 'Bandes orig.' : 'Soundtracks';

  String get moodsAndGenres => _fr ? 'Ambiances & genres' : 'Moods & genres';
  String get moodsAndMoments => _fr ? 'Ambiances & moments' : 'Moods & moments';
  String get genresHeading => 'Genres';
  String get trending => _fr ? 'Tendances' : 'Trending';
  String get newAlbumsAndSingles => _fr ? 'Nouveaux albums et singles' : 'New albums & singles';
  String get seeAll => _fr ? 'Tout voir' : 'See all';
  String get seeAllMoodsGenres =>
      _fr ? 'Tout voir : ambiances et genres' : 'See all moods & genres';
  String get seeAllNewReleases => _fr ? 'Tout voir : nouveautés' : 'See all new releases';
  String get seeAllCharts => _fr ? 'Tout voir : classements' : 'See all charts';
  String get seeAllGenres => _fr ? 'Tout voir : genres' : 'See all genres';
  String get focusCard => _fr ? 'Mettre au premier plan' : 'Bring into focus';

  String? tryCategoryLabel(String key) => switch (key) {
    'focus' => 'Focus',
    'chill' => _fr ? 'Détente' : 'Chill',
    'workout' => _fr ? 'Sport' : 'Workout',
    'commute' => _fr ? 'Trajet' : 'Commute',
    'party' => _fr ? 'Soirée' : 'Party',
    'energy' => _fr ? 'Énergie' : 'Energy',
    'sleep' => _fr ? 'Sommeil' : 'Sleep',
    'feelGood' => _fr ? 'Bonne humeur' : 'Feel good',
    'hiphop' => genreHipHop,
    'rnb' => 'R&B',
    'afrobeat' => genreAfrobeat,
    'folk' => 'Folk',
    'latin' => _fr ? 'Latino' : 'Latin',
    'soundtracks' => _fr ? 'Bandes originales' : 'Soundtracks',
    'ambient' => 'Ambient',
    'rock' => genreRock,
    'reggae' => genreReggae,
    'hip_hop' || 'hipHop' || 'hip-hop' => genreHipHop,
    'electro' || 'electronic' => genreElectro,
    'jazz_soul' || 'jazzSoul' || 'jazz-soul' => genreJazzSoul,
    'metal' => genreMetal,
    'indie' => genreIndie,
    'pop' => genrePop,
    'funk' => genreFunk,
    'classical' => genreClassical,
    'soundtrack' => genreSoundtracks,
    _ => null,
  };

  String categoryLabel(String key) => tryCategoryLabel(key) ?? key;

  String currentBadgeLabel(String badgeName) => switch (badgeName) {
    'essential' => badgeEssential,
    'newRelease' => badgeNewRelease,
    'trending' => badgeTrending,
    'curated' => _fr ? 'Sélection' : 'Curated',
    _ => badgeName,
  };

  String albumKindLabel(String kindName) => switch (kindName) {
    'album' => kindAlbum,
    'ep' => kindEp,
    'single' => kindSingle,
    _ => kindName,
  };

  String artistMeta(String artist, String detail) => '$artist · $detail';

  String rankLabel(int rank) => '#$rank';

  String rankDeltaLabel(int delta) {
    if (delta == 0) return _fr ? 'Stable' : 'Steady';
    final amount = delta.abs();
    return delta > 0
        ? (_fr ? 'En hausse de $amount' : 'Up $amount')
        : (_fr ? 'En baisse de $amount' : 'Down $amount');
  }

  String trackCount(int count) => _fr
      ? (count == 1 ? '$count titre' : '$count titres')
      : (count == 1 ? '$count track' : '$count tracks');

  String regionLabel(String code) => switch (code.toUpperCase()) {
    'WORLD' || 'GLOBAL' => world,
    'FR' => france,
    'US' => _fr ? 'États-Unis' : 'United States',
    'GB' => _fr ? 'Royaume-Uni' : 'United Kingdom',
    'JP' => _fr ? 'Japon' : 'Japan',
    'KR' => _fr ? 'Corée du Sud' : 'South Korea',
    'DE' => _fr ? 'Allemagne' : 'Germany',
    'ES' => _fr ? 'Espagne' : 'Spain',
    'IT' => _fr ? 'Italie' : 'Italy',
    'BR' => _fr ? 'Brésil' : 'Brazil',
    'CA' => 'Canada',
    _ => code,
  };

  String _regionPhrase(String code, {String? label}) {
    final upper = code.toUpperCase();
    if (_fr) {
      return switch (upper) {
        'WORLD' || 'GLOBAL' => 'dans le monde',
        'FR' => 'en France',
        'US' => 'aux États-Unis',
        'GB' => 'au Royaume-Uni',
        'JP' => 'au Japon',
        'KR' => 'en Corée du Sud',
        'DE' => 'en Allemagne',
        'ES' => 'en Espagne',
        'IT' => 'en Italie',
        'BR' => 'au Brésil',
        'CA' => 'au Canada',
        _ => '(${label != null && label.isNotEmpty ? label : regionLabel(code)})',
      };
    }
    return switch (upper) {
      'WORLD' || 'GLOBAL' => 'worldwide',
      'US' => 'in the United States',
      'GB' => 'in the United Kingdom',
      _ => 'in ${label != null && label.isNotEmpty ? label : regionLabel(code)}',
    };
  }

  String regionChartsSubtitle(String code, {String? label}) {
    final prefix = _fr ? 'Tendances' : 'Trending';
    return '$prefix ${_regionPhrase(code, label: label)}';
  }

  String regionReleasesSubtitle(String code, {String? label}) {
    final prefix = _fr ? 'Sorties' : 'New';
    return '$prefix ${_regionPhrase(code, label: label)}';
  }
}
