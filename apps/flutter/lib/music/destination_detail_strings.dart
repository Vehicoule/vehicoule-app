import '../strings.dart';

/// Localized labels for shared album and artist details and Explore destination
/// navigation hints.
extension DestinationDetailStrings on Strings {
  String get destinationArtist => isFrench ? 'Artiste' : 'Artist';

  String destinationDisc(int number) => isFrench ? 'Disque $number' : 'Disc $number';

  String get destinationOtherTracks => isFrench ? 'Autres titres' : 'Other tracks';

  String destinationDiscCount(int count) => isFrench ? '$count disques' : '$count discs';

  String destinationAddFavorite({required bool artist}) => artist
      ? (isFrench ? 'Ajouter l’artiste aux favoris' : 'Add artist to favorites')
      : (isFrench ? 'Ajouter l’album aux favoris' : 'Add album to favorites');

  String destinationRemoveFavorite({required bool artist}) => artist
      ? (isFrench ? 'Retirer l’artiste des favoris' : 'Remove artist from favorites')
      : (isFrench ? 'Retirer l’album des favoris' : 'Remove album from favorites');

  String get destinationLoading => isFrench ? 'Chargement des titres…' : 'Loading tracks…';

  String get destinationLoadFailed => isFrench ? 'Titres indisponibles' : 'Tracks unavailable';

  String destinationEmpty({required bool artist}) => artist
      ? (isFrench ? 'Aucun titre pour cet artiste.' : 'No tracks for this artist.')
      : (isFrench ? 'Aucun titre dans cet album.' : 'No tracks in this album.');

  String get exploreOpenAlbum => isFrench ? 'Ouvrir l’album' : 'Open album';

  String get exploreOpenArtist => isFrench ? 'Ouvrir l’artiste' : 'Open artist';
}
