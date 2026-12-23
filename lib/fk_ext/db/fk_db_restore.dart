import 'fk_db_backup.dart';

/// Thin facade for the manual restore flow used by the settings UI.
class FkDbRestore {
  FkDbRestore._();

  static final FkDbRestore instance = FkDbRestore._();

  FkDbBackup get _backup => FkDbBackup.instance;

  List<FkDbBackupEntry> listBackups() => _backup.listBackups();

  bool verifyBackup(String path) => _backup.verifyBackup(path);

  Future<bool> restore(String path) => _backup.restoreBackup(path);
}
