import 'dart:io';

import 'package:path/path.dart' as p;

/// Resolve [relative] under [root], rejecting escapes and (when present) out-of-root symlinks.
String resolveUnderPluginRoot(Directory root, String relative) {
  final rel = relative.replaceAll('\\', '/');
  if (rel.isEmpty || p.isAbsolute(rel) || rel.startsWith('/')) {
    throw ArgumentError('invalid path: $relative');
  }
  for (final seg in rel.split('/')) {
    if (seg == '..' || seg == '.') {
      throw ArgumentError('invalid path: $relative');
    }
  }

  final rootPath = p.normalize(root.absolute.path);
  final joined = p.normalize(p.join(rootPath, rel));
  if (joined != rootPath && !p.isWithin(rootPath, joined)) {
    throw ArgumentError('path escapes plugin root: $relative');
  }

  final entity = File(joined);
  if (entity.existsSync() || FileSystemEntity.isLinkSync(joined)) {
    try {
      final resolved = p.normalize(entity.resolveSymbolicLinksSync());
      if (resolved != rootPath && !p.isWithin(rootPath, resolved)) {
        throw ArgumentError('path symlink escapes plugin root: $relative');
      }
      return resolved;
    } on FileSystemException {
      throw ArgumentError('path symlink escapes plugin root: $relative');
    }
  }

  // New path: ensure we are not writing through a symlink parent outside root.
  var parent = p.dirname(joined);
  while (parent != rootPath && p.isWithin(rootPath, parent)) {
    if (FileSystemEntity.isLinkSync(parent)) {
      final resolvedParent = p.normalize(Directory(parent).resolveSymbolicLinksSync());
      if (resolvedParent != rootPath && !p.isWithin(rootPath, resolvedParent)) {
        throw ArgumentError('path symlink escapes plugin root: $relative');
      }
      break;
    }
    final next = p.dirname(parent);
    if (next == parent) break;
    parent = next;
  }

  return joined;
}

/// Relative path form of [absolutePath] under [root] using `/` separators.
String relativeUnderPluginRoot(Directory root, String absolutePath) {
  final rootPath = p.normalize(root.absolute.path);
  final abs = p.normalize(absolutePath);
  if (abs != rootPath && !p.isWithin(rootPath, abs)) {
    throw ArgumentError('path escapes plugin root: $absolutePath');
  }
  return p.relative(abs, from: rootPath).replaceAll('\\', '/');
}
