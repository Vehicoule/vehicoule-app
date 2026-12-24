import 'dart:convert';

const int _wireVersion = 1;
final BigInt _maxU64 = BigInt.parse('18446744073709551615');

const Set<String> _resultKeys = <String>{
  'v',
  'kind',
  'id',
  'session',
  'status',
  'change',
  'value',
  'refusal',
  'error',
};
const Set<String> _resultRequired = <String>{'v', 'kind', 'id', 'session', 'status'};
const Set<String> _appliedKeys = <String>{
  'v',
  'kind',
  'id',
  'session',
  'status',
  'change',
  'value',
};
const Set<String> _appliedRequired = <String>{'v', 'kind', 'id', 'session', 'status', 'change'};
const Set<String> _refusedKeys = <String>{'v', 'kind', 'id', 'session', 'status', 'refusal'};
const Set<String> _refusedRequired = <String>{'v', 'kind', 'id', 'session', 'status', 'refusal'};
const Set<String> _failedKeys = <String>{'v', 'kind', 'id', 'session', 'status', 'error'};
const Set<String> _failedRequired = <String>{'v', 'kind', 'id', 'session', 'status', 'error'};
const Set<String> _errorKeys = <String>{'v', 'kind', 'id', 'session', 'error', 'detail'};
const Set<String> _errorRequired = <String>{'v', 'kind', 'session', 'error'};
const Set<String> _eventKeys = <String>{'v', 'kind', 'session', 'seq', 'change'};
const Set<String> _eventRequired = <String>{'v', 'kind', 'session', 'seq', 'change'};
const Set<String> _itemKeys = <String>{'kind', 'id'};
const Set<String> _loadKeys = <String>{'session', 'serial'};
const Set<String> _seekKeys = <String>{'load', 'target_ms', 'serial'};
const Set<String> _clientKeys = <String>{'session', 'generation'};
const Set<String> _attachValueKeys = <String>{'client', 'active', 'playing', 'favorite'};
const Set<String> _queueListValueKeys = <String>{
  'entries',
  'selected',
  'active',
  'shuffle',
  'repeat',
};
const Set<String> _queueListValueRequired = <String>{'entries', 'selected', 'active'};
const Set<String> _queueEntryKeys = <String>{'entry', 'track_id'};
const Set<String> _savedPageValueKeys = <String>{'revision', 'total', 'has_more', 'rows'};
const Set<String> _savedRowKeys = <String>{'item', 'favorite'};
const Set<String> _queuePageValueKeys = <String>{
  'revision',
  'total',
  'has_more',
  'rows',
  'selected',
  'active',
  'shuffle',
  'repeat',
};
const Set<String> _queuePageValueRequired = <String>{
  'revision',
  'total',
  'has_more',
  'rows',
  'selected',
  'active',
};
const Set<String> _playlistDirectoryPageValueKeys = <String>{
  'revision',
  'total',
  'has_more',
  'rows',
};
const Set<String> _bookmarkPageValueKeys = <String>{'revision', 'total', 'has_more', 'rows'};
const Set<String> _playlistListValueKeys = <String>{'playlists'};
const Set<String> _playlistSummaryKeys = <String>{'id', 'name', 'revision', 'count'};
const Set<String> _playlistPageValueKeys = <String>{'rows', 'total', 'has_more'};
const Set<String> _bookmarkListValueKeys = <String>{'bookmarks'};
const Set<String> _bookmarkPassageKeys = <String>{
  'id',
  'name',
  'edition',
  'kind',
  'section',
  'offset',
};
const Set<String> _bookmarkPageKeys = <String>{'id', 'name', 'edition', 'kind', 'page', 'layout'};
const Set<String> _bookmarkPageRequired = <String>{'id', 'name', 'edition', 'kind', 'page'};
const Set<String> _settingsValueKeys = <String>{
  'language',
  'theme',
  'region',
  'disabled_providers',
};
const Set<String> _favoriteChangeKeys = <String>{'kind', 'item'};
const Set<String> _saveChangeKeys = <String>{'kind', 'item'};
const Set<String> _playbackChangeKeys = <String>{'kind', 'playing', 'active'};
const Set<String> _enqueuedChangeKeys = <String>{'kind', 'entry', 'track_id', 'queue_len'};
const Set<String> _removedChangeKeys = <String>{'kind', 'entry', 'queue_len'};
const Set<String> _queueMovedChangeKeys = <String>{'kind', 'entry', 'before'};
const Set<String> _queueModeChangeKeys = <String>{'kind', 'shuffle', 'repeat'};
const Set<String> _playlistNamedChangeKeys = <String>{'kind', 'playlist', 'name', 'revision'};
const Set<String> _playlistAddedChangeKeys = <String>{
  'kind',
  'playlist',
  'entry',
  'track_id',
  'revision',
};
const Set<String> _playlistRemovedChangeKeys = <String>{'kind', 'playlist', 'entry', 'revision'};
const Set<String> _playlistMovedChangeKeys = <String>{
  'kind',
  'playlist',
  'entry',
  'before',
  'revision',
};
const Set<String> _bookmarkAddedChangeKeys = <String>{'kind', 'id', 'name', 'edition'};
const Set<String> _bookmarkRemovedChangeKeys = <String>{'kind', 'id'};
const Set<String> _settingsChangeKeys = <String>{
  'kind',
  'language',
  'theme',
  'region',
  'disabled_providers',
};
const Set<String> _activeKeys = <String>{'load', 'position_ms'};
const Set<String> _positionChangeKeys = <String>{'kind', 'load'};
const Set<String> _positionEventKeys = <String>{'kind', 'load', 'seek_serial'};
const Set<String> _positionRequired = <String>{'kind', 'load'};
const Set<String> _itemKinds = <String>{'track', 'album', 'video', 'book'};
const Set<String> _repeatModes = <String>{'off', 'all', 'one'};
const Set<String> _themes = <String>{'system', 'zinc', 'graphite'};

/// Decodes one v1 host response, retaining canonical u64 wire strings.
///
/// Throws [FormatException] for malformed JSON, unsupported envelopes, unknown
/// fields, invalid nested values, and values outside the unsigned 64-bit range.
Map<String, Object?> decodeReply(String input) {
  final Object? decoded = jsonDecode(input);
  _rejectDuplicateFields(input);
  final envelope = _object(decoded, 'envelope');
  final kind = _string(envelope, 'kind', 'envelope');
  switch (kind) {
    case 'result':
      _result(envelope);
      break;
    case 'error':
      _error(envelope);
      break;
    case 'event':
      _event(envelope);
      break;
    default:
      _invalid('unsupported envelope kind "$kind"');
  }
  return envelope;
}

void _result(Map<String, Object?> envelope) {
  _keys(envelope, _resultKeys, _resultRequired, 'result');
  _common(envelope, 'result');
  _u64(envelope['id'], 'result.id');
  final status = _string(envelope, 'status', 'result');
  switch (status) {
    case 'applied':
      _keys(envelope, _appliedKeys, _appliedRequired, 'result');
      final change = envelope['change'];
      if (change != null) {
        _change(change, 'result.change', allowSeekSerial: false);
      }
      if (envelope.containsKey('value')) {
        _value(envelope['value'], 'result.value');
      }
      break;
    case 'refused':
      _keys(envelope, _refusedKeys, _refusedRequired, 'result');
      _code(envelope['refusal'], 'result.refusal');
      break;
    case 'failed':
      _keys(envelope, _failedKeys, _failedRequired, 'result');
      _code(envelope['error'], 'result.error');
      break;
    default:
      _invalid('unsupported result status "$status"');
  }
}

void _error(Map<String, Object?> envelope) {
  _keys(envelope, _errorKeys, _errorRequired, 'error');
  _common(envelope, 'error');
  if (envelope.containsKey('id')) {
    _u64(envelope['id'], 'error.id');
  }
  _code(envelope['error'], 'error.error');
  // Diagnostic detail is deliberately op-independent JSON in v1.
}

void _event(Map<String, Object?> envelope) {
  _keys(envelope, _eventKeys, _eventRequired, 'event');
  _common(envelope, 'event');
  _u64(envelope['seq'], 'event.seq');
  final change = envelope['change'];
  if (change == null) _invalid('event.change must be an object');
  _change(change, 'event.change', allowSeekSerial: true);
}

void _common(Map<String, Object?> envelope, String path) {
  final version = envelope['v'];
  if (version is! int || version != _wireVersion) {
    _invalid('$path.v must be the integer 1');
  }
  _u64(envelope['session'], '$path.session');
}

void _change(Object? value, String path, {required bool allowSeekSerial}) {
  final change = _object(value, path);
  final kind = _string(change, 'kind', path);
  switch (kind) {
    case 'favorite':
      _keys(change, _favoriteChangeKeys, _favoriteChangeKeys, path);
      _item(change['item'], '$path.item');
      break;
    case 'saved':
    case 'unsaved':
      _keys(change, _saveChangeKeys, _saveChangeKeys, path);
      _item(change['item'], '$path.item');
      break;
    case 'playback':
      _keys(change, _playbackChangeKeys, _playbackChangeKeys, path);
      final playing = change['playing'];
      if (playing != null) _item(playing, '$path.playing');
      final active = change['active'];
      if (active != null) _active(active, '$path.active');
      break;
    case 'enqueued':
      _keys(change, _enqueuedChangeKeys, _enqueuedChangeKeys, path);
      _load(change['entry'], '$path.entry');
      _u64(change['track_id'], '$path.track_id');
      _u64(change['queue_len'], '$path.queue_len');
      break;
    case 'removed':
      _keys(change, _removedChangeKeys, _removedChangeKeys, path);
      _load(change['entry'], '$path.entry');
      _u64(change['queue_len'], '$path.queue_len');
      break;
    case 'queue_moved':
      _keys(change, _queueMovedChangeKeys, _queueMovedChangeKeys, path);
      _load(change['entry'], '$path.entry');
      final before = change['before'];
      if (before != null) _load(before, '$path.before');
      break;
    case 'queue_mode':
      _keys(change, _queueModeChangeKeys, _queueModeChangeKeys, path);
      if (change['shuffle'] is! bool) {
        _invalid('$path.shuffle must be a boolean');
      }
      final repeat = _string(change, 'repeat', path);
      if (!_repeatModes.contains(repeat)) {
        _invalid('unsupported repeat mode "$repeat"');
      }
      break;
    case 'playlist_created':
    case 'playlist_renamed':
      _keys(change, _playlistNamedChangeKeys, _playlistNamedChangeKeys, path);
      _u64(change['playlist'], '$path.playlist');
      _string(change, 'name', path);
      _u64(change['revision'], '$path.revision');
      break;
    case 'playlist_added':
      _keys(change, _playlistAddedChangeKeys, _playlistAddedChangeKeys, path);
      _u64(change['playlist'], '$path.playlist');
      _load(change['entry'], '$path.entry');
      _u64(change['track_id'], '$path.track_id');
      _u64(change['revision'], '$path.revision');
      break;
    case 'playlist_removed':
      _keys(change, _playlistRemovedChangeKeys, _playlistRemovedChangeKeys, path);
      _u64(change['playlist'], '$path.playlist');
      _load(change['entry'], '$path.entry');
      _u64(change['revision'], '$path.revision');
      break;
    case 'playlist_moved':
      _keys(change, _playlistMovedChangeKeys, _playlistMovedChangeKeys, path);
      _u64(change['playlist'], '$path.playlist');
      _load(change['entry'], '$path.entry');
      final before = change['before'];
      if (before != null) _load(before, '$path.before');
      _u64(change['revision'], '$path.revision');
      break;
    case 'bookmark_added':
      _keys(change, _bookmarkAddedChangeKeys, _bookmarkAddedChangeKeys, path);
      _u64(change['id'], '$path.id');
      _string(change, 'name', path);
      _u64(change['edition'], '$path.edition');
      break;
    case 'bookmark_removed':
      _keys(change, _bookmarkRemovedChangeKeys, _bookmarkRemovedChangeKeys, path);
      _u64(change['id'], '$path.id');
      break;
    case 'settings':
      _keys(change, _settingsChangeKeys, _settingsChangeKeys, path);
      _settingsFields(change, path);
      break;
    case 'position':
      _keys(
        change,
        allowSeekSerial ? _positionEventKeys : _positionChangeKeys,
        _positionRequired,
        path,
      );
      _load(change['load'], '$path.load');
      if (allowSeekSerial && change.containsKey('seek_serial')) {
        _u64(change['seek_serial'], '$path.seek_serial');
      }
      break;
    default:
      _invalid('unsupported change kind "$kind"');
  }
}

void _item(Object? value, String path) {
  final item = _object(value, path);
  _keys(item, _itemKeys, _itemKeys, path);
  final kind = _string(item, 'kind', path);
  if (!_itemKinds.contains(kind)) _invalid('unsupported item kind "$kind"');
  _u64(item['id'], '$path.id');
}

void _load(Object? value, String path) {
  final load = _object(value, path);
  _keys(load, _loadKeys, _loadKeys, path);
  _u64(load['session'], '$path.session');
  _u64(load['serial'], '$path.serial');
}

/// An active playback load with its position, shared by attach snapshots and
/// playback change notifications.
void _active(Object? value, String path) {
  final current = _object(value, path);
  _keys(current, _activeKeys, _activeKeys, path);
  _load(current['load'], '$path.load');
  _u64(current['position_ms'], '$path.position_ms');
}

void _seek(Map<String, Object?> seek, String path) {
  _keys(seek, _seekKeys, _seekKeys, path);
  _load(seek['load'], '$path.load');
  _u64(seek['target_ms'], '$path.target_ms');
  _u64(seek['serial'], '$path.serial');
}

void _value(Object? value, String path) {
  final object = _object(value, path);
  if (object.containsKey('entries')) {
    _queueListValue(object, path);
  } else if (object.containsKey('playlists')) {
    _playlistListValue(object, path);
  } else if (object.containsKey('bookmarks')) {
    _bookmarkListValue(object, path);
  } else if (object.keys.any(_settingsValueKeys.contains)) {
    _settingsValue(object, path);
  } else if (object.containsKey('revision')) {
    // Page-shaped values carrying a stable snapshot revision. queue.page
    // always carries selected and active; the remaining revisioned page
    // shapes (library.saved_page, playlist.directory_page, bookmark.page)
    // share their top-level keys and are distinguished by row shape.
    if (object.containsKey('selected') || object.containsKey('active')) {
      _queuePageValue(object, path);
    } else {
      _revisionedRowsValue(object, path);
    }
  } else if (object.keys.any(_playlistPageValueKeys.contains)) {
    _playlistPageValue(object, path);
  } else if (object.keys.any(_attachValueKeys.contains)) {
    _attachValue(object, path);
  } else if (object.keys.any(_seekKeys.contains)) {
    _seek(object, path);
  } else {
    _invalid('$path has an unknown object shape');
  }
}

/// Dispatches a revisioned page value whose top-level keys are exactly
/// `{revision, total, has_more, rows}` to the validator matching its row
/// shape: `library.saved_page` rows carry `item`/`favorite`,
/// `playlist.directory_page` rows carry `id`/`name`/`revision`/`count`, and
/// `bookmark.page` rows carry `id`/`name`/`edition`/`kind`. An empty rows
/// array satisfies all three shapes and is validated as a saved page.
void _revisionedRowsValue(Map<String, Object?> value, String path) {
  final rows = value['rows'];
  if (rows is List && rows.isNotEmpty) {
    final first = rows[0];
    if (first is Map) {
      if (first.containsKey('item')) {
        _savedPageValue(value, path);
        return;
      }
      if (first.containsKey('count')) {
        _playlistDirectoryPageValue(value, path);
        return;
      }
      if (first.containsKey('edition') || first.containsKey('kind')) {
        _bookmarkPageValue(value, path);
        return;
      }
    }
  }
  _savedPageValue(value, path);
}

/// Validates a `queue.page` reply value: the stable snapshot revision, total,
/// continuation flag, bounded occurrence rows, selection and active playback,
/// plus optional shuffle and repeat modes when the request carried
/// `includeMode`.
void _queuePageValue(Map<String, Object?> value, String path) {
  _keys(value, _queuePageValueKeys, _queuePageValueRequired, path);
  _u64(value['revision'], '$path.revision');
  _u64(value['total'], '$path.total');
  if (value['has_more'] is! bool) {
    _invalid('$path.has_more must be a boolean');
  }
  final rows = value['rows'];
  if (rows is! List) _invalid('$path.rows must be an array');
  for (var i = 0; i < rows.length; i++) {
    final rowPath = '$path.rows[$i]';
    final row = _object(rows[i], rowPath);
    _keys(row, _queueEntryKeys, _queueEntryKeys, rowPath);
    _load(row['entry'], '$rowPath.entry');
    _u64(row['track_id'], '$rowPath.track_id');
  }
  final selected = value['selected'];
  if (selected != null) _load(selected, '$path.selected');
  final active = value['active'];
  if (active != null) _active(active, '$path.active');
  final shuffle = value['shuffle'];
  if (shuffle != null && shuffle is! bool) {
    _invalid('$path.shuffle must be a boolean');
  }
  final repeat = value['repeat'];
  if (repeat != null) {
    if (repeat is! String || !_repeatModes.contains(repeat)) {
      _invalid('$path.repeat has an unsupported mode');
    }
  }
}

/// Validates a `playlist.directory_page` reply value: the stable directory
/// revision, total, continuation flag and bounded playlist summary rows.
void _playlistDirectoryPageValue(Map<String, Object?> value, String path) {
  _keys(value, _playlistDirectoryPageValueKeys, _playlistDirectoryPageValueKeys, path);
  _u64(value['revision'], '$path.revision');
  _u64(value['total'], '$path.total');
  if (value['has_more'] is! bool) {
    _invalid('$path.has_more must be a boolean');
  }
  final rows = value['rows'];
  if (rows is! List) _invalid('$path.rows must be an array');
  for (var i = 0; i < rows.length; i++) {
    final rowPath = '$path.rows[$i]';
    final row = _object(rows[i], rowPath);
    _keys(row, _playlistSummaryKeys, _playlistSummaryKeys, rowPath);
    _u64(row['id'], '$rowPath.id');
    _string(row, 'name', rowPath);
    _u64(row['revision'], '$rowPath.revision');
    _u64(row['count'], '$rowPath.count');
  }
}

/// Validates a `bookmark.page` reply value: the stable bookmark revision,
/// total, continuation flag and bounded bookmark rows. Row shapes are
/// identical to `bookmark.list`.
void _bookmarkPageValue(Map<String, Object?> value, String path) {
  _keys(value, _bookmarkPageValueKeys, _bookmarkPageValueKeys, path);
  _u64(value['revision'], '$path.revision');
  _u64(value['total'], '$path.total');
  if (value['has_more'] is! bool) {
    _invalid('$path.has_more must be a boolean');
  }
  final rows = value['rows'];
  if (rows is! List) _invalid('$path.rows must be an array');
  for (var i = 0; i < rows.length; i++) {
    _bookmarkRow(rows[i], '$path.rows[$i]');
  }
}

void _queueListValue(Map<String, Object?> value, String path) {
  _keys(value, _queueListValueKeys, _queueListValueRequired, path);
  final entries = value['entries'];
  if (entries is! List) _invalid('$path.entries must be an array');
  for (var i = 0; i < entries.length; i++) {
    final row = _object(entries[i], '$path.entries[$i]');
    _keys(row, _queueEntryKeys, _queueEntryKeys, '$path.entries[$i]');
    _load(row['entry'], '$path.entries[$i].entry');
    _u64(row['track_id'], '$path.entries[$i].track_id');
  }
  final selected = value['selected'];
  if (selected != null) _load(selected, '$path.selected');
  final active = value['active'];
  if (active != null) _active(active, '$path.active');
  // Optional queue modes, present when the request carried includeMode.
  final shuffle = value['shuffle'];
  if (shuffle != null && shuffle is! bool) {
    _invalid('$path.shuffle must be a boolean');
  }
  final repeat = value['repeat'];
  if (repeat != null) {
    if (repeat is! String || !_repeatModes.contains(repeat)) {
      _invalid('$path.repeat has an unsupported mode');
    }
  }
}

void _playlistListValue(Map<String, Object?> value, String path) {
  _keys(value, _playlistListValueKeys, _playlistListValueKeys, path);
  final playlists = value['playlists'];
  if (playlists is! List) _invalid('$path.playlists must be an array');
  for (var i = 0; i < playlists.length; i++) {
    final rowPath = '$path.playlists[$i]';
    final row = _object(playlists[i], rowPath);
    _keys(row, _playlistSummaryKeys, _playlistSummaryKeys, rowPath);
    _u64(row['id'], '$rowPath.id');
    _string(row, 'name', rowPath);
    _u64(row['revision'], '$rowPath.revision');
    _u64(row['count'], '$rowPath.count');
  }
}

void _playlistPageValue(Map<String, Object?> value, String path) {
  _keys(value, _playlistPageValueKeys, _playlistPageValueKeys, path);
  _u64(value['total'], '$path.total');
  if (value['has_more'] is! bool) {
    _invalid('$path.has_more must be a boolean');
  }
  final rows = value['rows'];
  if (rows is! List) _invalid('$path.rows must be an array');
  for (var i = 0; i < rows.length; i++) {
    final rowPath = '$path.rows[$i]';
    final row = _object(rows[i], rowPath);
    _keys(row, _queueEntryKeys, _queueEntryKeys, rowPath);
    _load(row['entry'], '$rowPath.entry');
    _u64(row['track_id'], '$rowPath.track_id');
  }
}

void _bookmarkListValue(Map<String, Object?> value, String path) {
  _keys(value, _bookmarkListValueKeys, _bookmarkListValueKeys, path);
  final bookmarks = value['bookmarks'];
  if (bookmarks is! List) _invalid('$path.bookmarks must be an array');
  for (var i = 0; i < bookmarks.length; i++) {
    _bookmarkRow(bookmarks[i], '$path.bookmarks[$i]');
  }
}

/// Validates one bookmark row, shared by `bookmark.list` and `bookmark.page`
/// so both produce identical row shapes.
void _bookmarkRow(Object? value, String path) {
  final row = _object(value, path);
  final kind = _string(row, 'kind', path);
  switch (kind) {
    case 'passage':
      _keys(row, _bookmarkPassageKeys, _bookmarkPassageKeys, path);
      _u64(row['id'], '$path.id');
      _string(row, 'name', path);
      _u64(row['edition'], '$path.edition');
      _u64(row['section'], '$path.section');
      _u64(row['offset'], '$path.offset');
      break;
    case 'page':
      _keys(row, _bookmarkPageKeys, _bookmarkPageRequired, path);
      _u64(row['id'], '$path.id');
      _string(row, 'name', path);
      _u64(row['edition'], '$path.edition');
      _u64(row['page'], '$path.page');
      // Optional fixed-layout id. Absent means layout zero; the host omits
      // the key on the default layout and never sends an explicit zero.
      final layout = row['layout'];
      if (layout != null && _u64(layout, '$path.layout') == BigInt.zero) {
        _invalid('$path.layout must be nonzero when present');
      }
      break;
    default:
      _invalid('unsupported bookmark kind "$kind"');
  }
}

void _settingsValue(Map<String, Object?> value, String path) {
  _keys(value, _settingsValueKeys, _settingsValueKeys, path);
  _settingsFields(value, path);
}

void _settingsFields(Map<String, Object?> value, String path) {
  _string(value, 'language', path);
  final theme = _string(value, 'theme', path);
  if (!_themes.contains(theme)) _invalid('unsupported theme "$theme"');
  _string(value, 'region', path);
  final disabled = value['disabled_providers'];
  if (disabled is! List) {
    _invalid('$path.disabled_providers must be an array');
  }
  for (var i = 0; i < disabled.length; i++) {
    _u64(disabled[i], '$path.disabled_providers[$i]');
  }
}

void _savedPageValue(Map<String, Object?> value, String path) {
  _keys(value, _savedPageValueKeys, _savedPageValueKeys, path);
  _u64(value['revision'], '$path.revision');
  _u64(value['total'], '$path.total');
  if (value['has_more'] is! bool) {
    _invalid('$path.has_more must be a boolean');
  }
  final rows = value['rows'];
  if (rows is! List) _invalid('$path.rows must be an array');
  for (var i = 0; i < rows.length; i++) {
    final row = _object(rows[i], '$path.rows[$i]');
    _keys(row, _savedRowKeys, _savedRowKeys, '$path.rows[$i]');
    _item(row['item'], '$path.rows[$i].item');
    if (row['favorite'] is! bool) {
      _invalid('$path.rows[$i].favorite must be a boolean');
    }
  }
}

void _attachValue(Map<String, Object?> value, String path) {
  _keys(value, _attachValueKeys, _attachValueKeys, path);
  final client = _object(value['client'], '$path.client');
  _keys(client, _clientKeys, _clientKeys, '$path.client');
  _u64(client['session'], '$path.client.session');
  _u64(client['generation'], '$path.client.generation');

  final active = value['active'];
  if (active != null) _active(active, '$path.active');
  final playing = value['playing'];
  if (playing != null) _item(playing, '$path.playing');
  if (value['favorite'] is! bool) {
    _invalid('$path.favorite must be a boolean');
  }
}

Map<String, Object?> _object(Object? value, String path) {
  if (value is! Map) _invalid('$path must be an object');
  final result = <String, Object?>{};
  for (final entry in value.entries) {
    final key = entry.key;
    if (key is! String) _invalid('$path has a non-string key');
    result[key] = entry.value;
  }
  return result;
}

void _keys(Map<String, Object?> object, Set<String> allowed, Set<String> required, String path) {
  for (final key in object.keys) {
    if (!allowed.contains(key)) _invalid('$path has unknown field "$key"');
  }
  for (final key in required) {
    if (!object.containsKey(key)) _invalid('$path is missing "$key"');
  }
}

String _string(Map<String, Object?> object, String key, String path) {
  final value = object[key];
  if (value is! String) _invalid('$path.$key must be a string');
  return value;
}

void _code(Object? value, String path) {
  if (value is! String || value.isEmpty) {
    _invalid('$path must be a non-empty string');
  }
}

BigInt _u64(Object? value, String path) {
  if (value is! String || value.isEmpty) {
    _invalid('$path must be a canonical decimal string');
  }
  if (value.length > 1 && value.startsWith('0')) {
    _invalid('$path has a leading zero');
  }
  for (final codeUnit in value.codeUnits) {
    if (codeUnit < 48 || codeUnit > 57) {
      _invalid('$path must contain decimal digits only');
    }
  }
  if (value.length > 20) _invalid('$path overflows u64');
  final parsed = BigInt.tryParse(value);
  if (parsed == null || parsed > _maxU64) _invalid('$path overflows u64');
  return parsed;
}

void _rejectDuplicateFields(String input) {
  _DuplicateFieldChecker(input).check();
}

class _DuplicateFieldChecker {
  _DuplicateFieldChecker(this.input);

  final String input;
  var index = 0;

  void check() {
    _value();
  }

  void _whitespace() {
    while (index < input.length) {
      final unit = input.codeUnitAt(index);
      if (unit != 32 && unit != 9 && unit != 10 && unit != 13) return;
      index++;
    }
  }

  String _string() {
    final start = index;
    index++;
    while (index < input.length) {
      final unit = input.codeUnitAt(index++);
      if (unit == 34) {
        return jsonDecode(input.substring(start, index)) as String;
      }
      if (unit == 92) index++;
    }
    _invalid('unterminated JSON string');
  }

  void _value() {
    _whitespace();
    if (index >= input.length) _invalid('missing JSON value');
    final unit = input.codeUnitAt(index);
    if (unit == 123) {
      _object();
      return;
    }
    if (unit == 91) {
      _array();
      return;
    }
    if (unit == 34) {
      _string();
      return;
    }
    while (index < input.length) {
      final unit = input.codeUnitAt(index);
      if (unit == 44 ||
          unit == 93 ||
          unit == 125 ||
          unit == 32 ||
          unit == 9 ||
          unit == 10 ||
          unit == 13) {
        return;
      }
      index++;
    }
  }

  void _object() {
    index++;
    final keys = <String>{};
    _whitespace();
    if (input.codeUnitAt(index) == 125) {
      index++;
      return;
    }
    while (true) {
      _whitespace();
      final key = _string();
      if (!keys.add(key)) _invalid('duplicate field "$key"');
      _whitespace();
      index++;
      _value();
      _whitespace();
      final delimiter = input.codeUnitAt(index++);
      if (delimiter == 125) return;
    }
  }

  void _array() {
    index++;
    _whitespace();
    if (input.codeUnitAt(index) == 93) {
      index++;
      return;
    }
    while (true) {
      _value();
      _whitespace();
      final delimiter = input.codeUnitAt(index++);
      if (delimiter == 93) return;
    }
  }
}

Never _invalid(String message) {
  throw FormatException(message);
}
