import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/configs/fk_cache_root.dart';
import 'package:jmcomic3/fk_ext/fk_cache_alerts.dart';
import 'package:jmcomic3/fk_ext/images/fk_image_activity.dart';

import 'fk_image_cache_index.dart';

/// Public, engine-independent image cache ("cache A").
///
/// Every image the app decodes is also kept here under a deterministic key, so
/// a later launch (or a backend cache miss / offline start) can resolve the
/// image without asking the Rust backend at all.
///
/// Layout: `<shared JMC dir>/tmp/` with one folder per identity so entries are
/// never mixed together:
///
/// * `p/<comicId>/<sha1(imageName)>.jmc` — reader pages
/// * `c/<comicId>/3x4.jmc`, `c/<comicId>/square.jmc` — covers
/// * `u/<sha1(photoName)>.jmc` — avatars/photos
///
/// The extension is intentionally not an image extension; Flutter decodes by
/// content, so the raw JPEG/PNG/WebP bytes are still usable. A `.nomedia` file
/// keeps the Android media scanner from indexing the cache.
class FkImageCache {
  FkImageCache({String? rootOverride}) : _rootOverride = rootOverride;

  static final FkImageCache instance = FkImageCache();

  /// Extension used inside [rootLabel]; not an image extension on purpose.
  static const String extension = 'jmc';

  /// The cache never evicts on its own: users delete entries explicitly from
  /// the cache management screens. No size or age limit is applied here.

  final String? _rootOverride;

  String? _root;
  bool _resolved = false;
  Future<String?>? _resolving;
  DateTime _lastResolveAttempt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _mirroring = false;
  final Set<int> _mirroredAlbums = <int>{};
  final Set<int> _mirroredChapters = <int>{};

  /// Directory actually used, or a placeholder when nothing is writable.
  String get rootLabel => _root ?? '(不可用)';

  static String pageKey(int id, String imageName) => 'p:$id:$imageName';

  static String cover3x4Key(int comicId) => 'c3:$comicId';

  static String coverSquareKey(int comicId) => 'cs:$comicId';

  static String photoKey(String photoName) => 'ph:$photoName';

  /// True when [path] already points inside this cache.
  bool isCachePath(String path) {
    final root = _root;
    if (root == null) {
      return false;
    }
    final normalized = path.replaceAll('\\', '/');
    return normalized.startsWith('$root/') || normalized == root;
  }

  /// Returns the cached path for [key], or null when there is no usable file.
  Future<String?> lookup(String key) async {
    final root = await _ensureRoot();
    if (root == null) {
      return null;
    }
    final file = File('$root/${_relativePathForKey(key)}');
    try {
      if (!await file.exists()) {
        return null;
      }
      final length = await file.length();
      if (length <= 0) {
        await file.delete();
        return null;
      }
      return file.path;
    } catch (e) {
      debugPrient('FkImageCache lookup failed [$key]: $e');
      return null;
    }
  }

  /// Synchronous variant of [lookup] for hot scanning loops.
  ///
  /// Returns null when the root has not been resolved yet; callers that rely
  /// on it must await [ensureReadyRoot] first.
  String? lookupSync(String key) {
    final root = _root;
    if (root == null) {
      return null;
    }
    final file = File('$root/${_relativePathForKey(key)}');
    try {
      if (!file.existsSync()) {
        return null;
      }
      final length = file.lengthSync();
      if (length <= 0) {
        file.deleteSync();
        return null;
      }
      return file.path;
    } catch (e) {
      debugPrient('FkImageCache lookupSync failed [$key]: $e');
      return null;
    }
  }

  /// Copies [sourcePath] into the cache when [key] is missing.
  Future<String?> storeFromPath(String key, String sourcePath) async {
    try {
      final source = File(sourcePath);
      if (!await source.exists()) {
        return null;
      }
      final bytes = await source.readAsBytes();
      return await storeBytes(key, bytes);
    } catch (e) {
      debugPrient('FkImageCache copy failed [$key]: $e');
      return null;
    }
  }

  /// Writes [bytes] under [key] and returns the cached path.
  Future<String?> storeBytes(String key, Uint8List bytes) async {
    if (bytes.isEmpty) {
      return null;
    }
    final root = await _ensureRoot();
    if (root == null) {
      return null;
    }
    final target = File('$root/${_relativePathForKey(key)}');
    final temp = File('${target.path}.part');
    try {
      await target.parent.create(recursive: true);
      await temp.writeAsBytes(bytes, flush: true);
      if (await target.exists()) {
        await target.delete();
      }
      await temp.rename(target.path);
      return target.path;
    } catch (e) {
      debugPrient('FkImageCache store failed [$key]: $e');
      try {
        if (await temp.exists()) {
          await temp.delete();
        }
      } catch (_) {}
      return null;
    }
  }

  /// Current file count / byte size of the public cache.
  Future<({int files, int bytes})> stats() async {
    final root = await _ensureRoot();
    if (root == null) {
      return (files: 0, bytes: 0);
    }
    var files = 0;
    var bytes = 0;
    try {
      await for (final entity in Directory(
        root,
      ).list(recursive: true, followLinks: false)) {
        if (entity is! File || !entity.path.endsWith('.$extension')) {
          continue;
        }
        files++;
        try {
          bytes += await entity.length();
        } catch (_) {}
      }
    } catch (e) {
      debugPrient('FkImageCache stats failed: $e');
    }
    return (files: files, bytes: bytes);
  }

  /// Mirrors every page of completed downloads into this cache.
  ///
  /// Runs in the background when the downloads list is opened; each album is
  /// mirrored once per session so polling never restarts the copy.
  Future<void> mirrorDownloadedAlbums(Iterable<DownloadAlbum> albums) async {
    if (_mirroring) {
      return;
    }
    _mirroring = true;
    try {
      for (final album in albums) {
        if (!album.isDownloaded || _mirroredAlbums.contains(album.id)) {
          continue;
        }
        try {
          final create = await methods.downloadById(album.id);
          if (create == null) {
            continue;
          }
          FkImageCacheIndex.instance.registerComic(
            id: album.id,
            name: album.name,
            chapters: [for (final chapter in create.chapters) chapter.id],
            imageTotal: album.imageCount,
          );
          for (final chapter in create.chapters) {
            await mirrorChapterPages(chapter.id);
          }
          _mirroredAlbums.add(album.id);
        } catch (e) {
          debugPrient('FkImageCache mirror album ${album.id} failed: $e');
        }
      }
    } finally {
      _mirroring = false;
    }
  }

  Future<void> mirrorChapterPages(int chapterId) async {
    if (_mirroredChapters.contains(chapterId)) {
      return;
    }
    _mirroredChapters.add(chapterId);
    final activity = FkImageActivity.instance;
    activity.begin();
    try {
      final images = await methods.dlImageByChapterId(chapterId);
      for (final image in images) {
        final path = image.localPath?.trim();
        if (path == null || path.isEmpty) {
          continue;
        }
        final key = pageKey(chapterId, image.name);
        if (await lookup(key) != null) {
          continue;
        }
        await storeFromPath(key, path);
      }
    } catch (e) {
      _mirroredChapters.remove(chapterId);
      debugPrient('FkImageCache mirror chapter $chapterId failed: $e');
    } finally {
      activity.end();
    }
  }

  /// Resolved cache root, creating it on first use.
  /// Forces the next operation to resolve the (possibly changed) cache root.
  void resetRoot() {
    _resolved = false;
    _root = null;
    _resolving = null;
  }

  Future<String?> ensureReadyRoot() => _ensureRoot();

  /// File count / byte size of the given relative folders.
  Future<({int files, int bytes})> measure(List<String> relativeDirs) async {
    final root = await _ensureRoot();
    if (root == null) {
      return (files: 0, bytes: 0);
    }
    var files = 0;
    var bytes = 0;
    for (final relative in relativeDirs) {
      final dir = Directory('$root/$relative');
      try {
        if (!await dir.exists()) {
          continue;
        }
        await for (final entity in dir.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is! File || !entity.path.endsWith('.$extension')) {
            continue;
          }
          files++;
          try {
            bytes += await entity.length();
          } catch (_) {}
        }
      } catch (_) {}
    }
    return (files: files, bytes: bytes);
  }

  /// Deletes the given relative folders (used by per-comic cache removal).
  Future<void> removeRelativeDirs(List<String> relativeDirs) async {
    final root = await _ensureRoot();
    if (root == null) {
      return;
    }
    for (final relative in relativeDirs) {
      try {
        final dir = Directory('$root/$relative');
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      } catch (e) {
        debugPrient('FkImageCache remove $relative failed: $e');
      }
    }
  }

  Future<void> clear() async {
    final root = await _ensureRoot();
    if (root == null) {
      return;
    }
    try {
      await for (final entity in Directory(
        root,
      ).list(recursive: true, followLinks: false)) {
        if (entity is File &&
            (entity.path.endsWith('.$extension') ||
                entity.path.endsWith('.part'))) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
      await _removeEmptyDirectories(root);
    } catch (e) {
      debugPrient('FkImageCache clear failed: $e');
    }
  }

  /// Removes id folders that no longer hold any cached file.
  Future<void> _removeEmptyDirectories(String root) async {
    try {
      final dirs = <Directory>[];
      await for (final entity in Directory(
        root,
      ).list(recursive: true, followLinks: false)) {
        if (entity is Directory) {
          dirs.add(entity);
        }
      }
      // Deepest first so parent folders become empty as well.
      dirs.sort((a, b) => b.path.length.compareTo(a.path.length));
      for (final dir in dirs) {
        try {
          if (await dir.list(followLinks: false).isEmpty) {
            await dir.delete();
          }
        } catch (_) {}
      }
    } catch (_) {}
  }

  String _relativePathForKey(String key) {
    if (key.startsWith('p:')) {
      final rest = key.substring(2);
      final separator = rest.indexOf(':');
      if (separator > 0) {
        final id = _safeSegment(rest.substring(0, separator));
        final name = rest.substring(separator + 1);
        return 'detail/$id/${_sha1Name(name)}';
      }
    } else if (key.startsWith('c3:') || key.startsWith('cs:')) {
      final square = key.startsWith('cs:');
      final id = _safeSegment(key.substring(3));
      return 'list/$id/${square ? 'square' : '3x4'}.$extension';
    } else if (key.startsWith('ph:')) {
      return 'avatar/${_sha1Name(key.substring(3))}';
    }
    return 'other/${_sha1Name(key)}';
  }

  String _sha1Name(String value) =>
      '${sha1.convert(utf8.encode(value)).toString()}.$extension';

  String _safeSegment(String value) {
    final normalized = value.replaceAll(RegExp(r'[^0-9A-Za-z_-]'), '_');
    return normalized.isEmpty ? 'unknown' : normalized;
  }

  Future<String?> _ensureRoot() {
    if (_resolved && _root != null) {
      return Future<String?>.value(_root);
    }
    final pending = _resolving;
    if (pending != null) {
      return pending;
    }
    if (_resolved &&
        DateTime.now().difference(_lastResolveAttempt) <
            const Duration(seconds: 1)) {
      return Future<String?>.value(_root);
    }
    _lastResolveAttempt = DateTime.now();
    return _resolving = _resolve();
  }

  Future<String?> _resolve() async {
    try {
      final override = _rootOverride;
      final FkCacheRootResult result;
      if (override != null) {
        result = await probeFkCacheRootCandidate(
          override,
          location: 'lib/fk_ext/images/fk_image_cache.dart:FkImageCache._resolve',
        );
      } else {
        // Images live in `<main cache root>/data`; the subdirectory probe and
        // the main root probe are both part of the single global resolution.
        result = await resolveFkCacheSubdirectory('data');
      }
      if (result.writable && result.root.isNotEmpty) {
        _root = result.root;
      } else {
        _root = null;
        debugPrient(
          'FkImageCache resolve failed (${result.location}): ${result.error}',
        );
        reportFkCacheRootFailure('图片缓存目录不可写，无法保存图片', fallback: result);
      }
      if (_root != null) {
        await _writeNoMedia(_root!);
        // Old builds stored every image as a flat <sha1>.jmc in the root.
        // Remove those so the cache is strictly "<group>/<id>/<file>" now.
        await _removeLegacyFlatFiles(_root!);
      }
    } catch (e, stack) {
      debugPrient('FkImageCache resolve failed: $e\n$stack');
      _root = null;
      FkCacheAlerts.instance.report(
        '图片缓存目录不可写，无法保存图片',
        path: _rootOverride ?? effectiveFkCacheRoot(),
        error: '$e',
        location: 'lib/fk_ext/images/fk_image_cache.dart:FkImageCache._resolve',
        stack: stack.toString(),
      );
    }
    _resolved = true;
    _resolving = null;
    debugPrient('FkImageCache root=$rootLabel');
    return _root;
  }
  Future<void> _writeNoMedia(String root) async {
    try {
      final marker = File('$root/.nomedia');
      if (!await marker.exists()) {
        await marker.writeAsString('', flush: true);
      }
    } catch (e) {
      debugPrient('FkImageCache .nomedia failed: $e');
    }
  }

  Future<void> _removeLegacyFlatFiles(String root) async {
    try {
      await for (final entity in Directory(root).list(followLinks: false)) {
        if (entity is File &&
            (entity.path.endsWith('.$extension') ||
                entity.path.endsWith('.part'))) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }
}
