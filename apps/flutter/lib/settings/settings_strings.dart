import 'package:material_ui/material_ui.dart';

import '../playback.g.dart';
import '../strings.dart';

/// English and French copy for the shared Settings screen.
final class SettingsStrings {
  const SettingsStrings._(this._fr);

  final bool _fr;

  static SettingsStrings of(BuildContext context) =>
      SettingsStrings._(Strings.of(context).isFrench);

  String get title => _fr ? 'Réglages' : 'Settings';

  String get appearanceHeading => _fr ? 'Apparence' : 'Appearance';
  String get themeTitle => _fr ? 'Thème' : 'Theme';
  String get themeSystem => _fr ? 'Système' : 'System';
  String get themeZinc => _fr ? 'Zinc' : 'Zinc';
  String get themeGraphite => _fr ? 'Graphite' : 'Graphite';

  String get languageHeading => _fr ? 'Langue' : 'Language';
  String get languageTitle => _fr ? 'Langue de l’interface' : 'App language';
  String get languageSystem => _fr ? 'Système' : 'System';
  String get languageEnglish => 'English';
  String get languageFrench => 'Français';

  String get playbackHeading => _fr ? 'Lecture' : 'Playback';
  String get continueSimilarTitle =>
      _fr ? 'Continuer avec des titres similaires' : 'Continue with similar tracks';
  String get continueSimilarSubtitle => _fr
      ? 'À la fin de la file, ajouter automatiquement des titres similaires'
      : 'When the queue ends, automatically add similar tracks';
  String get continueSimilarSwitchLabel => _fr
      ? 'Activer ou désactiver la continuation avec des titres similaires'
      : 'Toggle continuing with similar tracks';

  String get sourcesHeading => _fr ? 'Sources & Plugins' : 'Sources & Plugins';
  String get sourcesTitle => _fr ? 'Sources & Plugins' : 'Sources & Plugins';
  String get sourcesSubtitleDefault =>
      _fr ? 'Aucun plugin installé · Mode hors ligne' : 'No plugins installed · Offline mode';
  String sourcesSubtitleUpdates(int count) => _fr
      ? (count == 1 ? '1 mise à jour en attente' : '$count mises à jour en attente')
      : (count == 1 ? '1 update needs consent' : '$count updates need consent');
  String sourcesSubtitleActive(int activeCount) => _fr
      ? (activeCount == 1 ? '1 source active' : '$activeCount sources actives')
      : (activeCount == 1 ? '1 active source' : '$activeCount active sources');
  String sourcesSubtitleInstalledInactive(int installedCount) => _fr
      ? (installedCount == 1
            ? '1 plugin installé · Inactif'
            : '$installedCount plugins installés · Inactifs')
      : (installedCount == 1
            ? '1 plugin installed · Inactive'
            : '$installedCount plugins installed · Inactive');

  String get aboutHeading => _fr ? 'À propos' : 'About';
  String get licensesTitle => _fr ? 'Licences open source' : 'Open-source licenses';
  String get licensesSubtitle =>
      _fr ? 'Vehicoule et composants tiers' : 'Vehicoule and third-party notices';

  String get loadFailed => _fr ? 'Impossible de charger les réglages.' : 'Could not load settings.';
  String get saveFailed => _fr ? 'Impossible d’enregistrer le réglage.' : 'Could not save setting.';
  String get retry => _fr ? 'Réessayer' : 'Try again';
  String get dismiss => _fr ? 'Fermer' : 'Dismiss';

  String problemMessage(PlaybackProblem problem, {required bool saving}) => switch (problem) {
    PlaybackProblem.storage =>
      _fr
          ? (saving ? 'Stockage local inaccessible.' : 'Impossible de lire les réglages.')
          : (saving ? 'Local storage is unavailable.' : 'Could not read settings from storage.'),
    PlaybackProblem.disconnected =>
      _fr
          ? 'Connexion à l’application interrompue.'
          : 'Connection to the app service was interrupted.',
    PlaybackProblem.offline ||
    PlaybackProblem.unavailable ||
    PlaybackProblem.failed => saving ? saveFailed : loadFailed,
  };
}
