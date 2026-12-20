import '../strings.dart';

/// Localized English and French labels for Local files, watched folders,
/// recovery banners, stop-tracking confirmation, and first-use folder tracking.
extension LocalFilesStrings on Strings {
  String get libraryLocalFiles => isFrench ? 'Fichiers locaux' : 'Local files';

  String get localTrackFolder => isFrench ? 'Suivre un dossier' : 'Track a folder';
  String get localTrackingFolder => isFrench ? 'Ajout du dossier…' : 'Adding folder…';
  String get localFirstUseCopy => isFrench
      ? 'Suis un dossier en lecture seule ou importe un fichier audio. Les fichiers d’origine restent intacts.'
      : 'Track a folder with read-only access or import an audio file. Your original files stay untouched.';

  String get localWatchedFolders => isFrench ? 'Dossiers suivis' : 'Watched folders';
  String get localIndividualImports => isFrench ? 'Imports individuels' : 'Individual imports';

  String get localFoldersLoading =>
      isFrench ? 'Chargement des dossiers suivis…' : 'Loading watched folders…';
  String get localFoldersFailed =>
      isFrench ? 'Dossiers suivis indisponibles' : 'Watched folders unavailable';
  String get localNoWatchedFolders => isFrench
      ? 'Aucun dossier suivi pour le moment. Suis un dossier pour indexer ses pistes locales.'
      : 'No watched folders yet. Track a folder to keep its local tracks up to date.';
  String get localMoreFolders => isFrench ? 'Afficher plus de dossiers' : 'Show more folders';

  String get localIndividualLoading =>
      isFrench ? 'Chargement des imports individuels…' : 'Loading individual imports…';
  String get localIndividualFailed =>
      isFrench ? 'Imports individuels indisponibles' : 'Individual imports unavailable';
  String get localNoIndividualImports => isFrench
      ? 'Aucun fichier importé individuellement pour le moment.'
      : 'No individually imported files yet.';
  String get localMoreTracks => isFrench ? 'Afficher la suite' : 'Show more';

  String get localOpenFolder => isFrench ? 'Ouvrir le dossier' : 'Open folder';

  String get localFolderRevokedBadge => isFrench ? 'Accès révoqué' : 'Access revoked';
  String get localFolderFailedBadge => isFrench ? 'Échec de l’analyse' : 'Scan failed';

  String get localFolderRevokedTitle =>
      isFrench ? 'Accès au dossier révoqué' : 'Folder access revoked';
  String get localFolderRevokedBody => isFrench
      ? 'L’accès en lecture a été retiré. Sélectionne à nouveau ce dossier pour rétablir le suivi, ou arrête le suivi sans rien supprimer.'
      : 'Read access was removed. Select this folder again to restore tracking, or stop tracking without deleting anything.';

  String get localFolderFailedTitle =>
      isFrench ? 'Dernière analyse incomplète' : 'Last scan failed';
  String get localFolderFailedBody => isFrench
      ? 'Certains fichiers n’ont pas pu être lus lors de la dernière analyse. Les pistes déjà importées sont conservées.'
      : 'Some files could not be read during the last scan. Already imported tracks were kept.';

  String get localRescanFolder => isFrench ? 'Réanalyser' : 'Rescan';
  String get localRescanningFolder => isFrench ? 'Analyse en cours…' : 'Scanning…';
  String get localRegrantFolder => isFrench ? 'Rétablir l’accès' : 'Regrant access';
  String get localStopFolder => isFrench ? 'Arrêter le suivi' : 'Stop tracking';
  String get localStoppingFolder => isFrench ? 'Arrêt du suivi…' : 'Stopping…';
  String get localCancelAction => isFrench ? 'Annuler' : 'Cancel';
  String get localDismissNotice => isFrench ? 'Fermer le message' : 'Dismiss notice';

  String get localStopConfirmTitle =>
      isFrench ? 'Arrêter le suivi de ce dossier ?' : 'Stop tracking this folder?';
  String localStopConfirmBody(String title) => isFrench
      ? 'Les fichiers d’origine restent intacts. Les titres importés de « $title » restent conservés dans ta bibliothèque ou Imports individuels.'
      : 'Your original files stay untouched. Imported tracks from “$title” stay in your library or Individual imports.';
  String get localStopConfirmAction => isFrench ? 'Arrêter le suivi' : 'Stop tracking';

  String get localFolderTracksLoading =>
      isFrench ? 'Chargement des titres du dossier…' : 'Loading folder tracks…';
  String get localFolderTracksFailed =>
      isFrench ? 'Titres du dossier indisponibles' : 'Folder tracks unavailable';
  String get localFolderEmpty => isFrench
      ? 'Aucun titre lisible trouvé dans ce dossier pour le moment.'
      : 'No playable tracks found in this folder yet.';
  String get localFolderNotFound =>
      isFrench ? 'Ce dossier n’est plus suivi.' : 'This folder is no longer tracked.';

  String get localFolderAccessRevoked => isFrench
      ? 'L’accès à ce dossier a été révoqué. Sélectionne-le à nouveau pour rétablir le suivi.'
      : 'Access to this folder was revoked. Select it again to restore tracking.';
  String get localFolderTrackFailed => isFrench
      ? 'Impossible de suivre ce dossier. Vérifie l’accès et l’espace disponible.'
      : 'Could not track this folder. Check access and available storage.';
  String get localFolderAddedNotice =>
      isFrench ? 'Dossier ajouté et analysé.' : 'Folder added and scanned.';
  String get localFolderSelectionUpdatedNotice =>
      isFrench ? 'Dossier sélectionné mis à jour.' : 'Selected folder updated.';
  String get localAudioImportedNotice =>
      isFrench ? 'Fichier audio importé.' : 'Audio file imported.';
  String get localFolderRescanCompleted => isFrench ? 'Dossier réanalysé.' : 'Folder rescanned.';
  String get localFolderRescanFailed =>
      isFrench ? 'Impossible de réanalyser ce dossier.' : 'Could not rescan this folder.';
  String localFolderStoppedNotice(String title) => isFrench
      ? 'Suivi arrêté pour « $title ». Les fichiers d’origine et les copies importées sont conservés.'
      : 'Stopped tracking “$title”. Original files and imported copies were kept.';
  String get localFolderStopFailed => isFrench
      ? 'Impossible d’arrêter le suivi de ce dossier.'
      : 'Could not stop tracking this folder.';
}
