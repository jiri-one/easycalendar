import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/calendar.dart';
import '../core/calendar_preferences.dart';
import '../core/calendar_time.dart';
import '../core/event_edit.dart';
import 'event_popover.dart';
import 'month_event_text.dart';
import 'presentation.dart';

typedef CreateOnGrid = void Function(
  BuildContext anchor,
  EventTimes times,
  Offset location, {
  double anchorHeight,
});

typedef MoveOnGrid = void Function(
  CalendarEvent event,
  DateTime when, {
  required bool dateOnly,
});

/// An event or a "+N" button, on the day the keyboard reaches it.
typedef EventCursor = ({DateTime day, Object key});

// A sync rebuilds every event, so the cursor follows the occurrence instead.
Object eventKey(CalendarEvent event) => (
  event.calendar.href,
  event.source?.resource.href,
  event.source?.anchor ?? event.start,
  event.source == null ? event.title : null,
);

Object _moreKey(DateTime day, [int? hour]) => ('more', day, hour);

FocusNode? _cursorNode(
  EventCursor? cursor,
  FocusNode? node,
  Object key,
  bool Function(DateTime day) covers,
) => cursor != null && cursor.key == key && covers(cursor.day) ? node : null;

List<EventCursor> _stripStops(_StripLayout layout, DateTime first, int day) {
  final date = shiftDays(first, day);
  return [
    for (final item in [
      for (final item in layout.items)
        if (item.from <= day && day <= item.to) item,
    ]..sort((a, b) => a.lane.compareTo(b.lane)))
      (day: date, key: eventKey(item.event)),
    if (layout.hidden[day] > 0) (day: date, key: _moreKey(date)),
  ];
}

void revealFocus(BuildContext context) {
  for (final policy in [
    ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    ScrollPositionAlignmentPolicy.keepVisibleAtStart,
  ]) {
    Scrollable.ensureVisible(context, alignmentPolicy: policy);
  }
}

Widget _moveTarget(
  BuildContext context,
  Widget child,
  MoveOnGrid? move,
  DateTime? Function(Offset) at, {
  required bool dateOnly,
  bool? allDay,
}) {
  if (move == null) return child;
  Offset local(Offset point) =>
      (context.findRenderObject()! as RenderBox).globalToLocal(point);
  return DragTarget<CalendarEvent>(
    onWillAcceptWithDetails: (details) =>
        (allDay == null || details.data.allDay == allDay) &&
        at(local(details.offset)) != null,
    onAcceptWithDetails: (details) {
      if (at(local(details.offset)) case final date?) {
        move(details.data, date, dateOnly: dateOnly);
      }
    },
    builder: (_, _, _) => child,
  );
}

class _CalendarGrid extends StatefulWidget {
  const _CalendarGrid({
    required this.extent,
    required this.navigation,
    required this.reveal,
    required this.onZoom,
    required this.child,
  });

  final double extent;
  final (int, DateTime) navigation;
  final double Function(ScrollPosition) reveal;
  final bool Function(int)? onZoom;
  final Widget child;

  @override
  State<_CalendarGrid> createState() => _CalendarGridState();
}

class _CalendarGridState extends State<_CalendarGrid> {
  final _scroll = ScrollController(keepScrollOffset: false);
  double? _pointerY;

  @override
  void initState() {
    super.initState();
    _reposition();
  }

  @override
  void didUpdateWidget(_CalendarGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.navigation != oldWidget.navigation) {
      _reposition();
    } else if (widget.extent != oldWidget.extent) {
      _reposition(previousExtent: oldWidget.extent);
    }
  }

  void _reposition({double? previousExtent}) {
    final position = _scroll.hasClients ? _scroll.position : null;
    final y = _pointerY ?? (position?.viewportDimension ?? 0) / 2;
    _pointerY = null;
    final anchor = position == null || previousExtent == null
        ? null
        : (position.pixels + y) / previousExtent;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
      final offset = anchor == null
          ? widget.reveal(position)
          : anchor * widget.extent - y;
      final target = offset.clamp(0.0, position.maxScrollExtent);
      if (target != position.pixels) position.jumpTo(target);
    });
  }

  void _onWheel(PointerSignalEvent event) {
    final zoom = widget.onZoom;
    if (zoom == null ||
        event is! PointerScrollEvent ||
        event.scrollDelta.dy == 0 ||
        !HardwareKeyboard.instance.isControlPressed) {
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (zoom(event.scrollDelta.dy < 0 ? 1 : -1)) {
        _pointerY = event.localPosition.dy - _scroll.offset;
      }
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, viewport) => ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: Scrollbar(
        controller: _scroll,
        child: SingleChildScrollView(
          controller: _scroll,
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerSignal: _onWheel,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: viewport.maxHeight),
              child: Align(alignment: Alignment.topCenter, child: widget.child),
            ),
          ),
        ),
      ),
    ),
  );
}

double _stripHeader(BuildContext context, {required bool month}) =>
    month ? scaledExtent(context, 19) : 6;

double _overflowHeight(BuildContext context) => scaledExtent(context, 18) + 4;

// "+N" reserves a whole event line, so a day with room for one event and "+N" can show two events.
double _monthOverflowHeight(
  BuildContext context,
  MonthChipMeasurements measurements,
) => math.max(_overflowHeight(context), measurements.laneHeight);

class MonthView extends StatefulWidget {
  const MonthView({
    super.key,
    required this.first,
    required this.selected,
    required this.today,
    required this.events,
    required this.onSelect,
    required this.onEvent,
    this.markSelected = true,
    this.navigation = 0,
    this.zoom,
    this.onZoom,
    this.onCreate,
    this.onMove,
    this.cursor,
    this.cursorNode,
    this.range,
  });

  final DateTime first;
  final DateTime selected;
  // Period navigation moves the selection to a date the user did not choose.
  final bool markSelected;
  final DateTime today;
  final List<CalendarEvent> events;
  final ValueChanged<DateTime> onSelect;
  final EventTap onEvent;
  final int navigation;
  final int? zoom;
  final bool Function(int)? onZoom;
  final CreateOnGrid? onCreate;
  final MoveOnGrid? onMove;
  final EventCursor? cursor;
  final FocusNode? cursorNode;
  final (DateTime, DateTime)? range;

  @override
  State<MonthView> createState() => MonthViewState();
}

class MonthViewState extends State<MonthView> {
  DateTime? _dragStart;
  DateTime? _dragEnd;
  Offset? _dragLocation;
  MonthChipMeasurements? _measurements;
  void Function(DateTime, DateTime)? _createOn;
  List<_StripLayout>? _layouts;

  void createOn(DateTime day, [DateTime? end]) =>
      _createOn?.call(day, end ?? day);

  // Leading and trailing days belong to another month, and picking one would switch to it.
  List<EventCursor> get stops {
    final layouts = _layouts;
    if (layouts == null) return const [];
    return [
      for (var index = 0; index < 42; index++)
        if (shiftDays(widget.first, index).month == widget.selected.month)
          ..._stripStops(
            layouts[index ~/ 7],
            shiftDays(widget.first, index ~/ 7 * 7),
            index % 7,
          ),
    ];
  }

  @override
  void dispose() {
    _measurements?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final first = widget.first;
    final create = widget.onCreate;
    return LayoutBuilder(
      builder: (context, size) {
        final headingHeight = scaledExtent(context, 38);
        final gutter = dates.weekNumbers ? scaledExtent(context, 32) : 0.0;
        final width = (size.maxWidth - gutter) / 7;
        final style = MonthChipMeasurements.styleOf(context, width - 8);
        if (_measurements?.style != style) {
          _measurements?.dispose();
          _measurements = MonthChipMeasurements(style);
        }
        final measurements = _measurements!;
        final laneHeight = measurements.laneHeight;
        final header = _stripHeader(context, month: true);
        final overflowHeight = _monthOverflowHeight(context, measurements);
        final overhead = header + overflowHeight;
        double heightFor(int lanes) => overhead + laneHeight * lanes;
        const grid = GridZoom.month;
        final level = widget.zoom ?? grid.initial;
        final viewportHeight = size.maxHeight - headingHeight;
        final largest = viewportHeight.clamp(
          heightFor(grid.min),
          heightFor(grid.max),
        );
        // Six weeks never leave an empty band below them.
        final standard = math.max(
          viewportHeight / 6,
          math.min(heightFor(grid.initial), largest),
        );
        final tallest = math.max(largest, standard);
        final rowHeight = level == grid.min
            ? math.max(heightFor(grid.min), viewportHeight / 6)
            : standard +
                  (tallest - standard) *
                      (level - grid.initial) /
                      (grid.max - grid.initial);
        return Column(
          children: [
            SizedBox(
              height: headingHeight,
              child: Row(
                children: [
                  SizedBox(width: gutter),
                  for (var i = 0; i < 7; i++)
                    Expanded(
                      child: Center(
                        child: Text(
                          dates.capitalized(dates.weekday(shiftDays(first, i))),
                          style: const TextStyle(
                            color: secondaryInk,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: _CalendarGrid(
                extent: rowHeight,
                navigation: (widget.navigation, first),
                onZoom: widget.onZoom,
                reveal: (position) {
                  final todayOffset = widget.today.difference(first).inDays;
                  final target = widget.markSelected
                      ? widget.selected
                      : todayOffset >= 0 && todayOffset < 42
                      ? widget.today
                      : DateTime.utc(
                          widget.selected.year,
                          widget.selected.month,
                        );
                  final week = target.difference(first).inDays ~/ 7;
                  final top = week.clamp(0, 5) * rowHeight;
                  if (rowHeight >= position.viewportDimension ||
                      top < position.pixels) {
                    return top;
                  }
                  return math.max(
                    position.pixels,
                    top + rowHeight - position.viewportDimension,
                  );
                },
                child: Builder(
                  builder: (grid) {
                    DateTime at(Offset point) => shiftDays(
                      first,
                      (point.dy ~/ rowHeight).clamp(0, 5) * 7 +
                          ((point.dx - gutter) ~/ width).clamp(0, 6),
                    );
                    void open(
                      DateTime start,
                      DateTime end,
                      Offset location, {
                      double anchorHeight = 0,
                    }) {
                      final backwards = end.isBefore(start);
                      create?.call(
                        grid,
                        EventTimes(
                          backwards ? end : start,
                          shiftDays(backwards ? start : end, 1),
                          allDay: true,
                        ),
                        location,
                        anchorHeight: anchorHeight,
                      );
                    }

                    _createOn = create == null
                        ? null
                        : (day, end) {
                            final index = day.difference(first).inDays;
                            if (index < 0 || index >= 42) return;
                            final box = grid.findRenderObject()! as RenderBox;
                            // The popover keeps clear of the day's number.
                            open(
                              day,
                              end,
                              box.localToGlobal(
                                Offset(
                                  gutter + index % 7 * width + 8,
                                  index ~/ 7 * rowHeight,
                                ),
                              ),
                              anchorHeight: header,
                            );
                          };

                    final layouts = [
                      for (var week = 0; week < 6; week++)
                        _monthLanes(
                          shiftDays(first, week * 7),
                          widget.events,
                          rowHeight - header,
                          overflowHeight,
                          laneHeight,
                        ),
                    ];
                    _layouts = layouts;
                    final surface = GestureDetector(
                      dragStartBehavior: DragStartBehavior.down,
                      onPanStart: create == null
                          ? null
                          : (details) {
                              if (details.localPosition.dx < gutter) return;
                              setState(() {
                                _dragStart = at(details.localPosition);
                                _dragEnd = _dragStart;
                                _dragLocation = details.globalPosition;
                              });
                            },
                      onPanUpdate: create == null
                          ? null
                          : (details) {
                              if (_dragStart == null) return;
                              setState(() {
                                _dragEnd = at(details.localPosition);
                                _dragLocation = details.globalPosition;
                              });
                            },
                      onPanCancel: create == null
                          ? null
                          : () => setState(() => _dragStart = _dragEnd = null),
                      onPanEnd: create == null
                          ? null
                          : (_) {
                              if (_dragStart != null && _dragEnd != null) {
                                open(_dragStart!, _dragEnd!, _dragLocation!);
                              }
                              setState(() => _dragStart = _dragEnd = null);
                            },
                      // Arrows and Tab move through the grid, so its buttons stay out of the Tab order.
                      child: ExcludeFocusTraversal(
                        child: Column(
                          children: [
                            for (var week = 0; week < 6; week++)
                              SizedBox(
                                key: ValueKey(shiftDays(first, week * 7)),
                                height: rowHeight,
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    if (dates.weekNumbers)
                                      SizedBox(
                                        width: gutter,
                                        child: ColoredBox(
                                          color: wash,
                                          child: WeekNumber(
                                            dates.weekNumber(
                                              shiftDays(first, week * 7),
                                            ),
                                          ),
                                        ),
                                      ),
                                    Expanded(
                                      child: _DayStrip(
                                        first: shiftDays(first, week * 7),
                                        today: widget.today,
                                        selected: widget.selected,
                                        markSelected: widget.markSelected,
                                        events: widget.events,
                                        laneHeight: laneHeight,
                                        layout: layouts[week],
                                        monthMeasurements: measurements,
                                        onEvent: widget.onEvent,
                                        onSelect: widget.onSelect,
                                        canDrag: widget.onMove != null,
                                        drag: _dragStart == null
                                            ? widget.range
                                            : (_dragStart!, _dragEnd!),
                                        onEmpty: create == null
                                            ? null
                                            : (day, point) =>
                                                  open(day, day, point),
                                        cursor: widget.cursor,
                                        cursorNode: widget.cursorNode,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                    return _moveTarget(
                      grid,
                      surface,
                      widget.onMove,
                      at,
                      dateOnly: true,
                    );
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _StripItem {
  const _StripItem(this.event, this.from, this.to, this.lane);

  final CalendarEvent event;
  final int from;
  final int to;
  final int lane;
}

typedef _StripLayout = ({List<_StripItem> items, List<int> hidden});
typedef _StripSpan = ({CalendarEvent event, int from, int to});

List<_StripSpan> _rankedWeek(DateTime first, List<CalendarEvent> events) {
  final days = List.generate(7, (i) => shiftDays(first, i));
  final ordered =
      [
        for (final (index, event) in events.indexed)
          if (!dayOf(event.start).isAfter(days.last) &&
              !dayOf(event.end).isBefore(first))
            (index: index, event: event, rank: _stripRank(event)),
      ]..sort((a, b) {
        final rank = a.rank.compareTo(b.rank);
        if (rank != 0) return rank;
        final start = a.event.start.compareTo(b.event.start);
        return start == 0 ? a.index.compareTo(b.index) : start;
      });
  return [
    for (final entry in ordered)
      if (days.indexWhere((day) => onDay(entry.event, day)) case final from
          when from >= 0)
        (
          event: entry.event,
          from: from,
          to: days.lastIndexWhere((day) => onDay(entry.event, day)),
        ),
  ];
}

_StripLayout _lanes(
  List<_StripSpan> spans,
  int limit, {
  int overflowDays = 0,
  int overflowLimit = 0,
}) {
  final items = <_StripItem>[];
  final hidden = List.filled(7, 0);
  final lanes = List.generate(
    limit,
    (i) => i < overflowLimit ? 0 : overflowDays,
  );
  for (final (:event, :from, :to) in spans) {
    final mask = ((1 << (to - from + 1)) - 1) << from;
    final lane = lanes.indexWhere((occupied) => occupied & mask == 0);
    if (lane < 0) {
      for (var i = from; i <= to; i++) {
        hidden[i]++;
      }
      continue;
    }
    lanes[lane] |= mask;
    items.add(_StripItem(event, from, to, lane));
  }
  return (items: items, hidden: hidden);
}

_StripLayout _monthLanes(
  DateTime first,
  List<CalendarEvent> events,
  double available,
  double overflowHeight,
  double laneHeight,
) {
  final limit = (available / laneHeight + 0.0001).floor();
  final overflowLimit = ((available - overflowHeight) / laneHeight + 0.0001)
      .floor();
  final spans = _rankedWeek(first, events);
  var overflowDays = 0;
  while (true) {
    final layout = _lanes(
      spans,
      limit,
      overflowDays: overflowDays,
      overflowLimit: overflowLimit,
    );
    var days = overflowDays;
    for (final (day, count) in layout.hidden.indexed) {
      if (count > 0) days |= 1 << day;
    }
    if (days == overflowDays || limit == overflowLimit) return layout;
    overflowDays = days;
  }
}

typedef _MonthChip = ({double top, double height, Widget? label});

List<_MonthChip> _monthChips(
  _StripLayout layout,
  MonthChipMeasurements measurements,
  Dates dates,
  double available,
  double overflowHeight,
) {
  final (:items, :hidden) = layout;
  final laneHeight = measurements.laneHeight;
  final limits = [
    for (final count in hidden) available - (count > 0 ? overflowHeight : 0),
  ];
  final laneOrder = List.generate(items.length, (i) => i)
    ..sort((a, b) => items[a].lane.compareTo(items[b].lane));
  final tops = [for (final item in items) item.lane * laneHeight];
  final heights = List.filled(items.length, laneHeight);
  final labels = List<Widget?>.filled(items.length, null);
  final latestBottoms = List.filled(items.length, 0.0);
  var needsBounds = true;

  for (final (i, item) in items.indexed) {
    if (onDay(item.event, shiftDays(dayOf(item.event.start), 1))) continue;
    final label = measurements.label(item.event, dates);
    if (needsBounds) {
      final nextTops = [...limits];
      // A bar shares the tightest bound of the days it crosses.
      for (final j in laneOrder.reversed) {
        final next = items[j];
        var bottom = nextTops[next.from];
        for (var day = next.from + 1; day <= next.to; day++) {
          bottom = math.min(bottom, nextTops[day]);
        }
        latestBottoms[j] = bottom;
        for (var day = next.from; day <= next.to; day++) {
          nextTops[day] = bottom - heights[j];
        }
      }
      needsBounds = false;
    }
    final spare = math.max(0.0, latestBottoms[i] - tops[i] - heights[i]);
    final lineHeight = measurements.lineHeight;
    final count = label.linesUpTo(1 + (spare / lineHeight + 0.0001).floor());
    labels[i] = label.display(count);
    if (count == 1) continue;
    heights[i] += (count - 1) * lineHeight;
    final previousBottoms = List.filled(7, 0.0);
    for (final j in laneOrder) {
      final placed = items[j];
      for (var day = placed.from; day <= placed.to; day++) {
        tops[j] = math.max(tops[j], previousBottoms[day]);
      }
      for (var day = placed.from; day <= placed.to; day++) {
        previousBottoms[day] = tops[j] + heights[j];
      }
    }
    needsBounds = true;
  }
  return [
    for (var i = 0; i < items.length; i++)
      (top: tops[i], height: heights[i], label: labels[i]),
  ];
}

int _stripRank(CalendarEvent event) =>
    (event.source?.recurring == true ? 2 : 0) + (event.allDay ? 1 : 0);

// Opened from "+N", so it keeps the cell's order and lists the hidden events after it.
List<CalendarEvent> _cellOrder(
  _StripLayout layout,
  List<CalendarEvent> events,
  DateTime first,
  int day,
) {
  final shown = [
    for (final item in layout.items)
      if (item.from <= day && day <= item.to) item,
  ]..sort((a, b) => a.lane.compareTo(b.lane));
  final listed = Set<CalendarEvent>.identity()
    ..addAll(shown.map((item) => item.event));
  return [
    for (final item in shown) item.event,
    for (final span in _rankedWeek(first, events))
      if (span.from <= day && day <= span.to && !listed.contains(span.event))
        span.event,
  ];
}

List<CalendarEvent> _eventsOnDay(List<CalendarEvent> events, DateTime day) =>
    events.where((event) => onDay(event, day)).toList()..sort((a, b) {
      if (a.allDay != b.allDay) return a.allDay ? -1 : 1;
      final start = a.start.compareTo(b.start);
      return start == 0 ? a.title.compareTo(b.title) : start;
    });

class _DayStrip extends StatelessWidget {
  const _DayStrip({
    required this.first,
    required this.today,
    required this.selected,
    required this.events,
    required this.layout,
    required this.laneHeight,
    required this.onEvent,
    this.markSelected = true,
    this.monthMeasurements,
    this.onSelect,
    this.onEmpty,
    this.drag,
    this.canDrag = false,
    this.cursor,
    this.cursorNode,
  });

  final DateTime first;
  final DateTime today;
  final DateTime selected;
  final List<CalendarEvent> events;
  final _StripLayout layout;
  final double laneHeight;
  final bool markSelected;
  final MonthChipMeasurements? monthMeasurements;
  final EventTap onEvent;
  final ValueChanged<DateTime>? onSelect;
  final void Function(DateTime, Offset)? onEmpty;
  final (DateTime, DateTime)? drag;
  final bool canDrag;
  final EventCursor? cursor;
  final FocusNode? cursorNode;

  @override
  Widget build(BuildContext context) {
    final month = onSelect != null;
    final dates = Dates(context);
    final header = _stripHeader(context, month: month);
    final (:items, :hidden) = layout;
    return LayoutBuilder(
      builder: (context, size) {
        final width = size.maxWidth / 7;
        final chips = switch (monthMeasurements) {
          final measurements? => _monthChips(
            layout,
            measurements,
            dates,
            size.maxHeight - header,
            _monthOverflowHeight(context, measurements),
          ),
          null => null,
        };
        return Stack(
          children: [
            Positioned.fill(
              child: Row(
                children: [
                  for (var i = 0; i < 7; i++)
                    Expanded(
                      child: _DayBackground(
                        day: shiftDays(first, i),
                        today: today,
                        selected: selected,
                        marked: markSelected && shiftDays(first, i) == selected,
                        onSelect: onSelect,
                        onEmpty: onEmpty,
                        drag: drag,
                      ),
                    ),
                ],
              ),
            ),
            for (final (i, item) in items.indexed)
              Positioned(
                top: header + (chips?[i].top ?? item.lane * laneHeight),
                left: item.from * width + 4,
                width: (item.to - item.from + 1) * width - 8,
                height: (chips?[i].height ?? laneHeight) - 2,
                child: EventChip(
                  item.event,
                  onTap: onEvent,
                  canDrag: canDrag,
                  bar: spansDays(item.event),
                  showTime: !item.event.allDay,
                  monthLabel: chips?[i].label,
                  focusNode: _cursorNode(
                    cursor,
                    cursorNode,
                    eventKey(item.event),
                    (day) {
                      final column = day.difference(first).inDays;
                      return item.from <= column && column <= item.to;
                    },
                  ),
                ),
              ),
            for (var i = 0; i < 7; i++)
              if (hidden[i] case final more when more > 0)
                Positioned(
                  left: i * width + 5,
                  bottom: 4,
                  width: width - 10,
                  height: scaledExtent(context, 18),
                  child: _MoreButton(
                    day: shiftDays(first, i),
                    events: () => _cellOrder(layout, events, first, i),
                    onEvent: onEvent,
                    focusNode: _cursorNode(
                      cursor,
                      cursorNode,
                      _moreKey(shiftDays(first, i)),
                      (day) => day == shiftDays(first, i),
                    ),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      minimumSize: Size.zero,
                      alignment: Alignment.centerLeft,
                      backgroundColor: Colors.white,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: controlText(context, 13, FontWeight.w700),
                    ),
                    child: Text(
                      '+$more',
                      semanticsLabel:
                          '${dates.fullDay(shiftDays(first, i))}, +$more',
                    ),
                  ),
                ),
          ],
        );
      },
    );
  }
}

class _DayBackground extends StatelessWidget {
  const _DayBackground({
    required this.day,
    required this.today,
    required this.selected,
    required this.marked,
    this.onSelect,
    this.onEmpty,
    this.drag,
  });

  final DateTime day;
  final DateTime today;
  final DateTime selected;
  final bool marked;
  final ValueChanged<DateTime>? onSelect;
  final void Function(DateTime, Offset)? onEmpty;
  final (DateTime, DateTime)? drag;

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final current = day == today;
    final highlight = current && onSelect != null;
    final outside = day.month != selected.month;
    final dragging =
        drag != null &&
        !(day.isBefore(drag!.$1) && day.isBefore(drag!.$2)) &&
        !(day.isAfter(drag!.$1) && day.isAfter(drag!.$2));
    final background = DecoratedBox(
      key: highlight ? const Key('month-today-cell') : null,
      decoration: BoxDecoration(
        color: dragging || (marked && onSelect != null) ? rule : Colors.white,
        border: highlight
            ? Border.all(color: ink, width: 3)
            : const Border(
                top: BorderSide(color: rule),
                right: BorderSide(color: rule),
              ),
      ),
      child: onSelect == null
          ? null
          : Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(5, 2, 0, 0),
                child: TextButton(
                  onPressed: () => onSelect!(day),
                  style: TextButton.styleFrom(
                    foregroundColor: current
                        ? Colors.white
                        : outside
                        ? secondaryInk
                        : ink,
                    backgroundColor: current ? ink : null,
                    side: marked && !current
                        ? const BorderSide(color: ink)
                        : BorderSide.none,
                    minimumSize: Size(
                      scaledExtent(context, 28),
                      scaledExtent(context, 16),
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    textStyle: controlText(
                      context,
                      14,
                      outside && !current ? FontWeight.w400 : FontWeight.w700,
                    ),
                  ),
                  child: Text('${day.day}', semanticsLabel: dates.fullDay(day)),
                ),
              ),
            ),
    );
    return onSelect == null
        ? background
        : GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTapUp: (details) {
              if (onEmpty case final open?) {
                open(day, details.globalPosition);
              } else {
                onSelect!(day);
              }
            },
            child: background,
          );
  }
}

class _MoreButton extends StatelessWidget {
  const _MoreButton({
    required this.day,
    required this.events,
    required this.onEvent,
    required this.child,
    this.focusNode,
    this.style,
  });

  final DateTime day;
  final List<CalendarEvent> Function() events;
  final EventTap onEvent;
  final Widget child;
  final FocusNode? focusNode;
  final ButtonStyle? style;

  @override
  // Like an event chip, the button is too tight for a ring outside its label.
  Widget build(BuildContext context) => FocusOutlineWhenFocused(
    child: TextButton(
      focusNode: focusNode,
      style: (style ?? const ButtonStyle()).copyWith(
        foregroundBuilder: (_, _, child) => child ?? const SizedBox(),
      ),
      onPressed: () => calendarPopover(
        context,
        _DayEvents(
          day: day,
          events: events(),
          onEvent: onEvent,
          // Only the keyboard focuses this button, so a click leaves the list unfocused.
          autofocus: focusNode?.hasPrimaryFocus ?? false,
        ),
      ),
      child: child,
    ),
  );
}

class _DayEvents extends StatefulWidget {
  const _DayEvents({
    required this.day,
    required this.events,
    required this.onEvent,
    this.autofocus = false,
  });

  final DateTime day;
  final List<CalendarEvent> events;
  final EventTap onEvent;
  final bool autofocus;

  @override
  State<_DayEvents> createState() => _DayEventsState();
}

class _DayEventsState extends State<_DayEvents> {
  int _page = 0;
  static const _pageSize = 30;
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _step(int delta) {
    setState(() => _page += delta);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final first = _page * _pageSize;
    final last = math.min(first + _pageSize, widget.events.length);
    return SingleChildScrollView(
      controller: _scroll,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 5, 5, 5),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    dates.capitalized(dates.fullDay(widget.day)),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  tooltip: withKeys(dates.l10n.close, 'Esc'),
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          if (widget.events.length > _pageSize)
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  tooltip: dates.l10n.previousPage,
                  onPressed: _page == 0 ? null : () => _step(-1),
                  icon: const Icon(Icons.chevron_left),
                ),
                Text('${first + 1}–$last / ${widget.events.length}'),
                IconButton(
                  tooltip: dates.l10n.nextPage,
                  onPressed: last == widget.events.length
                      ? null
                      : () => _step(1),
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
          for (final (i, event) in widget.events.getRange(first, last).indexed)
            Builder(
              builder: (anchor) => EventRow(
                event,
                autofocus: widget.autofocus && _page == 0 && i == 0,
                onPressed: () => widget.onEvent(anchor, event),
              ),
            ),
        ],
      ),
    );
  }
}

class WeekView extends StatefulWidget {
  const WeekView({
    super.key,
    required this.first,
    required this.selected,
    required this.now,
    required this.events,
    required this.onEvent,
    this.navigation = 0,
    this.selectedTime,
    this.zoom,
    this.onZoom,
    this.onCreate,
    this.onMove,
    this.cursor,
    this.cursorNode,
    this.selection,
  });

  final DateTime first;
  final DateTime selected;
  final DateTime now;
  final List<CalendarEvent> events;
  final EventTap onEvent;
  final int navigation;
  final DateTime? selectedTime;
  final int? zoom;
  final bool Function(int)? onZoom;
  final CreateOnGrid? onCreate;
  final MoveOnGrid? onMove;
  final EventCursor? cursor;
  final FocusNode? cursorNode;
  final (DateTime, DateTime)? selection;

  @override
  State<WeekView> createState() => WeekViewState();
}

typedef _TimedLayout = ({List<_TimedItem> items, Map<int, int> overflow});

class WeekViewState extends State<WeekView> {
  int? _dragStart;
  int? _dragEnd;
  Offset? _dragLocation;
  _StripLayout? _strip;
  List<_TimedLayout>? _timed;
  void Function(DateTime, DateTime)? _createAt;

  void createAt(DateTime start, DateTime end) => _createAt?.call(start, end);

  List<EventCursor> get stops {
    final strip = _strip;
    final timed = _timed;
    if (strip == null || timed == null) return const [];
    return [
      for (var i = 0; i < 7; i++) ...[
        ..._stripStops(strip, widget.first, i),
        ..._timedStops(timed[i], shiftDays(widget.first, i)),
      ],
    ];
  }

  static List<EventCursor> _timedStops(_TimedLayout layout, DateTime day) {
    final entries =
        [
          for (final item in layout.items)
            (
              minute: item.top,
              more: 0,
              lane: item.lane,
              key: eventKey(item.event),
            ),
          for (final hour in layout.overflow.keys)
            (minute: hour * 60, more: 1, lane: 0, key: _moreKey(day, hour)),
        ]..sort((a, b) {
          final minute = a.minute.compareTo(b.minute);
          if (minute != 0) return minute;
          final more = a.more.compareTo(b.more);
          return more != 0 ? more : a.lane.compareTo(b.lane);
        });
    return [for (final entry in entries) (day: day, key: entry.key)];
  }

  double _reveal(ScrollPosition position, double hourHeight) {
    final top = 7.5 * hourHeight;
    final viewport = position.viewportDimension;
    final time =
        widget.selectedTime ??
        (widget.selected == dayOf(widget.now) ? widget.now : null);
    if (time == null) return top;
    final minute = (time.hour + time.minute / 60) * hourHeight;
    final centered = minute - viewport / 2;
    if (widget.selectedTime != null) {
      // Centring on every arrow press would scroll the grid at each step.
      final shown =
          minute >= position.pixels &&
          minute + hourHeight / 2 <= position.pixels + viewport;
      return shown ? position.pixels : centered;
    }
    final offset = centered.clamp(
      top,
      math.max(top, 18 * hourHeight - viewport),
    );
    final margin = math.min(hourHeight / 4, viewport / 4);
    return offset.clamp(minute - viewport + margin, minute - margin).toDouble();
  }

  (int, int)? _slots(int day) {
    if (_dragStart == null || _dragEnd == null) {
      if (widget.selection case (final start, final end)) {
        final from = shiftDays(widget.first, day);
        final first = math.max(0, start.difference(from).inMinutes);
        final last = math.min(1440, end.difference(from).inMinutes);
        if (first < last) return (first, last);
      }
      return null;
    }
    final first = math.max(0, math.min(_dragStart!, _dragEnd!) - day * 48);
    final last = math.min(47, math.max(_dragStart!, _dragEnd!) - day * 48);
    return first <= last ? (first * 30, (last + 1) * 30) : null;
  }

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final today = dayOf(widget.now);
    final zoom = widget.zoom ?? GridZoom.week.initial;
    final hourHeight = scaledExtent(context, 54) * math.pow(1.2, zoom);
    final gutter = scaledExtent(
      context,
      dates.clockFormat.pattern!.contains('a') ? 86 : 64,
    );
    final days = List.generate(7, (i) => shiftDays(widget.first, i));
    final bars = widget.events.where(_weekBar).toList();
    final layout = _lanes(_rankedWeek(widget.first, bars), 3);
    final chipHeight = _timedChipHeight(context);
    final span = ((chipHeight + 2) / hourHeight * 60).ceil();
    final timedEvents = [
      for (final day in days)
        [
          for (final event in widget.events)
            if (!_weekBar(event) && onDay(event, day)) event,
        ],
    ];
    final timed = [
      for (var i = 0; i < 7; i++) _timedLanes(timedEvents[i], days[i], 3, span),
    ];
    _strip = layout;
    _timed = timed;
    final laneHeight = scaledExtent(context, 24);
    final barHeight =
        _stripHeader(context, month: false) +
        laneHeight *
            layout.items.fold(
              0,
              (count, item) => math.max(count, item.lane + 1),
            ) +
        (layout.hidden.any((count) => count > 0)
            ? _overflowHeight(context)
            : 6);
    // Arrows and Tab move through the grid, so its buttons stay out of the Tab order.
    return ExcludeFocusTraversal(
      child: Column(
        children: [
          IntrinsicHeight(
            key: const Key('week-day-header'),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: gutter),
                for (final day in days)
                  Expanded(
                    child: Container(
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      color: day == today ? ink : Colors.white,
                      child: Text(
                        '${dates.capitalized(dates.weekday(day))} ${day.day}',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: day == today ? Colors.white : ink,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (layout.items.isNotEmpty)
            SizedBox(
              height: barHeight,
              child: Row(
                children: [
                  SizedBox(
                    width: gutter,
                    child: Center(
                      child: Text(
                        dates.l10n.allDay,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 12,
                          color: secondaryInk,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (strip, constraints) => _moveTarget(
                        strip,
                        _DayStrip(
                          first: widget.first,
                          today: today,
                          selected: widget.selected,
                          events: bars,
                          layout: layout,
                          laneHeight: laneHeight,
                          onEvent: widget.onEvent,
                          canDrag: widget.onMove != null,
                          cursor: widget.cursor,
                          cursorNode: widget.cursorNode,
                        ),
                        widget.onMove,
                        (point) => shiftDays(
                          widget.first,
                          (point.dx * 7 ~/ constraints.maxWidth).clamp(0, 6),
                        ),
                        dateOnly: true,
                        allDay: true,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: _CalendarGrid(
              extent: hourHeight,
              navigation: (widget.navigation, widget.first),
              reveal: (position) => _reveal(position, hourHeight),
              onZoom: widget.onZoom,
              child: SizedBox(
                height: 24 * hourHeight,
                child: LayoutBuilder(
                  builder: (grid, constraints) {
                    final create = widget.onCreate;
                    int at(Offset point) {
                      final width = (constraints.maxWidth - gutter) / 7;
                      return ((point.dx - gutter) ~/ width).clamp(0, 6) * 48 +
                          (point.dy ~/ (hourHeight / 2)).clamp(0, 47);
                    }

                    void open(int start, int end, Offset location) {
                      create?.call(
                        grid,
                        EventTimes(
                          widget.first.add(
                            Duration(minutes: math.min(start, end) * 30),
                          ),
                          widget.first.add(
                            Duration(minutes: (math.max(start, end) + 1) * 30),
                          ),
                          allDay: false,
                        ),
                        location,
                      );
                    }

                    _createAt = create == null
                        ? null
                        : (start, end) {
                            final index = dayOf(start)
                                .difference(widget.first)
                                .inDays;
                            if (index < 0 || index > 6) return;
                            final width = (constraints.maxWidth - gutter) / 7;
                            final minutes = start
                                .difference(dayOf(start))
                                .inMinutes;
                            final box = grid.findRenderObject()! as RenderBox;
                            // The popover opens beside the selected slots, not over them.
                            create(
                              grid,
                              EventTimes(start, end, allDay: false),
                              box.localToGlobal(
                                Offset(
                                  gutter + index * width + 4,
                                  minutes * hourHeight / 60,
                                ),
                              ),
                              anchorHeight:
                                  math.min(
                                    end.difference(start).inMinutes,
                                    1440 - minutes,
                                  ) *
                                  hourHeight /
                                  60,
                            );
                          };

                    final surface = GestureDetector(
                      dragStartBehavior: DragStartBehavior.down,
                      behavior: HitTestBehavior.opaque,
                      onTapUp: create == null
                          ? null
                          : (event) {
                              if (event.localPosition.dx < gutter) return;
                              final slot = at(event.localPosition);
                              open(slot, slot, event.globalPosition);
                            },
                      onPanStart: create == null
                          ? null
                          : (event) {
                              if (event.localPosition.dx < gutter) return;
                              setState(() {
                                _dragStart = _dragEnd = at(event.localPosition);
                                _dragLocation = event.globalPosition;
                              });
                            },
                      onPanUpdate: create == null
                          ? null
                          : (event) {
                              if (_dragStart == null) return;
                              setState(() {
                                _dragEnd = at(event.localPosition);
                                _dragLocation = event.globalPosition;
                              });
                            },
                      onPanCancel: create == null
                          ? null
                          : () => setState(() => _dragStart = _dragEnd = null),
                      onPanEnd: create == null
                          ? null
                          : (_) {
                              if (_dragStart != null && _dragEnd != null) {
                                open(_dragStart!, _dragEnd!, _dragLocation!);
                              }
                              setState(() => _dragStart = _dragEnd = null);
                            },
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            width: gutter,
                            child: Column(
                              children: [
                                for (var hour = 0; hour < 24; hour++)
                                  SizedBox(
                                    height: hourHeight,
                                    child: Align(
                                      alignment: Alignment.topCenter,
                                      child: Text(
                                        '${'$hour'.padLeft(2, '0')}:00',
                                        style: const TextStyle(
                                          fontSize: 12,
                                          color: secondaryInk,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          for (var i = 0; i < days.length; i++)
                            Expanded(
                              child: _HourColumn(
                                hourHeight: hourHeight,
                                chipHeight: chipHeight,
                                day: days[i],
                                selection: _slots(i),
                                canDrag: widget.onMove != null,
                                now: widget.now,
                                events: timedEvents[i],
                                layout: timed[i],
                                onEvent: widget.onEvent,
                                cursor: widget.cursor,
                                cursorNode: widget.cursorNode,
                              ),
                            ),
                        ],
                      ),
                    );
                    return _moveTarget(
                      grid,
                      surface,
                      widget.onMove,
                      (point) => point.dx < gutter
                          ? null
                          : widget.first.add(Duration(minutes: at(point) * 30)),
                      dateOnly: false,
                      allDay: false,
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

bool _weekBar(CalendarEvent event) =>
    event.allDay ||
    event.end.difference(event.start) >= const Duration(days: 1);

double _timedChipHeight(BuildContext context) {
  final line = TextPainter(
    text: TextSpan(
      text: 'Ag',
      style: controlText(context, 13, FontWeight.w600),
    ),
    textScaler: MediaQuery.textScalerOf(context),
    textDirection: Directionality.of(context),
    maxLines: 1,
  )..layout();
  final height = line.height + 2 * 3 + 2;
  line.dispose();
  return math.max(scaledExtent(context, 18), height);
}

class _TimedItem {
  factory _TimedItem(CalendarEvent event, DateTime day, int span) {
    final start = dayOf(event.start) == day ? _minute(event.start) : 0;
    final end = dayOf(event.end) == day ? _minute(event.end) : 1440;
    // A chip near midnight moves up to stay inside the day.
    final top = math.min(start, math.max(0, 1440 - span));
    return _TimedItem._(
      event,
      start,
      top,
      math.min(1440, math.max(end, top + span)),
    );
  }

  _TimedItem._(this.event, this.start, this.top, this.layoutEnd);

  final CalendarEvent event;
  final int start;
  final int top;
  final int layoutEnd;
  int lane = 0;
  int lanes = 1;

  static int _minute(DateTime date) => date.hour * 60 + date.minute;
}

({List<_TimedItem> items, Map<int, int> overflow}) _timedLanes(
  Iterable<CalendarEvent> events,
  DateTime day,
  int maxLanes,
  int span,
) {
  final ordered = events.map((event) => _TimedItem(event, day, span)).toList()
    ..sort((a, b) => a.top.compareTo(b.top));
  final items = <_TimedItem>[];
  final overflow = <int, int>{};
  final ends = <int>[];
  var blockStart = 0;
  var blockEnd = 0;
  for (final item in ordered) {
    if (item.top >= blockEnd && ends.isNotEmpty) {
      for (var j = blockStart; j < items.length; j++) {
        items[j].lanes = ends.length;
      }
      ends.clear();
      blockStart = items.length;
    }
    final lane = ends.indexWhere((end) => end <= item.top);
    item.lane = lane < 0 ? ends.length : lane;
    if (item.lane == maxLanes) {
      overflow.update(
        item.start ~/ 60,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
      continue;
    }
    if (lane < 0) {
      ends.add(item.layoutEnd);
    } else {
      ends[lane] = item.layoutEnd;
    }
    items.add(item);
    blockEnd = math.max(blockEnd, item.layoutEnd);
  }
  for (var j = blockStart; j < items.length; j++) {
    items[j].lanes = ends.length;
  }
  return (items: items, overflow: overflow);
}

class _HourColumn extends StatelessWidget {
  const _HourColumn({
    required this.hourHeight,
    required this.chipHeight,
    required this.day,
    required this.now,
    required this.events,
    required this.layout,
    required this.onEvent,
    this.selection,
    this.canDrag = false,
    this.cursor,
    this.cursorNode,
  });

  final double hourHeight;
  final double chipHeight;
  final DateTime day;
  final DateTime now;
  final List<CalendarEvent> events;
  final _TimedLayout layout;
  final EventTap onEvent;
  final (int, int)? selection;
  final bool canDrag;
  final EventCursor? cursor;
  final FocusNode? cursorNode;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, size) {
        final width = size.maxWidth;
        final (:items, :overflow) = layout;
        final eventWidth = overflow.isEmpty ? width : width * .68;
        double y(int minutes) => minutes * hourHeight / 60;
        return Stack(
          children: [
            Positioned.fill(
              child: Column(
                children: [
                  for (var hour = 0; hour < 24; hour++)
                    Expanded(
                      child: Container(
                        decoration: const BoxDecoration(
                          border: Border(
                            top: BorderSide(color: rule),
                            left: BorderSide(color: rule),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (selection case final range?)
              Positioned(
                top: y(range.$1),
                bottom: 24 * hourHeight - y(range.$2),
                left: 0,
                right: 0,
                child: const ColoredBox(color: rule),
              ),
            for (final item in items)
              Positioned(
                left: eventWidth * item.lane / item.lanes + 2,
                top: y(item.top) + 1,
                width: math.max(1, eventWidth / item.lanes - 4),
                height: math.max(chipHeight, y(item.layoutEnd - item.top) - 2),
                child: EventChip(
                  item.event,
                  onTap: onEvent,
                  bar: true,
                  showTime: true,
                  vertical: true,
                  canDrag: canDrag,
                  focusNode: _cursorNode(
                    cursor,
                    cursorNode,
                    eventKey(item.event),
                    (cursorDay) => cursorDay == day,
                  ),
                ),
              ),
            for (final MapEntry(key: hour, value: count) in overflow.entries)
              Positioned(
                left: eventWidth,
                right: 1,
                top: y(hour * 60) + 1,
                child: _MoreButton(
                  day: day,
                  events: () => events,
                  onEvent: onEvent,
                  focusNode: _cursorNode(
                    cursor,
                    cursorNode,
                    _moreKey(day, hour),
                    (cursorDay) => cursorDay == day,
                  ),
                  style: TextButton.styleFrom(
                    backgroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 1),
                    minimumSize: Size(0, scaledExtent(context, 20)),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: FittedBox(child: Text('+$count')),
                ),
              ),
            if (day == dayOf(now))
              Positioned(
                top: y(_TimedItem._minute(now)),
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          color: ink,
                        ),
                      ),
                      const Expanded(
                        child: Divider(height: 2, thickness: 2, color: ink),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class AgendaView extends StatefulWidget {
  const AgendaView({
    super.key,
    required this.first,
    required this.last,
    required this.today,
    required this.selected,
    required this.navigation,
    required this.collapsed,
    required this.events,
    required this.onEvent,
    required this.onToggle,
    required this.onSelect,
    this.cursor,
    this.cursorNode,
  });

  final DateTime first;
  final DateTime last;
  final DateTime today;
  final DateTime selected;
  final int navigation;
  final bool collapsed;
  final List<CalendarEvent> events;
  final EventTap onEvent;
  final VoidCallback onToggle;
  final ValueChanged<DateTime> onSelect;
  final EventCursor? cursor;
  final FocusNode? cursorNode;

  @override
  State<AgendaView> createState() => AgendaViewState();
}

class AgendaViewState extends State<AgendaView> {
  final _scroll = ScrollController();
  final _sections = <DateTime, GlobalKey>{};
  DateTime? _shownWeek;
  bool _jumping = false;
  Map<DateTime, List<CalendarEvent>> _groups = {};

  List<EventCursor> get stops => [
    for (final MapEntry(key: day, value: items) in _groups.entries) ...[
      for (final event in items.take(_DayEventsState._pageSize))
        (day: day, key: eventKey(event)),
      if (items.length > _DayEventsState._pageSize)
        (day: day, key: _moreKey(day)),
    ],
  ];

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_trackWeek);
    _scrollTo(widget.selected);
  }

  @override
  void didUpdateWidget(AgendaView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.navigation != oldWidget.navigation ||
        widget.first != oldWidget.first ||
        (oldWidget.events.isEmpty && widget.events.isNotEmpty)) {
      _shownWeek = null;
      _scrollTo(widget.selected);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void stepWeek(int delta) {
    final first = _shownWeek ?? widget.first;
    final weekdayOffset = (widget.selected.weekday - first.weekday) % 7;
    widget.onSelect(shiftDays(first, delta * 7 + weekdayOffset));
  }

  void _scrollTo(DateTime day) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final section = _sections[day]?.currentContext;
      if (section == null) return;
      _jumping = true;
      Scrollable.ensureVisible(section);
      _jumping = false;
      final week = weekOf(day, Dates(context).firstWeekday);
      if (week != _shownWeek) setState(() => _shownWeek = week);
    });
  }

  void _trackWeek() {
    if (_jumping || !_scroll.hasClients) return;
    final position = _scroll.position;
    final top = position.pixels;
    for (final entry in _sections.entries) {
      final section = entry.value.currentContext?.findRenderObject();
      if (section == null || !section.attached) continue;
      final viewport = RenderAbstractViewport.of(section);
      final end =
          viewport.getOffsetToReveal(section, 0).offset +
          (section as RenderBox).size.height;
      if (end <= top) continue;
      final week = weekOf(entry.key, Dates(context).firstWeekday);
      if (week != _shownWeek) setState(() => _shownWeek = week);
      break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final l = dates.l10n;
    final week = _shownWeek ?? widget.first;
    final groups = <DateTime, List<CalendarEvent>>{};
    for (
      var day = widget.first;
      day.isBefore(widget.last);
      day = shiftDays(day, 1)
    ) {
      final items = _eventsOnDay(widget.events, day);
      if (items.isNotEmpty || day == widget.selected) groups[day] = items;
    }
    _groups = groups;
    final keys = {
      for (final day in groups.keys) day: _sections[day] ?? GlobalKey(),
    };
    _sections
      ..clear()
      ..addAll(keys);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9),
          child: Row(
            children: [
              IconButton(
                tooltip: withKeys(l.previousWeek, '←'),
                onPressed: () => stepWeek(-1),
                icon: const Icon(Icons.chevron_left),
              ),
              IconButton(
                tooltip: withKeys(l.nextWeek, '→'),
                onPressed: () => stepWeek(1),
                icon: const Icon(Icons.chevron_right),
              ),
              Expanded(
                child: Text(
                  [
                    if (dates.weekNumbers)
                      l.weekNumberLabel(dates.weekNumber(week)),
                    dates.period(week, shiftDays(week, 6)),
                  ].join(' · '),
                  textAlign: TextAlign.center,
                ),
              ),
              IconButton(
                tooltip: widget.collapsed
                    ? l.expandAgendaWeek
                    : l.collapseAgendaWeek,
                onPressed: widget.onToggle,
                icon: Icon(
                  widget.collapsed ? Icons.expand_more : Icons.expand_less,
                ),
              ),
            ],
          ),
        ),
        if (!widget.collapsed)
          Padding(
            key: const Key('agenda-week-days'),
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
            child: Row(
              children: [
                for (var i = 0; i < 7; i++)
                  Expanded(child: _weekDay(context, dates, shiftDays(week, i))),
              ],
            ),
          ),
        const Divider(height: 1, color: rule),
        Expanded(
          child: Scrollbar(
            controller: _scroll,
            child: SingleChildScrollView(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(25, 0, 25, 20),
              // Arrows and Tab move through the list, so its rows stay out of the Tab order.
              child: ExcludeFocusTraversal(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final MapEntry(key: day, value: items)
                        in groups.entries)
                      Padding(
                        key: keys[day],
                        padding: const EdgeInsets.only(bottom: 15),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(0, 13, 0, 7),
                              child: Text(
                                day == widget.today ||
                                        day == shiftDays(widget.today, 1)
                                    ? '${dates.relative(day, widget.today)} · ${dates.fullDay(day)}'
                                    : dates.capitalized(dates.fullDay(day)),
                                style: Theme.of(context).textTheme.titleMedium
                                    ?.copyWith(fontWeight: FontWeight.w800),
                              ),
                            ),
                            const Divider(height: 1, color: ink),
                            if (items.isEmpty)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 10,
                                ),
                                child: Text(l.noEvents),
                              ),
                            for (final event in items.take(
                              _DayEventsState._pageSize,
                            ))
                              Builder(
                                builder: (anchor) => Column(
                                  children: [
                                    EventRow(
                                      event,
                                      showEnd: true,
                                      focusNode: _cursorNode(
                                        widget.cursor,
                                        widget.cursorNode,
                                        eventKey(event),
                                        (cursorDay) => cursorDay == day,
                                      ),
                                      onPressed: () =>
                                          widget.onEvent(anchor, event),
                                    ),
                                    const Divider(height: 1),
                                  ],
                                ),
                              ),
                            if (items.length > _DayEventsState._pageSize)
                              _MoreButton(
                                day: day,
                                events: () => items,
                                onEvent: widget.onEvent,
                                focusNode: _cursorNode(
                                  widget.cursor,
                                  widget.cursorNode,
                                  _moreKey(day),
                                  (cursorDay) => cursorDay == day,
                                ),
                                child: Text(
                                  '+${items.length - _DayEventsState._pageSize}',
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _weekDay(BuildContext context, Dates dates, DateTime day) {
    final current = day == widget.today;
    final selected = day == widget.selected;
    return Semantics(
      selected: selected,
      child: Tooltip(
        message: dates.fullDay(day),
        child: TextButton(
          onPressed: () => widget.onSelect(day),
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 3),
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            foregroundColor: selected ? Colors.white : ink,
            backgroundColor: selected ? ink : null,
            side: current ? const BorderSide(color: ink) : BorderSide.none,
          ),
          child: Column(
            children: [
              Text(dates.capitalized(dates.weekday(day))),
              Text(
                '${day.day}',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
