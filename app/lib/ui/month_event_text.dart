import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/medication_metadata.dart';
import '../core/calendar.dart';
import 'presentation.dart';

typedef MonthChipStyle = ({
  double width,
  double scale,
  TextStyle title,
  TextStyle marker,
  TextDirection direction,
  TextScaler scaler,
  Locale? locale,
});

class MonthChipMeasurements {
  MonthChipMeasurements(this.style)
    : _painter = TextPainter(
        textDirection: style.direction,
        textScaler: style.scaler,
        locale: style.locale,
        maxLines: 1,
      );

  static const padding = 3.0;
  static const compactWidth = 72.0;

  static MonthChipStyle styleOf(BuildContext context, double width) {
    final scale = scaledExtent(context, 1);
    final compact = width - 2 * padding < scale * compactWidth;
    final title = controlText(
      context,
      compact ? 12 : 13,
      FontWeight.w600,
    )!.copyWith(height: 1.12);
    return (
      width: width,
      scale: scale,
      title: title,
      marker: title.merge(CalendarMarker.textStyle(7)),
      direction: Directionality.of(context),
      scaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
    );
  }

  final MonthChipStyle style;
  final TextPainter _painter;
  final _titles = <(String, double), _WrappedTitle>{};
  final _leadingWidths = <(String, TextStyle), double>{};

  double get _width => style.width - 2 * padding;
  bool get _compact => _width < style.scale * compactWidth;
  late final TextStyle _timeStyle = style.title.copyWith(
    fontWeight: FontWeight.w500,
    color: secondaryInk,
  );

  late final double lineHeight = _lineHeight(style.title).ceilToDouble();
  late final double firstLineHeight = math
      .max(
        lineHeight,
        _lineHeight(style.marker) + CalendarMarker.verticalInsets,
      )
      .ceilToDouble();
  late final double laneHeight = firstLineHeight + style.scale * 6;

  double _lineHeight(TextStyle style) {
    _painter.text = TextSpan(style: style);
    return _painter.preferredLineHeight;
  }

  double _measureWidth(String text, TextStyle style) {
    _painter.text = TextSpan(text: text, style: style);
    _painter.layout();
    return _painter.width;
  }

  double _leadingWidth(String text, TextStyle style) => _remember(
    _leadingWidths,
    (text, style),
    () => _measureWidth(text, style),
  );

  V _remember<K, V extends Object>(
    Map<K, V> cache,
    K key,
    V Function() measure,
  ) {
    if (cache[key] case final cached?) return cached;
    if (cache.length >= 512) cache.remove(cache.keys.first);
    return cache[key] = measure();
  }

  MonthEventLabel label(CalendarEvent event, Dates dates) {
    var width = _width;
    final marker = event.calendar.markerText;
    final markerGap = _compact ? 3.0 : 5.0;
    final markerWidth =
        _leadingWidth(marker, style.marker) +
        2 * CalendarMarker.horizontalInset +
        markerGap;
    final showMarker =
        width >= style.scale * (22 + 8 * marker.runes.length) &&
        width > markerWidth;
    if (showMarker) width -= markerWidth;
    String? time;
    if (!event.allDay && _width > style.scale * 120) {
      final start = dates.time(event.start);
      final timeWidth = _leadingWidth(start, _timeStyle) + 5;
      if (width - timeWidth >= style.scale * 20) {
        time = start;
        width -= timeWidth;
      }
    }
    final title = eventTitle(event, dates.l10n);
    final wrapped = _remember(
      _titles,
      (title, width),
      () => _WrappedTitle(
        title,
        (text) => _measureWidth(text, style.title) <= width,
      ),
    );
    return MonthEventLabel._(
      this,
      event.calendar,
      showMarker,
      markerGap,
      time,
      wrapped,
    );
  }

  void dispose() => _painter.dispose();
}

class MonthEventLabel {
  const MonthEventLabel._(
    this._measurements,
    this._calendar,
    this._showMarker,
    this._markerGap,
    this._time,
    this._title,
  );

  final MonthChipMeasurements _measurements;
  final CalendarInfo _calendar;
  final bool _showMarker;
  final double _markerGap;
  final String? _time;
  final _WrappedTitle _title;

  int linesUpTo(int limit) => _title.linesUpTo(limit);

  Widget display(int count) {
    final lines = _title.display(count);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_showMarker) ...[
          SizedBox(
            height: _measurements.firstLineHeight,
            child: Center(child: CalendarMarker(_calendar, size: 7)),
          ),
          SizedBox(width: _markerGap),
        ],
        if (_time case final time?) ...[
          SizedBox(
            height: _measurements.firstLineHeight,
            child: Center(child: Text(time, style: _measurements._timeStyle)),
          ),
          const SizedBox(width: 5),
        ],
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (index, line) in lines.indexed)
                SizedBox(
                  height: index == 0
                      ? _measurements.firstLineHeight
                      : _measurements.lineHeight,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      line,
                      style: _measurements.style.title,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _WrappedTitle {
  _WrappedTitle(String title, this._fits)
    : _words = _word
          .allMatches(
            title.startsWith(doseTitlePrefix)
                ? '✓\u00a0${plainDoseTitle(title)}'
                : title,
          )
          .iterator {
    _advance();
  }

  static final _word = RegExp(r'[^\t\n\r\f \u2000-\u2006\u2008-\u200a\u3000]+');

  final bool Function(String) _fits;
  final Iterator<RegExpMatch> _words;
  final List<String> _lines = [];
  final _truncations = <int, String>{};
  String? _next;

  void _advance() => _next = _words.moveNext() ? _words.current[0] : null;

  int linesUpTo(int limit) {
    while (_lines.length < limit && _next != null) {
      var line = _next!;
      _advance();
      while (_next != null) {
        final candidate = '$line $_next';
        if (!_fits(candidate)) break;
        line = candidate;
        _advance();
      }
      _lines.add(line);
    }
    return _lines.length.clamp(1, limit);
  }

  List<String> display(int count) {
    linesUpTo(count);
    if (_lines.isEmpty) return [''];
    if (_lines.length <= count && _next == null) return _lines;
    final last = _truncations.putIfAbsent(count, () {
      final line = _lines[count - 1];
      var prefix = line;
      while (true) {
        final marked = '$prefix…';
        if (_fits(marked)) return marked;
        final end = prefix.lastIndexOf(' ');
        if (end < 0) return line;
        prefix = prefix.substring(0, end);
      }
    });
    return [..._lines.take(count - 1), last];
  }
}
