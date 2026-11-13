/// Blocks re-entry synchronously, including the preparation before a dialog.
/// A failure/cancel always releases the action so the operator can retry.
class SingleFlightAction {
  SingleFlightAction({this.onChanged});
  final void Function()? onChanged;
  bool _busy = false;
  bool get busy => _busy;

  Future<void> run(Future<void> Function() action) async {
    if (_busy) return;
    _busy = true;
    onChanged?.call();
    try {
      await action();
    } finally {
      _busy = false;
      onChanged?.call();
    }
  }
}
