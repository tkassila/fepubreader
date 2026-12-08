import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../util/reader_settings_service.dart';

/// Sisällysluettelon alkuun sijoitettava pienennettyjen sivulayoutien rullaava
/// 2-rivinen sivukontrolli (näyttää kerrallaan 6 sivua: 3 saraketta × 2 riviä)
/// sekä sen ylälaitaan sijoitettu vaakasuuntainen sivuslider vieritystä varten.
///
/// Vieritys ja ylälaidan slider liikuttavat vain pienennettyjen sivujen listaa —
/// kirjan varsinainen sivu vaihtuu vasta käyttäjän klikatessa yhtä sivulayoutia.
class TocPageThumbnailStrip extends StatefulWidget {
  final int totalPages;
  final int currentPage;
  final Color accentColor;
  final ValueChanged<int> onPageSelected;
  final Widget Function(BuildContext context, int pageNumber, bool isCurrent) pagePreviewBuilder;

  const TocPageThumbnailStrip({
    super.key,
    required this.totalPages,
    required this.currentPage,
    required this.onPageSelected,
    required this.pagePreviewBuilder,
    this.accentColor = Colors.green,
  });

  static const int visibleColumns = 3;
  static const int rowCount = 2;
  static const double horizontalPadding = 8.0;
  static const double columnSpacing = 6.0;
  static const double rowSpacing = 6.0;

  /// Palauttaa sarakkeen indeksin (0-pohjainen) 2-rivisessä pystysarakkeittain täyttyvässä ruudukossa.
  static int sarakeIndeksiSivulle(int pageNumber) {
    final safePage = pageNumber < 1 ? 1 : pageNumber;
    return (safePage - 1) ~/ rowCount;
  }

  /// Palauttaa kokonaissarakkeiden määrän annetulle sivumäärälle.
  static int sarakkeitaYhteensa(int totalPages) {
    if (totalPages <= 0) return 0;
    return (totalPages + rowCount - 1) ~/ rowCount;
  }

  /// Laskee yhden sivulayout-ruudun leveyden niin, että näkymään mahtuu kerrallaan
  /// tasan 3 saraketta × 2 riviä = 6 pienennettyä sivulayoutia.
  static double laskeRuudunLeveys(double viewportWidth) {
    final double usable =
        viewportWidth - (horizontalPadding * 2) - (columnSpacing * (visibleColumns - 1));
    return (usable / visibleColumns).clamp(64.0, 220.0);
  }

  /// Laskee vaakasuuntaisen scroll-offsetin, jolla [targetPage]-sivun sisältävä sarake
  /// asettuu täsmälleen 6 sivun näkymän keskimmäiseksi sarakkeeksi.
  static double laskeKeskitysOffset({
    required int targetPage,
    required int totalPages,
    required double viewportWidth,
    required double tileWidth,
    required double maxScrollExtent,
  }) {
    if (totalPages <= 0 || maxScrollExtent <= 0) return 0.0;
    final int safePage = targetPage.clamp(1, totalPages);
    final int col = sarakeIndeksiSivulle(safePage);
    final double columnExtent = tileWidth + columnSpacing;
    final double colCenterX = horizontalPadding + (col * columnExtent) + (tileWidth / 2.0);
    final double rawOffset = colCenterX - (viewportWidth / 2.0);
    return rawOffset.clamp(0.0, maxScrollExtent);
  }

  /// Laskee nykyisestä vaakasuuntaisesta scroll-offsetista keskimmäisenä näkyvän sivunumeron
  /// ylälaidan slideria varten.
  static int laskeKeskisivuOffsetista({
    required double scrollOffset,
    required double maxScrollExtent,
    required double viewportWidth,
    required double tileWidth,
    required int totalPages,
    int? preferredPageInColumn,
  }) {
    if (totalPages <= 1) return 1;
    if (maxScrollExtent <= 0) {
      return (preferredPageInColumn ?? 1).clamp(1, totalPages);
    }
    if (scrollOffset <= 1.0) return 1;
    if (scrollOffset >= maxScrollExtent - 1.0) return totalPages;

    final int totalCols = sarakkeitaYhteensa(totalPages);
    final double columnExtent = tileWidth + columnSpacing;
    final double centerX = scrollOffset + (viewportWidth / 2.0);
    final int centerCol = ((centerX - horizontalPadding - (tileWidth / 2.0)) / columnExtent)
        .round()
        .clamp(0, math.max(0, totalCols - 1));

    if (preferredPageInColumn != null &&
        preferredPageInColumn >= 1 &&
        preferredPageInColumn <= totalPages &&
        sarakeIndeksiSivulle(preferredPageInColumn) == centerCol) {
      return preferredPageInColumn;
    }
    return ((centerCol * rowCount) + 1).clamp(1, totalPages);
  }

  /// Tiivistää EPUB-luvun HTML-sisällön kevyeksi esikatselutekstiksi pienennettyä sivulayoutia varten.
  static String tiivistaHtmlEsikatseluksi(String? html, {int maxChars = 260}) {
    if (html == null || html.isEmpty) return '';
    String cleaned = html
        .replaceAll(RegExp(r'<head[^>]*>[\s\S]*?</head>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<style[^>]*>[\s\S]*?</style>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<script[^>]*>[\s\S]*?</script>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<(br|p|div|li|h[1-6]|tr)[^>]*>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll(RegExp(r'[ \t]+'), ' ')
        .replaceAll(RegExp(r'\n\s*\n+'), '\n')
        .trim();
    if (cleaned.length > maxChars) {
      cleaned = '${cleaned.substring(0, maxChars).trimRight()}…';
    }
    return cleaned;
  }

  @override
  State<TocPageThumbnailStrip> createState() => _TocPageThumbnailStripState();
}

class _TocPageThumbnailStripState extends State<TocPageThumbnailStrip> {
  final ScrollController _scrollController = ScrollController();
  late int _sliderPage;
  bool _isDraggingSlider = false;
  bool _isProgrammaticScroll = false;
  bool _initialCentered = false;
  double _lastViewportWidth = 0.0;
  double _lastTileWidth = 0.0;

  @override
  void initState() {
    super.initState();
    _sliderPage = _clampPage(widget.currentPage);
  }

  @override
  void didUpdateWidget(covariant TocPageThumbnailStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentPage != widget.currentPage ||
        oldWidget.totalPages != widget.totalPages) {
      final target = _clampPage(widget.currentPage);
      _sliderPage = target;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _keskitaSivulle(target, animate: true);
      });
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  int _clampPage(int page) {
    if (widget.totalPages <= 0) return 1;
    return page.clamp(1, widget.totalPages);
  }

  void _keskitaSivulle(int pageNumber, {required bool animate}) {
    if (!_scrollController.hasClients || _lastViewportWidth <= 0 || _lastTileWidth <= 0) {
      return;
    }
    final maxExtent = _scrollController.position.maxScrollExtent;
    final targetOffset = TocPageThumbnailStrip.laskeKeskitysOffset(
      targetPage: pageNumber,
      totalPages: widget.totalPages,
      viewportWidth: _lastViewportWidth,
      tileWidth: _lastTileWidth,
      maxScrollExtent: maxExtent,
    );

    if ((_scrollController.offset - targetOffset).abs() < 0.5) return;

    _isProgrammaticScroll = true;
    if (animate) {
      _scrollController
          .animateTo(
            targetOffset,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
          )
          .whenComplete(() {
        _isProgrammaticScroll = false;
      });
    } else {
      _scrollController.jumpTo(targetOffset);
      _isProgrammaticScroll = false;
    }
  }

  bool _onGridScroll(ScrollNotification notification) {
    if (_isDraggingSlider || _isProgrammaticScroll || !_scrollController.hasClients) {
      return false;
    }
    if (notification is ScrollUpdateNotification || notification is ScrollEndNotification) {
      final pos = _scrollController.position;
      final newPage = TocPageThumbnailStrip.laskeKeskisivuOffsetista(
        scrollOffset: pos.pixels,
        maxScrollExtent: pos.maxScrollExtent,
        viewportWidth: _lastViewportWidth,
        tileWidth: _lastTileWidth,
        totalPages: widget.totalPages,
        preferredPageInColumn: widget.currentPage,
      );
      if (newPage != _sliderPage && mounted) {
        setState(() {
          _sliderPage = newPage;
        });
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.totalPages <= 0) {
      return const SizedBox.shrink();
    }

    final double screenHeight = MediaQuery.of(context).size.height;
    final double tileHeight = (screenHeight * 0.135).clamp(76.0, 112.0);
    final double gridHeight =
        (tileHeight * TocPageThumbnailStrip.rowCount) + TocPageThumbnailStrip.rowSpacing + 8.0;
    final bool canSlide = widget.totalPages > 1;
    final int safeSliderPage = _clampPage(_sliderPage);

    return Container(
      margin: const EdgeInsets.fromLTRB(10, 2, 10, 6),
      decoration: BoxDecoration(
        color: Colors.grey.shade100,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 2) Vaakasuuntainen sivuslider sivulayoutin ylälaidassa vieritystä varten
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 8, 0),
            child: Row(
              children: [
                Icon(Icons.view_module, size: 15, color: widget.accentColor),
                const SizedBox(width: 5),
                Text(
                  'Sivu $safeSliderPage / ${widget.totalPages}',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: Colors.blueGrey.shade800,
                  ),
                ),
                const Spacer(),
                InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () {
                    final target = _clampPage(widget.currentPage);
                    setState(() => _sliderPage = target);
                    _keskitaSivulle(target, animate: true);
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: widget.accentColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: widget.accentColor.withValues(alpha: 0.4)),
                    ),
                    child: Text(
                      'Nykyinen: ${widget.currentPage}',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                        color: widget.accentColor,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 30,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3.0,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7.5),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 14.0),
                tickMarkShape: SliderTickMarkShape.noTickMark,
                activeTrackColor: widget.accentColor,
                thumbColor: widget.accentColor,
                inactiveTrackColor: Colors.grey.shade300,
              ),
              child: Slider(
                key: const Key('toc_thumbnail_slider'),
                min: 1.0,
                max: canSlide ? widget.totalPages.toDouble() : 2.0,
                value: canSlide ? safeSliderPage.toDouble() : 1.0,
                divisions: (canSlide && widget.totalPages <= 300) ? (widget.totalPages - 1) : null,
                label: 'Sivu $safeSliderPage',
                onChangeStart: canSlide
                    ? (_) {
                        _isDraggingSlider = true;
                      }
                    : null,
                onChanged: canSlide
                    ? (double value) {
                        final int target = value.round().clamp(1, widget.totalPages);
                        if (target != _sliderPage) {
                          setState(() => _sliderPage = target);
                        }
                        _keskitaSivulle(target, animate: false);
                      }
                    : null,
                onChangeEnd: canSlide
                    ? (_) {
                        _isDraggingSlider = false;
                      }
                    : null,
              ),
            ),
          ),
          // 1) 6 sivun pienennetyt sivulayoutit jaettuna 2 riviin vaakasuunnassa rullaavassa kontrollissa
          SizedBox(
            height: gridHeight,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final double viewportWidth = constraints.maxWidth;
                final double tileWidth = TocPageThumbnailStrip.laskeRuudunLeveys(viewportWidth);
                final bool widthChanged = (_lastViewportWidth - viewportWidth).abs() > 1.0;
                _lastViewportWidth = viewportWidth;
                _lastTileWidth = tileWidth;

                if (!_initialCentered || widthChanged) {
                  _initialCentered = true;
                  final int targetToCenter = widthChanged ? safeSliderPage : _clampPage(widget.currentPage);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (!mounted) return;
                    _keskitaSivulle(targetToCenter, animate: false);
                  });
                }

                return NotificationListener<ScrollNotification>(
                  onNotification: _onGridScroll,
                  child: GridView.builder(
                    key: const Key('toc_thumbnail_grid'),
                    controller: _scrollController,
                    scrollDirection: Axis.horizontal,
                    physics: const ClampingScrollPhysics(),
                    padding: const EdgeInsets.symmetric(
                      horizontal: TocPageThumbnailStrip.horizontalPadding,
                      vertical: 4.0,
                    ),
                    cacheExtent: tileWidth * 2,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: TocPageThumbnailStrip.rowCount,
                      mainAxisSpacing: TocPageThumbnailStrip.columnSpacing,
                      crossAxisSpacing: TocPageThumbnailStrip.rowSpacing,
                      mainAxisExtent: tileWidth,
                    ),
                    itemCount: widget.totalPages,
                    itemBuilder: (context, index) {
                      final int pageNumber = index + 1;
                      final bool isCurrent = pageNumber == widget.currentPage;
                      return _MiniPageTile(
                        key: ValueKey<String>('toc_thumb_page_$pageNumber'),
                        pageNumber: pageNumber,
                        isCurrent: isCurrent,
                        accentColor: widget.accentColor,
                        onTap: () => widget.onPageSelected(pageNumber),
                        child: widget.pagePreviewBuilder(context, pageNumber, isCurrent),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniPageTile extends StatelessWidget {
  final int pageNumber;
  final bool isCurrent;
  final Color accentColor;
  final VoidCallback onTap;
  final Widget child;

  const _MiniPageTile({
    super.key,
    required this.pageNumber,
    required this.isCurrent,
    required this.accentColor,
    required this.onTap,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isCurrent ? accentColor : Colors.grey.shade300,
              width: isCurrent ? 2.2 : 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: isCurrent
                    ? accentColor.withValues(alpha: 0.24)
                    : Colors.black.withValues(alpha: 0.08),
                blurRadius: isCurrent ? 5 : 2,
                offset: const Offset(0, 1),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(6.5),
            child: Stack(
              fit: StackFit.expand,
              children: [
                child,
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                    color: isCurrent
                        ? accentColor.withValues(alpha: 0.90)
                        : Colors.black.withValues(alpha: 0.62),
                    child: Text(
                      isCurrent ? 'S. $pageNumber • Nyt' : 'S. $pageNumber',
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 9.5,
                        fontWeight: FontWeight.bold,
                        height: 1.1,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Kevyt pienennetty sivulayout-esikatselu EPUB-kappaleelle (kunnioittaa aktiivista lukuteemaa).
class TocEpubMiniPagePreview extends StatelessWidget {
  final String title;
  final String previewText;
  final bool hasImage;
  final ReaderAppearanceSettings appearance;

  const TocEpubMiniPagePreview({
    super.key,
    required this.title,
    required this.previewText,
    required this.hasImage,
    required this.appearance,
  });

  @override
  Widget build(BuildContext context) {
    final bg = appearance.themeMode.backgroundColor;
    final fg = appearance.themeMode.textColor;

    return Container(
      color: bg,
      padding: const EdgeInsets.fromLTRB(5, 4, 5, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 7.5,
                    fontWeight: FontWeight.bold,
                    color: fg,
                    height: 1.15,
                  ),
                ),
              ),
              if (hasImage)
                Icon(
                  Icons.image_outlined,
                  size: 9,
                  color: fg.withValues(alpha: 0.55),
                ),
            ],
          ),
          Divider(
            height: 4,
            thickness: 0.5,
            color: fg.withValues(alpha: 0.2),
          ),
          Expanded(
            child: previewText.isNotEmpty
                ? Text(
                    previewText,
                    maxLines: 8,
                    overflow: TextOverflow.fade,
                    style: TextStyle(
                      fontSize: 6.2,
                      height: 1.25,
                      color: fg.withValues(alpha: 0.82),
                    ),
                  )
                : Center(
                    child: Icon(
                      hasImage ? Icons.photo_outlined : Icons.article_outlined,
                      size: 20,
                      color: fg.withValues(alpha: 0.35),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
