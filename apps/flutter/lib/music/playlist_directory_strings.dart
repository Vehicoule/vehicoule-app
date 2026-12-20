import '../strings.dart';

/// Localized English and French labels for the Library playlists hub entry,
/// creation sheet, and directory.
extension PlaylistDirectoryStrings on Strings {
  String get libraryPlaylists => 'Playlists';
  String get libraryCollections => 'Collections';

  String get libraryCreatePlaylist => isFrench ? 'Nouvelle playlist' : 'New playlist';
  String get libraryCreatePlaylistTitle => isFrench ? 'Créer une playlist' : 'Create playlist';
  String get libraryPlaylistNameLabel => isFrench ? 'Nom de la playlist' : 'Playlist name';
  String get libraryPlaylistNameHint => isFrench ? 'Ex. Route de nuit' : 'e.g. Late night drive';
  String get libraryPlaylistNameRequired =>
      isFrench ? 'Saisis un nom pour la playlist.' : 'Enter a playlist name.';
  String get libraryCreateAction => isFrench ? 'Créer' : 'Create';
  String get libraryCreatingPlaylist => isFrench ? 'Création…' : 'Creating…';
  String get libraryCancelAction => isFrench ? 'Annuler' : 'Cancel';
  String get libraryPlaylistCreateFailed =>
      isFrench ? 'Impossible de créer la playlist.' : 'Could not create playlist.';
  String get libraryPlaylistUnavailable =>
      isFrench ? 'Bibliothèque indisponible. Réessaie.' : 'Library unavailable. Try again.';

  String get libraryPlaylistsFailed =>
      isFrench ? 'Playlists indisponibles' : 'Playlists unavailable';
  String get libraryNoPlaylists =>
      isFrench ? 'Aucune playlist pour le moment.' : 'No playlists yet.';
  String get libraryOpenPlaylist => isFrench ? 'Ouvrir la playlist' : 'Open playlist';
  String get libraryPlaylistViewGrid => isFrench ? 'Vue grille' : 'Grid view';
  String get libraryPlaylistViewList => isFrench ? 'Vue liste' : 'List view';
}
