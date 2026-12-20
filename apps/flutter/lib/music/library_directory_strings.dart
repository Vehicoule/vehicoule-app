import '../strings.dart';

/// Localized English and French labels for Library album and artist directories.
extension LibraryDirectoryStrings on Strings {
  String get libraryAlbums => 'Albums';
  String get libraryFavoritesFilter => isFrench ? 'Favoris' : 'Favorites';

  String get libraryNoAlbums => isFrench ? 'Aucun album enregistré.' : 'No saved albums yet.';
  String get libraryNoFavoriteAlbums =>
      isFrench ? 'Aucun album favori.' : 'No favorite albums yet.';
  String get libraryNoArtists => isFrench ? 'Aucun artiste enregistré.' : 'No saved artists yet.';
  String get libraryNoFavoriteArtists =>
      isFrench ? 'Aucun artiste favori.' : 'No favorite artists yet.';

  String get libraryAlbumsFailed => isFrench ? 'Albums indisponibles' : 'Albums unavailable';
  String get libraryArtistsFailed => isFrench ? 'Artistes indisponibles' : 'Artists unavailable';

  String get libraryZoomInGrid => isFrench ? 'Agrandir les pochettes' : 'Larger covers';
  String get libraryZoomOutGrid => isFrench ? 'Plus de pochettes par ligne' : 'More covers per row';
  String libraryColumnsLabel(int count) => isFrench
      ? (count == 1 ? '1 colonne' : '$count colonnes')
      : (count == 1 ? '1 column' : '$count columns');

  String get libraryOpenAlbum => isFrench ? 'Ouvrir l’album' : 'Open album';
  String get libraryOpenArtist => isFrench ? 'Ouvrir l’artiste' : 'Open artist';

  String get libraryArtistViewIndex => isFrench ? 'Liste indexée' : 'Indexed list';
  String get libraryArtistViewGrid => isFrench ? 'Grille de portraits' : 'Portrait grid';
  String get libraryArtistIndexLabel => isFrench ? 'Index alphabétique' : 'Alphabet index';
  String libraryJumpToSection(String letter) => isFrench ? 'Aller à $letter' : 'Jump to $letter';

  String get libraryFavoriteBadge => isFrench ? 'Favori' : 'Favorite';
}
