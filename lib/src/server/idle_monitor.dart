import 'dart:async';

/// Tracks request/view activity and invokes [onIdle] once the server remains
/// idle for [timeout] with zero active views and zero in-flight requests.
final class IdleMonitor {
  IdleMonitor({required this.timeout, required this.onIdle}) {
    _reschedule();
  }

  /// Idle duration before shutting down. Pass `null` or `Duration.zero` to
  /// disable automatic idle shutdown.
  final Duration? timeout;

  /// Callback invoked once when the idle timer expires.
  final FutureOr<void> Function() onIdle;

  Timer? _timer;
  int _inFlightRequests = 0;
  int _activeViews = 0;
  bool _hasActiveEditor = false;
  bool _disposed = false;

  /// Number of currently executing RPC/MCP requests.
  int get inFlightRequests => _inFlightRequests;

  /// Number of open PetitParser Webviews reported by the IDE client.
  int get activeViews => _activeViews;

  /// Whether the IDE client reports an active PetitParser `.dart` editor.
  bool get hasActiveEditor => _hasActiveEditor;

  /// Whether the idle countdown is currently armed.
  bool get isTimerArmed => _timer?.isActive ?? false;

  /// Resets the idle countdown (called on every incoming message).
  void touch() {
    if (_disposed) return;
    _reschedule();
  }

  /// Marks the start of an in-flight request (pauses idle shutdown).
  void beginRequest() {
    if (_disposed) return;
    _inFlightRequests++;
    _reschedule();
  }

  /// Marks the completion of an in-flight request (re-arms idle timer if quiet).
  void endRequest() {
    if (_disposed) return;
    if (_inFlightRequests > 0) _inFlightRequests--;
    _reschedule();
  }

  /// Updates the IDE client's active view/editor counts (from
  /// `petitparser/setActiveClientState`).
  void setClientState({int? activeViews, bool? hasActiveEditor}) {
    if (_disposed) return;
    if (activeViews != null) {
      _activeViews = activeViews < 0 ? 0 : activeViews;
    }
    if (hasActiveEditor != null) {
      _hasActiveEditor = hasActiveEditor;
    }
    _reschedule();
  }

  /// Cancels any pending timer permanently.
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
  }

  void _reschedule() {
    _timer?.cancel();
    _timer = null;
    if (_disposed) return;
    final duration = timeout;
    if (duration == null || duration <= Duration.zero) return;
    if (_inFlightRequests > 0 || _activeViews > 0 || _hasActiveEditor) {
      return;
    }
    _timer = Timer(duration, () {
      if (_disposed) return;
      _disposed = true;
      onIdle();
    });
  }
}
