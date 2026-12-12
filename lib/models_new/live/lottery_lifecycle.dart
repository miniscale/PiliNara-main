/// Shared cancellation policy for the assistant page and its pending work.
class LotteryPageLifecycle {
  bool _foreground = true;
  bool _disposed = false;
  int _actionGeneration = 0;
  int _refreshGeneration = 0;

  bool get foreground => _foreground && !_disposed;
  int get actionGeneration => _actionGeneration;
  int get refreshGeneration => _refreshGeneration;

  void setForeground(bool value) {
    if (_disposed) return;
    _foreground = value;
    if (!value) {
      _actionGeneration++;
      _refreshGeneration++;
    }
  }

  /// Changing monitoring invalidates reads without cancelling manual actions.
  void invalidateRefresh() {
    _refreshGeneration++;
  }

  bool allowsAction(int generation) =>
      foreground && generation == _actionGeneration;

  bool allowsRefresh(int generation) =>
      foreground && generation == _refreshGeneration;

  void dispose() {
    _disposed = true;
    _foreground = false;
    _actionGeneration++;
    _refreshGeneration++;
  }
}
