import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/basic/log.dart';

import '../db/fk_db.dart';
import '../db/fk_local_dao.dart';

/// Local snapshot of the download list so opening Downloads renders instantly
/// and stays usable when the backend is slow or offline.
class FkDownloadCache {
  FkDownloadCache();

  static final FkDownloadCache instance = FkDownloadCache();

  Future<List<DownloadAlbum>> read() async {
    try {
      await FkDb.instance.init();
      if (!FkDb.instance.isOpen) {
        return const [];
      }
      return FkLocalDao.instance.downloads();
    } catch (e) {
      debugPrient('FkDownloadCache read failed: $e');
      return const [];
    }
  }

  Future<void> write(List<DownloadAlbum> downloads) async {
    try {
      await FkDb.instance.init();
      if (!FkDb.instance.isOpen) {
        return;
      }
      FkLocalDao.instance.replaceDownloads(downloads);
    } catch (e) {
      debugPrient('FkDownloadCache write failed: $e');
    }
  }
}
