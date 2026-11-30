import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';

import '../core/calendar.dart';
import '../core/calendar_time.dart';
import '../core/event_edit.dart';
import 'event_popover.dart';
import 'presentation.dart';

typedef CreateOnGrid = void Function(
  BuildContext anchor,
  EventTimes times,
  Offset location,
);

typedef MoveOnGrid = void Function(
  CalendarEvent event,
  DateTime when, {
  required bool dateOnly,
});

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

class MonthView extends StatefulWidget {
  const MonthView({
    super.key,
    required this.first,
    required this.selected,
    required this.today,
    required this.events,
    required this.onSelect,
    required this.onEvent,
    this.onCreate,
    this.onEdit,
    this.onMove,
  });

  final DateTime first;
  final DateTime selected;
  final DateTime today;
  final List<CalendarEvent> events;
  final ValueChanged<DateTime> onSelect;
  final EventTap onEvent;
  final CreateOnGrid? onCreate;
  final MoveOnGrid? onMove;
  final ValueChanged<CalendarEvent>? onEdit;

  @override
  State<MonthView> createState() => _MonthViewState();
}

class _MonthViewState extends State<MonthView> {
  DateTime? _dragStart;
  DateTime? _dragEnd;
  Offset? _dragLocation;

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final first = widget.first;
    final create = widget.onCreate;
    return LayoutBuilder(
      builder: (context, size) {
        final headingHeight = scaledExtent(context, 38);
        final gutter = dates.weekNumbers ? scaledExtent(context, 32) : 0.0;
        final rowHeight = math.max(
          scaledExtent(context, 80),
          (size.maxHeight - headingHeight) / 6,
        );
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
              child: SingleChildScrollView(
                child: Builder(
                  builder: (grid) {
                    final width = (size.maxWidth - gutter) / 7;
                    DateTime at(Offset point) => shiftDays(
                      first,
                      (point.dy ~/ rowHeight).clamp(0, 5) * 7 +
                          ((point.dx - gutter) ~/ width).clamp(0, 6),
                    );
                    void open(DateTime start, DateTime end, Offset location) {
                      final backwards = end.isBefore(start);
                      create?.call(
                        grid,
                        EventTimes(
                          backwards ? end : start,
                          shiftDays(backwards ? start : end, 1),
                          allDay: true,
                        ),
                        location,
                      );
                    }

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
                      child: Column(
                        children: [
                          for (var week = 0; week < 6; week++)
                            SizedBox(
                              height: rowHeight,
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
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
                                      events: widget.events,
                                      onEvent: widget.onEvent,
                                      onSelect: widget.onSelect,
                                      onEdit: widget.onEdit,
                                      canDrag: widget.onMove != null,
                                      drag: _dragStart == null
                                          ? null
                                          : (_dragStart!, _dragEnd!),
                                      onEmpty: create == null
                                          ? null
                                          : (day, point) =>
                                                open(day, day, point),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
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

({List<_StripItem> items, List<int> counts}) _lanes(
  DateTime first,
  List<CalendarEvent> events,
  int limit,
) {
  final days = List.generate(7, (i) => shiftDays(first, i));
  final items = <_StripItem>[];
  final counts = List.filled(7, 0);
  final lanes = <int>[];
  final ordered = [...events]
    ..sort((a, b) {
      if (spansDays(a) != spansDays(b)) return spansDays(a) ? -1 : 1;
      return a.start.compareTo(b.start);
    });
  for (final event in ordered) {
    final from = days.indexWhere((day) => onDay(event, day));
    if (from < 0) continue;
    final to = days.lastIndexWhere((day) => onDay(event, day));
    for (var i = from; i <= to; i++) {
      counts[i]++;
    }
    final mask = ((1 << (to - from + 1)) - 1) << from;
    var lane = lanes.indexWhere((occupied) => occupied & mask == 0);
    if (lane < 0) {
      if (lanes.length == limit) continue;
      lane = lanes.length;
      lanes.add(0);
    }
    lanes[lane] |= mask;
    items.add(_StripItem(event, from, to, lane));
  }
  return (items: items, counts: counts);
}

class _DayStrip extends StatelessWidget {
  const _DayStrip({
    required this.first,
    required this.today,
    required this.selected,
    required this.events,
    required this.onEvent,
    this.onSelect,
    this.onEdit,
    this.onEmpty,
    this.drag,
    this.canDrag = false,
  });

  final DateTime first;
  final DateTime today;
  final DateTime selected;
  final List<CalendarEvent> events;
  final EventTap onEvent;
  final ValueChanged<DateTime>? onSelect;
  final ValueChanged<CalendarEvent>? onEdit;
  final void Function(DateTime, Offset)? onEmpty;
  final (DateTime, DateTime)? drag;
  final bool canDrag;

  @override
  Widget build(BuildContext context) {
    final month = onSelect != null;
    final dates = Dates(context);
    final header = month ? scaledExtent(context, 32) : 6.0;
    return LayoutBuilder(
      builder: (context, size) {
        final width = size.maxWidth / 7;
        final narrow = month && width < scaledExtent(context, 70);
        final itemHeight = scaledExtent(context, narrow ? 31 : 24);
        final lastLane = ((size.maxHeight - header - 5) ~/ itemHeight).clamp(
          1,
          8,
        );
        final (:items, :counts) = _lanes(first, events, lastLane);
        final overflow =
            counts.reduce((a, b) => a + b) >
            items.fold(0, (sum, item) => sum + item.to - item.from + 1);
        final visible = overflow && lastLane > 1 ? lastLane - 1 : lastLane;
        for (final item in items.where((item) => item.lane < visible)) {
          for (var i = item.from; i <= item.to; i++) {
            counts[i]--;
          }
        }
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
                        onSelect: onSelect,
                        onEmpty: onEmpty,
                        drag: drag,
                      ),
                    ),
                ],
              ),
            ),
            for (final item in items.where((item) => item.lane < visible))
              Positioned(
                top: header + item.lane * itemHeight,
                left: item.from * width + 4,
                width: (item.to - item.from + 1) * width - 8,
                height: itemHeight - 2,
                child: EventChip(
                  item.event,
                  onTap: onEvent,
                  canDrag: canDrag,
                  bar: spansDays(item.event),
                  showTime: !item.event.allDay,
                ),
              ),
            if (overflow)
              for (var i = 0; i < 7; i++)
                if (counts[i] case final more when more > 0)
                  Positioned(
                    left: i * width + 5,
                    bottom: 2,
                    width: width - 10,
                    height: scaledExtent(context, lastLane == 1 ? 18 : 23),
                    child: Builder(
                      builder: (anchor) => TextButton(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          minimumSize: Size.zero,
                          alignment: Alignment.centerLeft,
                          backgroundColor: Colors.white,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          textStyle: controlText(context, 13, FontWeight.w700),
                        ),
                        onPressed: () => calendarPopover(
                          anchor,
                          _DayEvents(
                            day: shiftDays(first, i),
                            today: today,
                            onEdit: onEdit,
                            events: events
                                .where(
                                  (event) => onDay(event, shiftDays(first, i)),
                                )
                                .toList(),
                          ),
                        ),
                        child: Text(
                          '+$more',
                          semanticsLabel:
                              '${dates.fullDay(shiftDays(first, i))}, +$more',
                        ),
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
    this.onSelect,
    this.onEmpty,
    this.drag,
  });

  final DateTime day;
  final DateTime today;
  final DateTime selected;
  final ValueChanged<DateTime>? onSelect;
  final void Function(DateTime, Offset)? onEmpty;
  final (DateTime, DateTime)? drag;

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final current = day == today;
    final active = day == selected;
    final outside = day.month != selected.month;
    final dragging =
        drag != null &&
        !(day.isBefore(drag!.$1) && day.isBefore(drag!.$2)) &&
        !(day.isAfter(drag!.$1) && day.isAfter(drag!.$2));
    final background = DecoratedBox(
      decoration: BoxDecoration(
        color: dragging
            ? rule
            : onSelect == null || current
            ? Colors.white
            : active
            ? rule
            : Colors.white,
        border: const Border(
          top: BorderSide(color: rule),
          right: BorderSide(color: rule),
        ),
      ),
      child: onSelect == null
          ? null
          : Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(5, 3, 0, 0),
                child: TextButton(
                  onPressed: () => onSelect!(day),
                  style: TextButton.styleFrom(
                    foregroundColor: current
                        ? Colors.white
                        : outside
                        ? secondaryInk
                        : ink,
                    backgroundColor: current ? ink : null,
                    side: active && !current
                        ? const BorderSide(color: ink)
                        : BorderSide.none,
                    minimumSize: Size(
                      scaledExtent(context, 28),
                      scaledExtent(context, 26),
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

class _DayEvents extends StatefulWidget {
  const _DayEvents({
    required this.day,
    required this.today,
    required this.events,
    this.onEdit,
  });

  final DateTime day;
  final DateTime today;
  final List<CalendarEvent> events;
  final ValueChanged<CalendarEvent>? onEdit;

  @override
  State<_DayEvents> createState() => _DayEventsState();
}

class _DayEventsState extends State<_DayEvents> {
  CalendarEvent? _selected;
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
    if (_selected case final event?) {
      return EventDetails(event, widget.today, onEdit: widget.onEdit);
    }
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
                  tooltip: dates.l10n.close,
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
          for (final event in widget.events.getRange(first, last))
            EventRow(event, onPressed: () => setState(() => _selected = event)),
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
    this.onCreate,
    this.onEdit,
    this.onMove,
  });

  final DateTime first;
  final DateTime selected;
  final DateTime now;
  final List<CalendarEvent> events;
  final EventTap onEvent;
  final CreateOnGrid? onCreate;
  final MoveOnGrid? onMove;
  final ValueChanged<CalendarEvent>? onEdit;

  @override
  State<WeekView> createState() => _WeekViewState();
}

class _WeekViewState extends State<WeekView> {
  late final ScrollController _scroll;
  double? _hour;
  int? _dragStart;
  int? _dragEnd;
  Offset? _dragLocation;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final hour = scaledExtent(context, 54);
    final previous = _hour;
    _hour = hour;
    if (previous == null) {
      _scroll = ScrollController(initialScrollOffset: hour * 7.5);
    } else if (previous != hour && _scroll.hasClients) {
      final hours = _scroll.offset / previous;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) {
          _scroll.jumpTo(
            (hours * hour).clamp(0.0, _scroll.position.maxScrollExtent),
          );
        }
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  (int, int)? _slots(int day) {
    if (_dragStart == null || _dragEnd == null) return null;
    final first = math.max(0, math.min(_dragStart!, _dragEnd!) - day * 48);
    final last = math.min(47, math.max(_dragStart!, _dragEnd!) - day * 48);
    return first <= last ? (first * 30, (last + 1) * 30) : null;
  }

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final today = dayOf(widget.now);
    final hourHeight = _hour!;
    final gutter = scaledExtent(
      context,
      dates.clockFormat.pattern!.contains('a') ? 86 : 64,
    );
    final days = List.generate(7, (i) => shiftDays(widget.first, i));
    final bars = widget.events.where(spansDays).toList();
    final barHeight =
        (12 +
                scaledExtent(context, 24) *
                    (_lanes(widget.first, bars, 3).items.fold(
                      0,
                      (count, item) => math.max(count, item.lane + 1),
                    )).clamp(0, 3))
            .toDouble();
    return Column(
      children: [
        SizedBox(
          height: scaledExtent(context, 46),
          child: Row(
            children: [
              SizedBox(width: gutter),
              for (final day in days)
                Expanded(
                  child: Container(
                    alignment: Alignment.center,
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
        if (bars.isNotEmpty)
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
                      style: const TextStyle(fontSize: 12, color: secondaryInk),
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
                        onEvent: widget.onEvent,
                        onEdit: widget.onEdit,
                        canDrag: widget.onMove != null,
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
          child: Scrollbar(
            controller: _scroll,
            child: SingleChildScrollView(
              controller: _scroll,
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
                                day: days[i],
                                selection: _slots(i),
                                canDrag: widget.onMove != null,
                                now: widget.now,
                                events: widget.events.where(
                                  (event) =>
                                      !spansDays(event) &&
                                      onDay(event, days[i]),
                                ),
                                onEvent: widget.onEvent,
                                onEdit: widget.onEdit,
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
        ),
      ],
    );
  }
}

class _TimedItem {
  _TimedItem(this.event, DateTime day)
    : start = dayOf(event.start) == day ? _minute(event.start) : 0,
      end = dayOf(event.end) == day ? _minute(event.end) : 1440;

  final CalendarEvent event;
  final int start;
  final int end;
  int lane = 0;
  int lanes = 1;

  int get layoutEnd => math.min(1440, math.max(end, start + 24));

  static int _minute(DateTime date) => date.hour * 60 + date.minute;
}

({List<_TimedItem> items, Map<int, int> overflow}) _timedLanes(
  Iterable<CalendarEvent> events,
  DateTime day,
  int maxLanes,
) {
  final ordered = events.map((event) => _TimedItem(event, day)).toList()
    ..sort((a, b) => a.start.compareTo(b.start));
  final items = <_TimedItem>[];
  final overflow = <int, int>{};
  final ends = <int>[];
  var blockStart = 0;
  var blockEnd = 0;
  for (final item in ordered) {
    if (item.start >= blockEnd && ends.isNotEmpty) {
      for (var j = blockStart; j < items.length; j++) {
        items[j].lanes = ends.length;
      }
      ends.clear();
      blockStart = items.length;
    }
    final lane = ends.indexWhere((end) => end <= item.start);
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
    required this.day,
    required this.now,
    required this.events,
    required this.onEvent,
    this.selection,
    this.onEdit,
    this.canDrag = false,
  });

  final double hourHeight;
  final DateTime day;
  final DateTime now;
  final Iterable<CalendarEvent> events;
  final EventTap onEvent;
  final ValueChanged<CalendarEvent>? onEdit;
  final (int, int)? selection;
  final bool canDrag;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, size) {
        final width = size.maxWidth;
        final (:items, :overflow) = _timedLanes(events, day, 3);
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
                top: y(item.start) + 1,
                width: math.max(1, eventWidth / item.lanes - 4),
                height: math.max(
                  scaledExtent(context, 18),
                  y(item.layoutEnd - item.start) - 2,
                ),
                child: EventChip(
                  item.event,
                  onTap: onEvent,
                  bar: true,
                  showTime: true,
                  vertical: true,
                  canDrag: canDrag,
                ),
              ),
            for (final MapEntry(key: hour, value: count) in overflow.entries)
              Positioned(
                left: eventWidth,
                right: 1,
                top: y(hour * 60) + 1,
                child: Builder(
                  builder: (anchor) => TextButton(
                    style: TextButton.styleFrom(
                      backgroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 1),
                      minimumSize: Size(0, scaledExtent(context, 20)),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () => calendarPopover(
                      anchor,
                      _DayEvents(
                        day: day,
                        today: dayOf(now),
                        onEdit: onEdit,
                        events: events.toList(),
                      ),
                    ),
                    child: FittedBox(child: Text('+$count')),
                  ),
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

  @override
  State<AgendaView> createState() => AgendaViewState();
}

class AgendaViewState extends State<AgendaView> {
  final _scroll = ScrollController();
  final _sections = <DateTime, GlobalKey>{};
  DateTime? _shownWeek;
  bool _jumping = false;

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
        widget.first != oldWidget.first) {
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
      final items = widget.events.where((event) => onDay(event, day)).toList();
      if (items.isNotEmpty || day == widget.selected) groups[day] = items;
    }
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
                tooltip: l.previousWeek,
                onPressed: () => stepWeek(-1),
                icon: const Icon(Icons.chevron_left),
              ),
              IconButton(
                tooltip: l.nextWeek,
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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final MapEntry(key: day, value: items) in groups.entries)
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
                              padding: const EdgeInsets.symmetric(vertical: 10),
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
                                    onPressed: () =>
                                        widget.onEvent(anchor, event),
                                  ),
                                  const Divider(height: 1),
                                ],
                              ),
                            ),
                          if (items.length > _DayEventsState._pageSize)
                            Builder(
                              builder: (anchor) => TextButton(
                                onPressed: () => calendarPopover(
                                  anchor,
                                  _DayEvents(
                                    day: day,
                                    today: widget.today,
                                    events: items,
                                  ),
                                ),
                                child: Text(
                                  '+${items.length - _DayEventsState._pageSize}',
                                ),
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
