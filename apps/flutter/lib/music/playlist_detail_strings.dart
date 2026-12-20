import '../strings.dart';

/// Localized English and French labels for playlist detail and editor controls.
extension PlaylistDetailStrings on Strings {
  String get playlistEyebrow => 'Playlist';

  String get playlistLoading => isFrench ? 'Chargement de la playlist…' : 'Loading playlist…';

  String get playlistLoadFailed => isFrench ? 'Playlist indisponible' : 'Playlist unavailable';

  String get playlistNotFound =>
      isFrench ? 'Cette playlist n’existe plus.' : 'This playlist is no longer available.';

  String get playlistEmpty =>
      isFrench ? 'Aucun titre dans cette playlist.' : 'No tracks in this playlist yet.';

  String get playlistEdit => isFrench ? 'Modifier' : 'Edit';

  String get playlistDone => isFrench ? 'Terminer' : 'Done';

  String get playlistAddTracks => isFrench ? 'Ajouter des titres' : 'Add tracks';

  String get playlistRename => isFrench ? 'Renommer' : 'Rename';

  String get playlistRenameHeading => isFrench ? 'Renommer la playlist' : 'Rename playlist';

  String get playlistNameHint => isFrench ? 'Nom de la playlist' : 'Playlist name';

  String get playlistNameRequired =>
      isFrench ? 'Saisis un nom de playlist.' : 'Enter a playlist name.';

  String get playlistSave => isFrench ? 'Enregistrer' : 'Save';

  String get playlistCancel => isFrench ? 'Annuler' : 'Cancel';

  String get playlistDelete => isFrench ? 'Supprimer' : 'Delete';

  String get playlistDeleteConfirmTitle =>
      isFrench ? 'Supprimer cette playlist ?' : 'Delete this playlist?';

  String playlistDeleteConfirmBody(String title) => isFrench
      ? '« $title » sera supprimée. Tes titres enregistrés restent dans la bibliothèque.'
      : '“$title” will be removed. Your saved tracks stay in your library.';

  String get playlistDeleteConfirmAction => isFrench ? 'Supprimer la playlist' : 'Delete playlist';

  String get playlistConflict => isFrench
      ? 'La playlist a changé ailleurs. Liste rechargée.'
      : 'Playlist changed elsewhere. Reloaded latest version.';

  String get playlistEditFailed =>
      isFrench ? 'Modification impossible pour le moment.' : 'Could not update playlist.';

  String get playlistReload => isFrench ? 'Recharger' : 'Reload';

  String get playlistDismiss => isFrench ? 'Fermer' : 'Dismiss';

  String playlistReorderHandle(String title, int position) => isFrench
      ? 'Déplacer $title, position $position'
      : 'Drag to reorder $title, position $position';

  String playlistTrackActions(String title, int position) => isFrench
      ? 'Actions pour $title, position $position'
      : 'Track actions for $title, position $position';

  String get playlistMoveUpLabel => isFrench ? 'Monter' : 'Move up';

  String get playlistMoveDownLabel => isFrench ? 'Descendre' : 'Move down';

  String get playlistRemoveTrackLabel => isFrench ? 'Retirer' : 'Remove';

  String playlistMoveUp(String title) => isFrench ? 'Monter $title' : 'Move $title up';

  String playlistMoveDown(String title) => isFrench ? 'Descendre $title' : 'Move $title down';

  String playlistRemoveTrack(String title, int position) =>
      isFrench ? 'Retirer $title à la position $position' : 'Remove $title at position $position';

  String get playlistPickerTitle => isFrench ? 'Ajouter des titres' : 'Add tracks';

  String playlistPickerSubtitle(String title) => isFrench ? 'Dans « $title »' : 'To “$title”';

  String get playlistPickerLoading => isFrench ? 'Chargement des titres…' : 'Loading tracks…';

  String get playlistPickerFailed =>
      isFrench ? 'Titres enregistrés indisponibles' : 'Saved tracks unavailable';

  String get playlistPickerEmpty =>
      isFrench ? 'Aucun titre enregistré à ajouter.' : 'No saved tracks available to add.';

  String playlistPickerAdd(String title) => isFrench ? 'Ajouter $title' : 'Add $title';

  String playlistPickerAdded(String title) =>
      isFrench ? '« $title » ajouté à la playlist' : 'Added “$title” to playlist';

  String playlistPickerAddedCount(int count) => isFrench ? '+$count' : '+$count';

  String playlistPickerAddedCountSemantic(int count) =>
      isFrench ? 'Ajouté $count fois' : 'Added $count times';
}
