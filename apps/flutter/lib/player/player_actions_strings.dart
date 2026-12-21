import '../strings.dart';

/// Localized English and French copy for player release actions: live
/// add-to-playlist picker, offline download toggle, and the L8 removal
/// confirmation that preserves the saved library item.
extension PlayerActionsStrings on Strings {
  String get playerAddToPlaylist => isFrench ? 'Ajouter à une playlist' : 'Add to playlist';

  String playerAddedToPlaylist(String name) => isFrench ? 'Ajouté à « $name »' : 'Added to “$name”';

  String get playerNoPlaylists =>
      isFrench ? 'Aucune playlist pour le moment.' : 'No playlists yet.';

  String get playerPlaylistsFailed =>
      isFrench ? 'Playlists indisponibles' : 'Playlists unavailable';

  String get playerDownload => isFrench ? 'Télécharger' : 'Download';

  String get playerDownloading => isFrench ? 'Téléchargement…' : 'Downloading…';

  String get playerCancelDownload => isFrench ? 'Annuler le téléchargement' : 'Cancel download';

  String get playerRemoveOfflineCopy =>
      isFrench ? 'Supprimer la copie hors ligne' : 'Remove offline copy';

  String get playerDownloadFailed => isFrench ? 'Échec du téléchargement' : 'Download failed';

  String get playerRetryDownload => isFrench ? 'Réessayer' : 'Retry';

  String get playerGoToAlbum => isFrench ? 'Voir l’album' : 'Go to album';

  String get playerGoToArtist => isFrench ? 'Voir l’artiste' : 'Go to artist';

  String get playerCancel => isFrench ? 'Annuler' : 'Cancel';

  String get playerRemove => isFrench ? 'Supprimer' : 'Remove';

  String get playerRemoveOfflineCopyTitle =>
      isFrench ? 'Supprimer la copie hors ligne ?' : 'Remove offline copy?';

  /// L8 confirmation body: states the reclaimable size and explicitly
  /// preserves the saved library item. Matches Downloads screen wording.
  String playerRemoveOfflineCopyBody(String title, String formattedBytes) => isFrench
      ? 'Libère $formattedBytes d’espace de stockage. « $title » reste enregistré dans ta bibliothèque.'
      : 'Frees $formattedBytes of storage. “$title” stays saved in your library.';

  String get playerDownloadStarted => isFrench ? 'Téléchargement lancé.' : 'Download started.';

  String get playerDownloadCancelled => isFrench ? 'Téléchargement annulé.' : 'Download cancelled.';

  String playerDownloadRemoved(String formattedBytes) => isFrench
      ? 'Copie hors ligne supprimée ($formattedBytes libérés). L’élément enregistré reste dans ta bibliothèque.'
      : 'Offline copy removed ($formattedBytes freed). The saved item stays in your library.';

  String playerPlaylistAppendFailed(String name) =>
      isFrench ? 'Impossible d’ajouter à « $name ».' : 'Could not add to “$name”.';

  String playerTrackCount(int count) => isFrench
      ? (count == 1 ? '$count titre' : '$count titres')
      : (count == 1 ? '$count track' : '$count tracks');
}
