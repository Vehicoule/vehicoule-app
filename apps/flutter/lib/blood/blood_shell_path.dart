import 'dart:io';

/// The stable file name used for the debug shell checkpoint.
const String shellCheckpointFileName = 'checkpoint.db';

final RegExp _debugNamespacePattern = RegExp(r'^[A-Za-z0-9_-][A-Za-z0-9._-]{0,127}$');

/// Validates a debug namespace as one portable path segment.
///
/// The returned value is identical to [debugNamespace]. Separators, traversal
/// segments, empty names and names outside the portable ASCII set are refused.
String validateDebugNamespace(String debugNamespace) {
  if (debugNamespace.isEmpty ||
      debugNamespace == '.' ||
      debugNamespace == '..' ||
      !_debugNamespacePattern.hasMatch(debugNamespace)) {
    throw ArgumentError.value(
      debugNamespace,
      'debugNamespace',
      'must be one portable path segment of at most 128 characters',
    );
  }
  return debugNamespace;
}

/// Selects the checkpoint path for one debug shell namespace.
///
/// [applicationSupportDirectory] must be an existing absolute directory
/// supplied by the host. The returned path is
/// `<applicationSupportDirectory>/<debugNamespace>/checkpoint.db`.
/// The namespace directory is created with owner-only permissions on POSIX.
/// Existing regular checkpoint files are left untouched; a missing checkpoint
/// file is not created. Symbolic links and other unexpected file types are
/// refused. This function never initializes or deletes a database.
///
/// Throws [ArgumentError] for invalid inputs and [FileSystemException] for an
/// unsafe or unexpected filesystem object.
String selectShellPath(String applicationSupportDirectory, String debugNamespace) {
  final namespace = validateDebugNamespace(debugNamespace);
  final rootPath = _validateApplicationSupportDirectory(applicationSupportDirectory);
  final directoryPath = _join(rootPath, namespace);
  _ensurePrivateDirectory(rootPath, directoryPath);
  final filePath = _join(directoryPath, shellCheckpointFileName);
  _validateCheckpointFile(filePath);
  // Check the parent again after inspecting the file, so a replaced parent is
  // not silently accepted on the way back to the caller.
  _validatePrivateDirectory(directoryPath);
  return filePath;
}

String _validateApplicationSupportDirectory(String path) {
  if (path.isEmpty ||
      path.contains('\u0000') ||
      !Directory(path).isAbsolute ||
      _hasTraversalSegment(path)) {
    throw ArgumentError.value(
      path,
      'applicationSupportDirectory',
      'must be an absolute directory without traversal segments',
    );
  }
  final normalized = _withoutTrailingSeparators(path);
  final type = FileSystemEntity.typeSync(normalized, followLinks: false);
  if (type == FileSystemEntityType.link) {
    throw FileSystemException(
      'Application support directory must not be a symbolic link',
      normalized,
    );
  }
  if (type != FileSystemEntityType.directory) {
    throw ArgumentError.value(
      path,
      'applicationSupportDirectory',
      'must name an existing directory',
    );
  }
  return normalized;
}

void _ensurePrivateDirectory(String rootPath, String directoryPath) {
  final type = FileSystemEntity.typeSync(directoryPath, followLinks: false);
  if (type == FileSystemEntityType.link) {
    throw FileSystemException('Checkpoint directory must not be a symbolic link', directoryPath);
  }
  if (type == FileSystemEntityType.notFound) {
    _createPrivateDirectory(rootPath, directoryPath);
  } else if (type != FileSystemEntityType.directory) {
    throw FileSystemException('Checkpoint parent is not a directory', directoryPath);
  }
  _validatePrivateDirectory(directoryPath);
}

void _createPrivateDirectory(String rootPath, String directoryPath) {
  // createTempSync uses the platform's private-directory creation primitive.
  // Renaming that empty directory avoids creating the checkpoint file and
  // avoids relying on an external chmod process.
  final temporary = Directory(rootPath).createTempSync('.shell-path-');
  var installed = false;
  try {
    final existing = FileSystemEntity.typeSync(directoryPath, followLinks: false);
    if (existing != FileSystemEntityType.notFound) {
      throw FileSystemException('Checkpoint directory changed during creation', directoryPath);
    }
    temporary.renameSync(directoryPath);
    installed = true;
  } finally {
    if (!installed) {
      final temporaryType = FileSystemEntity.typeSync(temporary.path, followLinks: false);
      // The temporary directory is empty. Never recursively remove a path
      // which could have been replaced while creation was in progress.
      if (temporaryType == FileSystemEntityType.directory) {
        temporary.deleteSync();
      }
    }
  }
}

void _validatePrivateDirectory(String path) {
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  if (type == FileSystemEntityType.link) {
    throw FileSystemException('Checkpoint directory must not be a symbolic link', path);
  }
  if (type != FileSystemEntityType.directory) {
    throw FileSystemException('Checkpoint parent is not a directory', path);
  }
  if (!Platform.isWindows) {
    final mode = FileStat.statSync(path).mode & 0x1ff; // 0777
    if (mode != 0x1c0) {
      // 0700
      throw FileSystemException('Checkpoint directory must have owner-only mode 0700', path);
    }
  }
}

void _validateCheckpointFile(String path) {
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  if (type == FileSystemEntityType.link) {
    throw FileSystemException('Checkpoint file must not be a symbolic link', path);
  }
  if (type != FileSystemEntityType.notFound && type != FileSystemEntityType.file) {
    throw FileSystemException('Checkpoint path is not a regular file', path);
  }
}

bool _hasTraversalSegment(String path) {
  for (final segment in path.split(RegExp(r'[/\\]'))) {
    if (segment == '.' || segment == '..') return true;
  }
  return false;
}

String _withoutTrailingSeparators(String path) {
  var end = path.length;
  while (end > 0 && _isSeparator(path.codeUnitAt(end - 1))) {
    end -= 1;
  }
  if (end == 0) return path;
  final stripped = path.substring(0, end);
  if (Platform.isWindows && RegExp(r'^[A-Za-z]:$').hasMatch(stripped)) {
    return '$stripped\\';
  }
  return stripped;
}

bool _isSeparator(int codeUnit) {
  return codeUnit == 47 || (Platform.isWindows && codeUnit == 92);
}

String _join(String parent, String child) {
  if (parent.endsWith(Platform.pathSeparator) || (Platform.isWindows && parent.endsWith('/'))) {
    return '$parent$child';
  }
  return '$parent${Platform.pathSeparator}$child';
}
