import '../playback.g.dart';
import '../strings.dart';

/// Localized English and French labels for the shared Downloads screen,
/// covering transfers, verified offline copies across Music/Video/Books,
/// byte size formatting, removal confirmation, and action outcomes.
extension DownloadsStrings on Strings {
  String get downloadsTitle => isFrench ? 'Téléchargements' : 'Downloads';
  String get downloadsRefresh => isFrench ? 'Actualiser' : 'Refresh';
  String get downloadsDismissNotice => isFrench ? 'Fermer le message' : 'Dismiss notice';

  String get downloadsTransfers => isFrench ? 'Transferts' : 'Transfers';
  String get downloadsCopies => isFrench ? 'Copies hors ligne' : 'Offline copies';
  String get downloadsShowTransfers => isFrench ? 'Afficher les transferts' : 'Show transfers';
  String get downloadsHideTransfers => isFrench ? 'Masquer les transferts' : 'Hide transfers';

  String _formatCount(int count) {
    final digits = (count < 0 ? 0 : count).toString();
    if (digits.length < 4) return digits;
    final sep = isFrench ? ' ' : ',';
    final out = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) out.write(sep);
      out.write(digits[i]);
    }
    return out.toString();
  }

  String downloadsTransfersBadge(int count, {required bool hasMore}) {
    final value = _formatCount(count);
    return hasMore ? '$value+' : value;
  }

  String downloadsTransfersSummary(int count, {required bool hasMore}) {
    final value = downloadsTransfersBadge(count, hasMore: hasMore);
    if (isFrench) {
      return !hasMore && count == 1 ? '1 transfert' : '$value transferts';
    }
    return !hasMore && count == 1 ? '1 transfer' : '$value transfers';
  }

  String downloadsUniverse(OfflineUniverse universe) => switch (universe) {
    OfflineUniverse.music => isFrench ? 'Musique' : 'Music',
    OfflineUniverse.video => isFrench ? 'Vidéo' : 'Video',
    OfflineUniverse.books => isFrench ? 'Livres' : 'Books',
  };

  String downloadsStatus(OfflineStatus status) => switch (status) {
    OfflineStatus.queued => isFrench ? 'En file d’attente' : 'Queued',
    OfflineStatus.downloading => isFrench ? 'Téléchargement' : 'Downloading',
    OfflineStatus.completed => isFrench ? 'Terminé' : 'Completed',
    OfflineStatus.failed => isFrench ? 'Échec' : 'Failed',
    OfflineStatus.cancelled => isFrench ? 'Annulé' : 'Cancelled',
  };

  String get downloadsTransferUnavailable => isFrench ? 'Indisponible' : 'Unavailable';

  String downloadsFormatBytes(int bytes) {
    final safe = bytes < 0 ? 0 : bytes;
    if (safe < 1024) {
      return isFrench ? '$safe o' : '$safe B';
    }
    const unitsEn = ['KB', 'MB', 'GB', 'TB'];
    const unitsFr = ['Ko', 'Mo', 'Go', 'To'];
    var value = safe / 1024.0;
    var unitIndex = 0;
    while (value >= 1024.0 && unitIndex < unitsEn.length - 1) {
      value /= 1024.0;
      unitIndex++;
    }
    final rounded = value >= 100
        ? value.round().toString()
        : value.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
    final formatted = isFrench ? rounded.replaceAll('.', ',') : rounded;
    final unit = isFrench ? unitsFr[unitIndex] : unitsEn[unitIndex];
    return '$formatted $unit';
  }

  String? downloadsProgressLabel(int downloadedBytes, int? totalBytes) {
    final downloaded = downloadedBytes < 0 ? 0 : downloadedBytes;
    if (totalBytes != null && totalBytes > 0) {
      final percent = ((downloaded / totalBytes) * 100).clamp(0, 100).round();
      final percentLabel = isFrench ? '$percent %' : '$percent%';
      return '${downloadsFormatBytes(downloaded)} / ${downloadsFormatBytes(totalBytes)} · $percentLabel';
    }
    if (downloaded > 0) {
      return downloadsFormatBytes(downloaded);
    }
    return null;
  }

  String get downloadsLoading =>
      isFrench ? 'Chargement des téléchargements…' : 'Loading downloads…';
  String get downloadsTransfersLoading =>
      isFrench ? 'Chargement des transferts…' : 'Loading transfers…';
  String get downloadsCopiesLoading =>
      isFrench ? 'Chargement des copies hors ligne…' : 'Loading offline copies…';
  String get downloadsTransfersFailed =>
      isFrench ? 'Transferts indisponibles' : 'Transfers unavailable';
  String get downloadsCopiesFailed =>
      isFrench ? 'Copies hors ligne indisponibles' : 'Offline copies unavailable';
  String get downloadsEmpty =>
      isFrench ? 'Aucun téléchargement pour le moment.' : 'No downloads yet.';
  String get downloadsEmptyCopies => isFrench
      ? 'Aucune copie hors ligne vérifiée pour le moment.'
      : 'No verified offline copies yet.';
  String get downloadsShowMoreTransfers =>
      isFrench ? 'Afficher plus de transferts' : 'Show more transfers';
  String get downloadsShowMoreCopies => isFrench ? 'Afficher plus de copies' : 'Show more copies';

  String get downloadsCancel => isFrench ? 'Annuler' : 'Cancel';
  String get downloadsCancelling => isFrench ? 'Annulation…' : 'Cancelling…';
  String get downloadsRetry => isFrench ? 'Relancer' : 'Retry';
  String get downloadsRetrying => isFrench ? 'Relance…' : 'Retrying…';
  String get downloadsRemove => isFrench ? 'Supprimer' : 'Remove';
  String get downloadsRemoving => isFrench ? 'Suppression…' : 'Removing…';
  String get downloadsKeep => isFrench ? 'Annuler' : 'Cancel';

  String downloadsNonMusicHint(OfflineUniverse universe) => switch (universe) {
    OfflineUniverse.video =>
      isFrench
          ? 'Copie hors ligne · Lecture vidéo indisponible ici'
          : 'Offline copy · Video playback unavailable here',
    OfflineUniverse.books =>
      isFrench
          ? 'Copie hors ligne · Lecture indisponible ici'
          : 'Offline copy · Reading unavailable here',
    OfflineUniverse.music => '',
  };

  String get downloadsUnavailableCopyHint => isFrench
      ? 'Fichier hors ligne introuvable ou non vérifié'
      : 'Offline file missing or unverified';

  String downloadsRemoveConfirmTitle({required bool isCopy}) => isCopy
      ? (isFrench ? 'Supprimer la copie hors ligne ?' : 'Remove offline copy?')
      : (isFrench ? 'Supprimer ce transfert ?' : 'Remove download record?');

  String downloadsRemoveConfirmBody(String title, int reclaimableBytes, {required bool isCopy}) {
    final size = downloadsFormatBytes(reclaimableBytes);
    if (isCopy) {
      return isFrench
          ? 'Libère $size d’espace de stockage. « $title » reste enregistré dans ta bibliothèque.'
          : 'Frees $size of storage. “$title” stays saved in your library.';
    }
    if (reclaimableBytes > 0) {
      return isFrench
          ? 'Supprime ce transfert et libère $size de données partielles. « $title » reste enregistré dans ta bibliothèque.'
          : 'Removes this transfer and frees $size of partial data. “$title” stays saved in your library.';
    }
    return isFrench
        ? 'Supprime ce transfert ($size libérés). « $title » reste enregistré dans ta bibliothèque.'
        : 'Removes this transfer ($size freed). “$title” stays saved in your library.';
  }

  String downloadsCancelledNotice(String title) =>
      isFrench ? 'Téléchargement annulé pour « $title ».' : 'Cancelled download for “$title”.';

  String downloadsRetriedNotice(String title) =>
      isFrench ? 'Téléchargement relancé pour « $title ».' : 'Retried download for “$title”.';

  String downloadsRemovedNotice(String title, int reclaimedBytes) {
    final size = downloadsFormatBytes(reclaimedBytes);
    if (reclaimedBytes > 0) {
      return isFrench
          ? '« $title » supprimé ($size libérés). L’élément enregistré reste dans ta bibliothèque.'
          : 'Removed “$title” ($size freed). The saved item stays in your library.';
    }
    return isFrench
        ? '« $title » supprimé. L’élément enregistré reste dans ta bibliothèque.'
        : 'Removed “$title”. The saved item stays in your library.';
  }

  String downloadsActionFailed(OfflineAction action, PlaybackProblem problem) {
    switch (problem) {
      case PlaybackProblem.disconnected:
        return isFrench
            ? 'Connexion indisponible. Réessaie dans un instant.'
            : 'Connection unavailable. Try again in a moment.';
      case PlaybackProblem.offline:
        return isFrench
            ? 'Tu es hors connexion. Reconnecte-toi pour relancer ce téléchargement.'
            : 'You are offline. Reconnect to retry this download.';
      case PlaybackProblem.storage:
        return isFrench
            ? 'Stockage indisponible. Vérifie l’espace libre puis réessaie.'
            : 'Storage unavailable. Check available space and try again.';
      case PlaybackProblem.unavailable:
        return switch (action) {
          OfflineAction.cancel =>
            isFrench
                ? 'Ce transfert ne peut plus être annulé.'
                : 'This transfer can no longer be cancelled.',
          OfflineAction.retry =>
            isFrench
                ? 'Ce téléchargement ne peut pas être relancé pour le moment.'
                : 'This download cannot be retried right now.',
          OfflineAction.remove =>
            isFrench
                ? 'Ce téléchargement ne peut plus être supprimé.'
                : 'This download can no longer be removed.',
        };
      case PlaybackProblem.failed:
        return switch (action) {
          OfflineAction.cancel =>
            isFrench ? 'Impossible d’annuler ce transfert.' : 'Could not cancel this transfer.',
          OfflineAction.retry =>
            isFrench
                ? 'Impossible de relancer ce téléchargement.'
                : 'Could not retry this download.',
          OfflineAction.remove =>
            isFrench
                ? 'Impossible de supprimer ce téléchargement.'
                : 'Could not remove this download.',
        };
    }
  }
}
