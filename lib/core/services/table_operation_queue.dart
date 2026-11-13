/// Process-wide per-table ordering. A failed operation is observable to its
/// caller and the flush barrier, but never poisons subsequent retry operations.
class TableOperationQueue {
  final _tails = <String, Future<void>>{};
  final _errors = <String, Object>{};
  final _epochs = <String, int>{};

  int epoch(String table) => _epochs[table] ?? 0;
  void invalidatePendingWrites(String table) =>
      _epochs[table] = epoch(table) + 1;

  Future<T> run<T>(String table, Future<T> Function() operation) {
    final previous = _tails[table] ?? Future<void>.value();
    final result = previous.then((_) => operation());
    final settled = result.then<void>(
      (_) {
        _errors.remove(table);
      },
      onError: (Object error, StackTrace stack) {
        _errors[table] = error;
      },
    );
    _tails[table] = settled;
    return result;
  }

  Future<void> flush(String table) async {
    // Include work queued while the previous operation was completing.
    while (true) {
      final tail = _tails[table];
      if (tail != null) await tail;
      if (identical(tail, _tails[table])) break;
    }
    final error = _errors[table];
    if (error != null) throw error;
  }
}
