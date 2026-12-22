import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/log.dart';

import '../fk_cache_alerts.dart';
import '../list_cache/fk_list_disk.dart';

/// Permanently hidden comics.
///
/// The ids live in `<cache root>/block.bin`, one decimal id per line. Blocked
/// entries are filtered from browse/search lists, the local view log and the
/// per-comic detail cache. There is intentionally no in-app management screen.
class FkBlockList {
  FkBlockList({FkListDisk? disk}) : _disk = disk ?? FkListDisk();

  static final FkBlockList instance = FkBlockList();

  static const _fileName = 'block.bin';

  final FkListDisk _disk;
  final Set<int> _ids = <int>{};

  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  bool _loaded = false;
  Future<void>? _loading;

  bool get loaded => _loaded;

  Future<void> init() {
    if (_loaded) {
      return Future<void>.value();
    }
    return _loading ??= _restore();
  }

  bool contains(int id) => _ids.contains(id);

  /// Drops the in-memory copy and re-reads the file.
  Future<void> reload() async {
    _ids.clear();
    _loaded = false;
    _loading = null;
    _bump();
    await init();
  }

  Future<void> block(int id) async {
    if (id <= 0) {
      return;
    }
    await init();
    if (_ids.add(id)) {
      _bump();
      await _persist();
    }
  }

  Future<void> unblock(int id) async {
    await init();
    if (_ids.remove(id)) {
      _bump();
      await _persist();
    }
  }

  Future<void> _restore() async {
    try {
      final root = await _root();
      if (root == null) {
        _loading = null;
        return;
      }
      final file = File('$root/$_fileName');
      if (await file.exists()) {
        final lines = await file.readAsLines();
        for (final line in lines) {
          final id = int.tryParse(line.trim());
          if (id != null && id > 0) {
            _ids.add(id);
          }
        }
      }
    } catch (e) {
      debugPrient('FkBlockList restore failed: $e');
    }
    _loaded = true;
    _loading = null;
    _bump();
  }

  Future<String?> _root() async {
    await _disk.ensureReady();
    return _disk.rootPath;
  }

  Future<void> _persist() async {
    try {
      final root = await _root();
      if (root == null) {
        reportFkCacheStoreFailure(
          '屏蔽列表保存失败：缓存目录不可写',
          location: 'lib/fk_ext/local/fk_block_list.dart:FkBlockList._persist',
        );
        return;
      }
      final ids = _ids.toList()..sort();
      await File('$root/$_fileName')
          .writeAsString('${ids.join('\n')}\n', flush: true);
    } catch (e, stack) {
      debugPrient('FkBlockList save failed: $e\n$stack');
      reportFkCacheStoreFailure(
        '屏蔽列表保存失败：缓存目录不可写',
        location: 'lib/fk_ext/local/fk_block_list.dart:FkBlockList._persist',
        error: e,
        stack: stack,
      );
    }
  }

  void _bump() {
    revision.value = revision.value + 1;
  }
}
