import 'package:material_ui/material_ui.dart';

import '../playback.g.dart';
import '../strings.dart';

/// English and French copy for the Plugins surfaces (first-run consent and
/// Sources & Plugins page).
final class PluginsStrings {
  const PluginsStrings._(this._fr);

  final bool _fr;

  static PluginsStrings of(BuildContext context) => PluginsStrings._(Strings.of(context).isFrench);

  // ── First-run consent sheet ──

  String get firstRunTitle => _fr ? 'Plugins' : 'Plugins';

  String get firstRunExplanation => _fr
      ? 'Les fichiers locaux ne nécessitent aucun fournisseur. Le réseau reste inactif tant que tu n’installes pas de plugin.'
      : 'Local files need no provider. The network stays idle until you install a plugin.';

  String get installAll => _fr ? 'Tout installer' : 'Install all';
  String get notNow => _fr ? 'Pas maintenant' : 'Not now';
  String get retry => _fr ? 'Réessayer' : 'Retry';

  // ── Sources & Plugins page ──

  String get pageTitle => _fr ? 'Sources & Plugins' : 'Sources & Plugins';

  String get catalogSourceHeading => _fr ? 'Source du catalogue' : 'Catalog Source';
  String get catalogOff =>
      _fr ? 'Désactivé — fichiers locaux uniquement' : 'Off — local files only';
  String get useOfficialCatalog => _fr ? 'Utiliser le catalogue officiel' : 'Use official catalog';
  String get editUrl => _fr ? 'Modifier l’URL' : 'Edit URL';
  String get turnOffSource => _fr ? 'Désactiver la source' : 'Turn off source';
  String get checkForUpdates => _fr ? 'Vérifier les mises à jour' : 'Check for updates';
  String get checkingUpdates => _fr ? 'Vérification…' : 'Checking…';

  String get editUrlDialogTitle => _fr ? 'URL du catalogue' : 'Catalog URL';
  String get editUrlHint =>
      _fr ? 'https://exemple.com/catalogue.json' : 'https://example.com/catalog.json';
  String get editUrlInvalid => _fr ? 'Saisis une URL HTTPS valide.' : 'Enter a valid HTTPS URL.';
  String get save => _fr ? 'Enregistrer' : 'Save';
  String get cancel => _fr ? 'Annuler' : 'Cancel';

  String get pendingUpdatesHeading => _fr ? 'Mises à jour en attente' : 'Pending updates';
  String get update => _fr ? 'Mettre à jour' : 'Update';
  String get dismiss => _fr ? 'Ignorer' : 'Dismiss';
  String versionDiff(String current, String available) =>
      _fr ? 'v$current → v$available' : 'v$current → v$available';

  String get installedHeading => _fr ? 'Plugins installés' : 'Installed plugins';
  String get noPluginsInstalled => _fr
      ? 'Aucun plugin installé. Les fichiers locaux fonctionnent sans plugin.'
      : 'No plugins installed. Local files work without plugins.';
  String get active => _fr ? 'Actif' : 'Active';
  String get paused => _fr ? 'En pause' : 'Paused';
  String get needsAttention => _fr ? 'Attention requise' : 'Needs attention';
  String get enable => _fr ? 'Activer' : 'Enable';
  String get disable => _fr ? 'Désactiver' : 'Disable';
  String togglePluginLabel(String name) => _fr ? 'Activer ou désactiver $name' : 'Toggle $name';
  String get uninstall => _fr ? 'Désinstaller' : 'Uninstall';
  String uninstallConfirmTitle(String name) => _fr ? 'Désinstaller $name ?' : 'Uninstall $name?';
  String get uninstallConfirmBody => _fr
      ? 'Le plugin et ses données seront supprimés. Cette action est irréversible.'
      : 'The plugin and its data will be removed. This cannot be undone.';
  String get confirm => _fr ? 'Désinstaller' : 'Uninstall';

  String get availableHeading => _fr ? 'Disponibles dans le catalogue' : 'Available from catalog';
  String get install => _fr ? 'Installer' : 'Install';

  String get errorDismiss => _fr ? 'Fermer' : 'Dismiss';

  // ── Typed error messages for every PluginProblem ──

  String problemMessage(PluginProblem problem) => switch (problem) {
    PluginProblem.disconnected =>
      _fr
          ? 'Connexion à l’application interrompue.'
          : 'Connection to the app service was interrupted.',
    PluginProblem.offline =>
      _fr
          ? 'Hors connexion. Connecte-toi à Internet et réessaie.'
          : 'You are offline. Connect to the internet and try again.',
    PluginProblem.timeout =>
      _fr ? 'La requête a expiré. Réessaie.' : 'The request timed out. Try again.',
    PluginProblem.invalidSource =>
      _fr ? 'L’URL du catalogue n’est pas valide.' : 'The catalog URL is not valid.',
    PluginProblem.verificationFailed =>
      _fr ? 'La vérification du plugin a échoué.' : 'Plugin verification failed.',
    PluginProblem.notFound => _fr ? 'Plugin introuvable.' : 'Plugin not found.',
    PluginProblem.storage => _fr ? 'Stockage local inaccessible.' : 'Local storage is unavailable.',
    PluginProblem.failed =>
      _fr ? 'Une erreur est survenue. Réessaie.' : 'Something went wrong. Try again.',
  };

  String universeLabel(String universe) => switch (universe) {
    'music' => _fr ? 'Musique' : 'Music',
    'video' => _fr ? 'Vidéo' : 'Video',
    'books' => _fr ? 'Livres' : 'Books',
    _ => universe,
  };

  String capabilityLabel(String capability) => switch (capability) {
    'catalog' => _fr ? 'Catalogue' : 'Catalog',
    'metadata' => _fr ? 'Métadonnées' : 'Metadata',
    'lyrics' => _fr ? 'Paroles' : 'Lyrics',
    'stream' => _fr ? 'Streaming' : 'Streaming',
    'download' => _fr ? 'Téléchargement' : 'Download',
    _ => capability,
  };
}
