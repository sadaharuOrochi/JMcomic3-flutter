import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/log.dart';

import '../fk_cache_alerts.dart';
import '../list_cache/fk_list_disk.dart';

/// User-maintained tag list ("MY_TAG").
///
/// Shown before the real category tabs on the browse page; selecting one runs
/// a search for that tag. Stored as JSON next to the list cache so it survives
/// restarts and works offline.
class FkMyTags {
  FkMyTags({FkListDisk? disk}) : _disk = disk ?? FkListDisk();

  static final FkMyTags instance = FkMyTags();

  static const _fileName = 'my_tags.bin';

  final FkListDisk _disk;
  final List<String> _tags = [];

  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  bool _loaded = false;
  Future<void>? _loading;

  Future<void> init() {
    if (_loaded) {
      return Future<void>.value();
    }
    return _loading ??= _restore();
  }

  /// Whether the file has been read successfully at least once.
  bool get loaded => _loaded;

  List<String> get all => List.unmodifiable(_tags);

  bool contains(String tag) => _tags.contains(tag.trim());

  Future<void> add(String tag) async {
    final normalized = tag.trim();
    if (normalized.isEmpty) {
      return;
    }
    await init();
    if (_tags.contains(normalized)) {
      return;
    }
    _tags.add(normalized);
    _saveSoon();
    _bump();
  }

  Future<void> remove(String tag) async {
    await init();
    if (!_tags.remove(tag)) {
      return;
    }
    _saveSoon();
    _bump();
  }

  Future<void> rename(String from, String to) async {
    final target = to.trim();
    if (target.isEmpty) {
      return;
    }
    await init();
    final index = _tags.indexOf(from);
    if (index < 0 || _tags.contains(target)) {
      return;
    }
    _tags[index] = target;
    _saveSoon();
    _bump();
  }

  /// Drops the in-memory copy and re-reads from the cache root.
  Future<void> reload() async {
    _tags.clear();
    _loaded = false;
    _loading = null;
    _bump();
    await init();
  }

  Future<void> _restore() async {
    var fileExisted = false;
    try {
      final root = await _root();
      if (root == null) {
        _loading = null;
        return;
      }
      var file = File('$root/$_fileName');
      if (await file.exists()) {
        fileExisted = true;
      } else {
        final legacy = File('$root/my_tags.json');
        if (await legacy.exists()) {
          file = legacy;
          fileExisted = true;
        }
      }
      if (fileExisted) {
        try {
          final decoded = jsonDecode(await file.readAsString());
          if (decoded is List) {
            for (final item in decoded) {
              final tag = '$item'.trim();
              if (tag.isNotEmpty && !_tags.contains(tag)) {
                _tags.add(tag);
              }
            }
          } else {
            // Never overwrite a file we could not understand: keep it intact
            // and surface the problem instead of silently losing the tags.
            FkCacheAlerts.instance.report(
              '标签文件格式异常，已保留原文件',
              path: file.path,
              error: 'JSON 根节点为 ${decoded.runtimeType}，预期为 List',
              location: 'lib/fk_ext/local/fk_my_tags.dart:FkMyTags._restore',
            );
          }
        } catch (e, stack) {
          debugPrient('FkMyTags decode failed: $e\n$stack');
          FkCacheAlerts.instance.report(
            '标签文件读取失败，已保留原文件',
            path: file.path,
            error: '$e',
            location: 'lib/fk_ext/local/fk_my_tags.dart:FkMyTags._restore',
            stack: stack.toString(),
          );
        }
      }
    } catch (e) {
      debugPrient('FkMyTags restore failed: $e');
    }
    _loaded = true;
    _loading = null;
    _bump();
    if (!fileExisted) {
      // Create the file on first run so the storage location is verifiable.
      // An existing (possibly hand-recovered) file is never rewritten here.
      await _persist();
    }
  }

  Future<String?> _root() async {
    await _disk.ensureReady();
    return _disk.rootPath;
  }

  void _saveSoon() {
    // Tags are user-owned data: write immediately, never rely on a debounce
    // timer that a quick app restart could drop.
    unawaited(_persist());
  }

  Future<void> _persist() async {
    try {
      final root = await _root();
      if (root == null) {
        reportFkCacheStoreFailure(
          '标签保存失败：缓存目录不可写',
          location: 'lib/fk_ext/local/fk_my_tags.dart:FkMyTags._persist',
        );
        return;
      }
      await File('$root/$_fileName')
          .writeAsString(jsonEncode(_tags), flush: true);
    } catch (e, stack) {
      debugPrient('FkMyTags save failed: $e\n$stack');
      reportFkCacheStoreFailure(
        '标签保存失败：缓存目录不可写',
        location: 'lib/fk_ext/local/fk_my_tags.dart:FkMyTags._persist',
        error: e,
        stack: stack,
      );
    }
  }

  void _bump() {
    revision.value = revision.value + 1;
  }
}
