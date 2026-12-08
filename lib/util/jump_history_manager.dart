/// Yksittäinen lähtökohta sivuhyppyjen paluuhistoriassa (enintään 10 per näkymä).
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

/// Säilyttää enintään [maxEntries] (oletus 10) viimeisintä lähtökohtaa yhdelle
/// lukunäkymälle (ylänäkymä 1 tai alanäkymä 2 itsenäisesti).
class JumpHistoryManager {
  final int maxEntries;
  final List<JumpOriginEntry> _entries = [];

  JumpHistoryManager({this.maxEntries = 10});

  List<JumpOriginEntry> get entries => List.unmodifiable(_entries);
  bool get isEmpty => _entries.isEmpty;
  bool get isNotEmpty => _entries.isNotEmpty;
  int get length => _entries.length;

  /// Tallentaa uuden lähtökohdan listan alkuun ennen sivuhyppyä.
  /// Välttää saman peräkkäisen sivun monistumisen ja rajaa listan [maxEntries]:iin.
  void lisaaLahtokohta({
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

  void tyhjenna() {
    _entries.clear();
  }
}
