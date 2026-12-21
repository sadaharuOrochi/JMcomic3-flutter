/// Tracks foreground page/detail image downloads.
///
/// The idle backfill may only run while no page or detail image is being
/// fetched. Cover downloads are intentionally excluded: the backfill drives
/// those itself through [FkListCache]'s cover queue.
class FkImageActivity {
  FkImageActivity._();

  static final FkImageActivity instance = FkImageActivity._();

  int _foreground = 0;

  bool get busy => _foreground > 0;

  int get foreground => _foreground;

  void begin() {
    _foreground++;
  }

  void end() {
    if (_foreground > 0) {
      _foreground--;
    }
  }
}
