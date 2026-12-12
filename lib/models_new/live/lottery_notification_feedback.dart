/// UI feedback only; delivery acceptance and receipts belong to the sender.
class LotteryNotificationFeedback {
  String? sendError;
  String? permissionError;
  String? preferenceError;
  int _sequence = 0;
  int _applied = 0;

  int beginSend() => ++_sequence;

  /// Only the latest started attempt may publish a result.
  /// The caller supplies its current owner/account/lifecycle validity.
  bool completeSend(int attempt, {required bool allowed, String? error}) {
    if (!allowed || attempt <= _applied || attempt != _sequence) return false;
    _applied = attempt;
    sendError = error;
    return true;
  }

  /// Reject pending results without changing the currently visible feedback.
  void invalidateSending() { _applied = ++_sequence; }

  void _clearSending() {
    invalidateSending();
    sendError = null;
  }

  void clearForAuthorization() {
    _clearSending();
    permissionError = null;
  }

  void clearForPreferences() {
    _clearSending();
    preferenceError = null;
  }
}
