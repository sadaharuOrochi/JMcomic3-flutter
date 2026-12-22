import 'dart:io';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:jmcomic3/fk_ext/images/fk_image_cache.dart';

import 'methods.dart';
import 'log.dart';
import 'reader_image_queue.dart';
import 'reader_image_session.dart';

const _pageImagePathCacheLimit = 800;
const _pageImageTrueSizeCacheLimit = 800;
const _coverPathCacheLimit = 400;
const _photoPathCacheLimit = 400;

String? normalizeLocalImagePath(String? value) {
  final trimmed = value?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

final Map<int, Future<String>> _jm3x4CoverPathFutureCache = {};
final Map<int, Future<String>> _jmSquareCoverPathFutureCache = {};
final Map<String, Future<String>> _photoPathFutureCache = {};
typedef _PageImageKey = ({int id, String name, String? path, int? session});

final Map<_PageImageKey, Future<String>> _pageImagePathFutureCache = {};
final Map<_PageImageKey, Future<Size>> _pageImageTrueSizeFutureCache = {};
var _readerImageQueue = ReaderImageQueue();

/// A widget test that ends with a gated page request leaves that operation
/// pending forever, which would permanently occupy a slot of the process-wide
/// queue and starve every later test.
@visibleForTesting
void resetReaderImageQueueForTest() {
  _readerImageQueue = ReaderImageQueue();
}

_PageImageKey _pageImageCacheKey(
  int id,
  String imageName, {
  String? path,
  ReaderImageSession? readerSession,
}) => (
  id: id,
  name: imageName,
  path: normalizeLocalImagePath(path),
  session: readerSession?.cacheIdentity,
);

T _putCacheWithLimit<K, T>(Map<K, T> cache, K key, T value, int limit) {
  if (!cache.containsKey(key) && cache.length >= limit) {
    cache.remove(cache.keys.first);
  }
  cache[key] = value;
  return value;
}

Future<String> _cachePathFuture<K>({
  required Map<K, Future<String>> cache,
  required K key,
  required Future<String> Function() loader,
  required int limit,
}) {
  final cached = cache[key];
  if (cached != null) {
    return cached;
  }
  Future<String>? currentFuture;
  currentFuture = Future<String>.sync(loader)
      .then((path) async {
        final normalized = path.trim();
        if (normalized.isEmpty) {
          throw StateError("empty image path");
        }
        return _validateImagePath(normalized, 'image file unavailable');
      })
      .catchError((Object error, StackTrace stackTrace) {
        // A forced refresh may have replaced this Future while the old request
        // was still in flight. Only evict when the cache still points at the
        // failing Future; otherwise an old failure could remove the new value.
        if (identical(cache[key], currentFuture)) {
          cache.remove(key);
        }
        Error.throwWithStackTrace(error, stackTrace);
      });
  return _putCacheWithLimit(cache, key, currentFuture, limit);
}

Future<String> cachedJm3x4CoverPath(int comicId, {bool forceRefresh = false}) {
  if (forceRefresh) {
    _jm3x4CoverPathFutureCache.remove(comicId);
  }
  return _cachePathFuture(
    cache: _jm3x4CoverPathFutureCache,
    key: comicId,
    loader: () async {
      final key = FkImageCache.cover3x4Key(comicId);
      if (!forceRefresh) {
        final hit = await FkImageCache.instance.lookup(key);
        if (hit != null) return hit;
      }
      final path = await methods.jm3x4Cover(
        comicId,
        forceRefresh: forceRefresh,
      );
      return _storeAndConsume(key, path);
    },
    limit: _coverPathCacheLimit,
  );
}

Future<String> cachedJmSquareCoverPath(
  int comicId, {
  bool forceRefresh = false,
}) {
  if (forceRefresh) {
    _jmSquareCoverPathFutureCache.remove(comicId);
  }
  return _cachePathFuture(
    cache: _jmSquareCoverPathFutureCache,
    key: comicId,
    loader: () async {
      final key = FkImageCache.coverSquareKey(comicId);
      if (!forceRefresh) {
        final hit = await FkImageCache.instance.lookup(key);
        if (hit != null) return hit;
      }
      final path = await methods.jmSquareCover(
        comicId,
        forceRefresh: forceRefresh,
      );
      return _storeAndConsume(key, path);
    },
    limit: _coverPathCacheLimit,
  );
}

Future<String> cachedPhotoPath(String photoName, {bool forceRefresh = false}) {
  if (forceRefresh) {
    _photoPathFutureCache.remove(photoName);
  }
  return _cachePathFuture(
    cache: _photoPathFutureCache,
    key: photoName,
    loader: () async {
      final key = FkImageCache.photoKey(photoName);
      if (!forceRefresh) {
        final hit = await FkImageCache.instance.lookup(key);
        if (hit != null) return hit;
      }
      final path = await methods.jmPhotoImage(photoName);
      return _storeAndConsume(key, path);
    },
    limit: _photoPathCacheLimit,
  );
}

/// Copies [sourcePath] into cache A and deletes the backend temp original, so
/// covers/avatars are kept in a single copy inside the cache.
Future<String> _storeAndConsume(String key, String sourcePath) async {
  if (FkImageCache.instance.isCachePath(sourcePath)) {
    return sourcePath;
  }
  final cachedPath = await FkImageCache.instance.storeFromPath(
    key,
    sourcePath,
  );
  if (cachedPath == null || cachedPath.isEmpty) {
    return sourcePath;
  }
  try {
    final source = File(sourcePath);
    if (await source.exists() &&
        !FkImageCache.instance.isCachePath(sourcePath)) {
      await source.delete();
    }
  } catch (e) {
    debugPrient('image source cleanup failed [$key]: $e');
  }
  return cachedPath;
}

/// Resolve online and offline pages through one local-only contract. The
/// returned path always refers to canonical bytes, before Flutter decoding.
Future<String> resolvePageImagePath(
  int id,
  String imageName, {
  String? localPath,
  bool localOnly = false,
  bool forceRefresh = false,
  ReaderImageSession? readerSession,
}) async {
  final supplied = normalizeLocalImagePath(localPath);
  if (supplied != null)
    return _validateImagePath(supplied, 'local image unavailable');
  if (localOnly) throw StateError('local image unavailable');
  return _cachedPageImagePath(
    id,
    imageName,
    forceRefresh: forceRefresh,
    readerSession: readerSession,
  );
}

Future<String> _cachedPageImagePath(
  int id,
  String imageName, {
  bool forceRefresh = false,
  ReaderImageSession? readerSession,
}) {
  final key = _pageImageCacheKey(id, imageName, readerSession: readerSession);
  if (forceRefresh) {
    _pageImagePathFutureCache.remove(key);
  }
  return _cachePathFuture(
    cache: _pageImagePathFutureCache,
    key: key,
    loader: () async {
      // Public cache A first: a hit never touches the backend (and works
      // offline). Pages are stored here by PageImageProvider when decoded.
      final cacheKey = FkImageCache.pageKey(id, imageName);
      if (!forceRefresh) {
        final hit = await FkImageCache.instance.lookup(cacheKey);
        if (hit != null) return hit;
      }
      return _readerImageQueue.run(() {
        Future<String> request() async => methods.jmPageImage(
          id,
          imageName,
          readerSession: readerSession == null
              ? null
              : await readerSession.token,
        );
        // A reader can close while this work waits behind the four active slots.
        // Check its lifetime when the operation starts, not only when enqueued.
        return readerSession?.run(request) ?? request();
      });
    },
    limit: _pageImagePathCacheLimit,
  );
}

/// Points the cached path lookup for [id]/[imageName] at [path] so later
/// resolves use the cache-A file instead of a deleted backend temp file.
void rememberPageImageCachePath(
  int id,
  String imageName,
  String path, {
  ReaderImageSession? readerSession,
}) {
  final normalized = path.trim();
  if (normalized.isEmpty) {
    return;
  }
  final key = _pageImageCacheKey(id, imageName, readerSession: readerSession);
  _pageImagePathFutureCache[key] = Future<String>.value(normalized);
}

Future<Size> cachedPageImageTrueSize(
  int id,
  String imageName,
  String path, {
  bool forceRefresh = false,
  ReaderImageSession? readerSession,
}) async {
  final key = _pageImageCacheKey(
    id,
    imageName,
    path: path,
    readerSession: readerSession,
  );
  if (forceRefresh) {
    _pageImageTrueSizeFutureCache.remove(key);
  }
  final cached = _pageImageTrueSizeFutureCache[key];
  if (cached != null) {
    return cached;
  }
  Future<Size>? currentFuture;
  currentFuture = Future<ImageSize>.sync(() => methods.imageSize(path))
      .then((imageSize) {
        if (imageSize.w <= 0 || imageSize.h <= 0) {
          // A successful bridge response with zero/negative dimensions is still a
          // malformed image contract. Do not let it poison the true-size cache or
          // make a list reader construct a zero-sized page.
          throw const FormatException('invalid image dimensions');
        }
        return Size(imageSize.w.toDouble(), imageSize.h.toDouble());
      })
      .catchError((Object error, StackTrace stackTrace) {
        if (identical(_pageImageTrueSizeFutureCache[key], currentFuture)) {
          _pageImageTrueSizeFutureCache.remove(key);
        }
        Error.throwWithStackTrace(error, stackTrace);
      });
  // 阅读器同一页可能被预加载、当前页和双页模式同时请求尺寸；缓存 Future 可以合并并发桥接调用。
  return _putCacheWithLimit(
    _pageImageTrueSizeFutureCache,
    key,
    currentFuture,
    _pageImageTrueSizeCacheLimit,
  );
}

/// Drop path/size lookups without modifying canonical image files on disk.
void evictPageImageFileCaches(int id, String imageName) {
  _pageImagePathFutureCache.removeWhere(
    (key, _) => key.id == id && key.name == imageName,
  );
  // True-size entries include the resolved canonical path. Evict all variants
  // for this logical page so a migrated/offline file cannot reuse stale
  // dimensions from the previous path.
  _pageImageTrueSizeFutureCache.removeWhere(
    (key, _) => key.id == id && key.name == imageName,
  );
}

/// Release only the pages touched by this reader, scanning each cache once.
/// Online readers keep distinct session identities even for downloaded files.
void evictReaderPageImageFileCaches(
  int id,
  Set<({String name, String? path})> pages, {
  ReaderImageSession? readerSession,
}) {
  final session = readerSession?.cacheIdentity;
  final names = {for (final page in pages) page.name};
  bool owned(_PageImageKey key) =>
      key.id == id &&
      key.session == session &&
      (session != null
          ? names.contains(key.name)
          : pages.contains((name: key.name, path: key.path)));
  // Offline readers supply their paths directly and do not own legacy lookups.
  if (session != null) {
    _pageImagePathFutureCache.removeWhere((key, _) => owned(key));
  }
  _pageImageTrueSizeFutureCache.removeWhere((key, _) => owned(key));
}

Future<String> _validateImagePath(
  String path,
  String unavailableMessage,
) async {
  final file = File(path);
  try {
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file || stat.size <= 0) {
      throw const FileSystemException('image file unavailable');
    }
  } catch (_) {
    // Preserve the local/online classification without exposing file paths.
    throw StateError(unavailableMessage);
  }
  return path;
}

/// Forget path/dimension results after persistent disk-cache cleanup.
void clearImageFileCaches() {
  _jm3x4CoverPathFutureCache.clear();
  _jmSquareCoverPathFutureCache.clear();
  _photoPathFutureCache.clear();
  _pageImagePathFutureCache.clear();
  _pageImageTrueSizeFutureCache.clear();
}
