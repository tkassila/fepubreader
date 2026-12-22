/// A single origin entry in the page-jump return history (up to 10 per view).
class JumpOriginEntry {
  final int pageNumber;
  final double scrollOffsetRatio;
  final String reason;
  final DateTime timestamp;

  const JumpOriginEntry({
    required this.pageNumber,
    this.scrollOffsetRatio = 0.0,
    this.reason = '',
    required this.timestamp,
  });
}

/// Stores up to [maxEntries] (default 10) recent jump origins for one
/// reading view (independently for top view 1 or bottom view 2).
class JumpHistoryManager {
  final int maxEntries;
  final List<JumpOriginEntry> _entries = [];

  JumpHistoryManager({this.maxEntries = 10});

  List<JumpOriginEntry> get entries => List.unmodifiable(_entries);
  bool get isEmpty => _entries.isEmpty;
  bool get isNotEmpty => _entries.isNotEmpty;
  int get length => _entries.length;

  /// Prepends a new origin entry before a page jump.
  /// Avoids duplicating consecutive entries on the same page and trims the list to [maxEntries].
  void addOrigin({
    required int pageNumber,
    double scrollOffsetRatio = 0.0,
    String reason = '',
    DateTime? timestamp,
  }) {
    if (pageNumber < 1) return;
    final clampedRatio = scrollOffsetRatio.clamp(0.0, 1.0);
    if (_entries.isNotEmpty &&
        _entries.first.pageNumber == pageNumber &&
        (_entries.first.scrollOffsetRatio - clampedRatio).abs() < 0.05) {
      return;
    }

    _entries.insert(
      0,
      JumpOriginEntry(
        pageNumber: pageNumber,
        scrollOffsetRatio: clampedRatio,
        reason: reason,
        timestamp: timestamp ?? DateTime.now(),
      ),
    );
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
  }

  void clear() {
    _entries.clear();
  }
}
