import 'dart:collection';

/// Fixed-size account slots with an identity revision for every replacement.
/// A -> B -> A invalidates an old capture, even when A is the same instance.
class AccountSelection<T> extends ListBase<T> {
  AccountSelection(int length, T initial)
    : _values = List<T>.filled(length, initial),
      _revisions = List<int>.filled(length, 0);

  final List<T> _values;
  final List<int> _revisions;

  int revisionAt(int index) => _revisions[index];

  @override
  int get length => _values.length;

  @override
  set length(int value) => _values.length = value;

  @override
  T operator [](int index) => _values[index];

  @override
  void operator []=(int index, T value) {
    if (!identical(_values[index], value)) {
      _values[index] = value;
      _revisions[index]++;
    }
  }
}
