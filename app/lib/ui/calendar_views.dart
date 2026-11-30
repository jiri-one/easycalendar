import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/calendar.dart';
import '../core/calendar_time.dart';
import 'event_popover.dart';
import 'presentation.dart';

class MonthView extends StatelessWidget {
  const MonthView({
    super.key,
    required this.first,
    required this.selected,
    required this.today,
    required this.events,
    required this.onSelect,
    required this.onEvent,
  });

  final DateTime first;
  final DateTime selected;
  final DateTime today;
  final List<CalendarEvent> events;
  final ValueChanged<DateTime> onSelect;
  final EventTap onEvent;

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    return LayoutBuilder(
      builder: (context, size) {
        final rowHeight = math.max(80.0, (size.maxHeight - 38) / 6);
        return Column(
          children: [
            SizedBox(
              height: 38,
              child: Row(
                children: [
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
                child: Column(
                  children: [
                    for (var week = 0; week < 6; week++)
                      SizedBox(
                        height: rowHeight,
                        child: _DayStrip(
                          first: shiftDays(first, week * 7),
                          today: today,
                          selected: selected,
                          events: events,
                          onEvent: onEvent,
                          onSelect: onSelect,
                        ),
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

class _StripItem {
  const _StripItem(this.event, this.from, this.to, this.lane);

  final CalendarEvent event;
  final int from;
  final int to;
  final int lane;
}

List<_StripItem> _lanes(DateTime first, List<CalendarEvent> events) {
  final days = List.generate(7, (i) => shiftDays(first, i));
  final items = <_StripItem>[];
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
    final mask = ((1 << (to - from + 1)) - 1) << from;
    var lane = lanes.indexWhere((occupied) => occupied & mask == 0);
    if (lane < 0) {
      lane = lanes.length;
      lanes.add(0);
    }
    lanes[lane] |= mask;
    items.add(_StripItem(event, from, to, lane));
  }
  return items;
}

class _DayStrip extends StatelessWidget {
  const _DayStrip({
    required this.first,
    required this.today,
    required this.selected,
    required this.events,
    required this.onEvent,
    this.onSelect,
  });

  final DateTime first;
  final DateTime today;
  final DateTime selected;
  final List<CalendarEvent> events;
  final EventTap onEvent;
  final ValueChanged<DateTime>? onSelect;

  @override
  Widget build(BuildContext context) {
    final month = onSelect != null;
    final items = _lanes(first, events);
    final dates = Dates(context);
    const itemHeight = 24.0;
    final header = month ? 32.0 : 6.0;
    return LayoutBuilder(
      builder: (context, size) {
        final width = size.maxWidth / 7;
        final lastLane = ((size.maxHeight - header - 5) ~/ itemHeight).clamp(
          1,
          8,
        );
        final overflow = items.any((item) => item.lane >= lastLane);
        final visible = overflow && lastLane > 1 ? lastLane - 1 : lastLane;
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
                  bar: spansDays(item.event),
                  showTime: !item.event.allDay,
                ),
              ),
            if (overflow)
              for (var i = 0; i < 7; i++)
                if (items
                        .where(
                          (item) =>
                              item.lane >= visible &&
                              i >= item.from &&
                              i <= item.to,
                        )
                        .length
                    case final int more when more > 0)
                  Positioned(
                    left: i * width + 5,
                    bottom: 2,
                    width: width - 10,
                    height: lastLane == 1 ? 18 : 23,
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
  });

  final DateTime day;
  final DateTime today;
  final DateTime selected;
  final ValueChanged<DateTime>? onSelect;

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final current = day == today;
    final active = day == selected;
    final outside = day.month != selected.month;
    final background = DecoratedBox(
      decoration: BoxDecoration(
        color: active && !current && onSelect != null ? wash : Colors.white,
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
                    minimumSize: const Size(28, 26),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    textStyle: controlText(context, 14, FontWeight.w700),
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
            onTap: () => onSelect!(day),
            child: background,
          );
  }
}

class _DayEvents extends StatefulWidget {
  const _DayEvents({
    required this.day,
    required this.today,
    required this.events,
  });

  final DateTime day;
  final DateTime today;
  final List<CalendarEvent> events;

  @override
  State<_DayEvents> createState() => _DayEventsState();
}

class _DayEventsState extends State<_DayEvents> {
  CalendarEvent? _selected;

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    if (_selected case final event?) return EventDetails(event, widget.today);
    return SingleChildScrollView(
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
          for (final event in widget.events)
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
  });

  final DateTime first;
  final DateTime selected;
  final DateTime now;
  final List<CalendarEvent> events;
  final EventTap onEvent;

  @override
  State<WeekView> createState() => _WeekViewState();
}

class _WeekViewState extends State<WeekView> {
  static const _hour = 54.0;
  static const _gutter = 64.0;
  final _scroll = ScrollController(initialScrollOffset: _hour * 7.5);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final today = dayOf(widget.now);
    final days = List.generate(7, (i) => shiftDays(widget.first, i));
    final bars = widget.events.where(spansDays).toList();
    final barHeight =
        (12 +
                24 *
                    (_lanes(widget.first, bars).fold(
                      0,
                      (count, item) => math.max(count, item.lane + 1),
                    )).clamp(0, 3))
            .toDouble();
    return Column(
      children: [
        SizedBox(
          height: 46,
          child: Row(
            children: [
              const SizedBox(width: _gutter),
              for (final day in days)
                Expanded(
                  child: Container(
                    alignment: Alignment.center,
                    color: day == today ? ink : Colors.white,
                    child: Text(
                      '${dates.capitalized(dates.weekday(day))} ${day.day}',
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
                  width: _gutter,
                  child: Center(
                    child: Text(
                      dates.l10n.allDay,
                      style: const TextStyle(fontSize: 11, color: secondaryInk),
                    ),
                  ),
                ),
                Expanded(
                  child: _DayStrip(
                    first: widget.first,
                    today: today,
                    selected: widget.selected,
                    events: bars,
                    onEvent: widget.onEvent,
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
                height: 24 * _hour,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: _gutter,
                      child: Column(
                        children: [
                          for (var hour = 0; hour < 24; hour++)
                            SizedBox(
                              height: _hour,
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
                    for (final day in days)
                      Expanded(
                        child: _HourColumn(
                          hourHeight: _hour,
                          day: day,
                          now: widget.now,
                          events: widget.events.where(
                            (event) => !spansDays(event) && onDay(event, day),
                          ),
                          onEvent: widget.onEvent,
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

List<_TimedItem> _timedLanes(Iterable<CalendarEvent> events, DateTime day) {
  final items = events.map((event) => _TimedItem(event, day)).toList()
    ..sort((a, b) => a.start.compareTo(b.start));
  final ends = <int>[];
  var blockStart = 0;
  var blockEnd = 0;
  for (var i = 0; i < items.length; i++) {
    final item = items[i];
    if (item.start >= blockEnd && ends.isNotEmpty) {
      for (var j = blockStart; j < i; j++) {
        items[j].lanes = ends.length;
      }
      ends.clear();
      blockStart = i;
    }
    final lane = ends.indexWhere((end) => end <= item.start);
    item.lane = lane < 0 ? ends.length : lane;
    if (lane < 0) {
      ends.add(item.layoutEnd);
    } else {
      ends[lane] = item.layoutEnd;
    }
    blockEnd = ends.reduce(math.max);
  }
  for (var j = blockStart; j < items.length; j++) {
    items[j].lanes = ends.length;
  }
  return items;
}

class _HourColumn extends StatelessWidget {
  const _HourColumn({
    required this.hourHeight,
    required this.day,
    required this.now,
    required this.events,
    required this.onEvent,
  });

  final double hourHeight;
  final DateTime day;
  final DateTime now;
  final Iterable<CalendarEvent> events;
  final EventTap onEvent;

  @override
  Widget build(BuildContext context) {
    final items = _timedLanes(events, day);
    return LayoutBuilder(
      builder: (context, size) {
        final width = size.maxWidth;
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
            for (final item in items)
              Positioned(
                left: width * item.lane / item.lanes + 2,
                top: y(item.start) + 1,
                width: math.max(1, width / item.lanes - 4),
                height: math.max(18, y(item.layoutEnd - item.start) - 2),
                child: EventChip(
                  item.event,
                  onTap: onEvent,
                  bar: true,
                  showTime: true,
                  vertical: true,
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

class AgendaView extends StatelessWidget {
  const AgendaView({
    super.key,
    required this.first,
    required this.last,
    required this.today,
    required this.events,
    required this.onEvent,
  });

  final DateTime first;
  final DateTime last;
  final DateTime today;
  final List<CalendarEvent> events;
  final EventTap onEvent;

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final groups = <DateTime, List<CalendarEvent>>{};
    for (var day = first; day.isBefore(last); day = shiftDays(day, 1)) {
      final items = events.where((event) => onDay(event, day)).toList();
      if (items.isNotEmpty) groups[day] = items;
    }
    if (groups.isEmpty) return Center(child: Text(dates.l10n.noEvents));
    return ListView(
      padding: const EdgeInsets.fromLTRB(25, 16, 25, 20),
      children: [
        for (final MapEntry(key: day, value: items) in groups.entries)
          Padding(
            padding: const EdgeInsets.only(bottom: 15),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(0, 4, 0, 7),
                  child: Text(
                    day == today
                        ? '${dates.l10n.today} · ${dates.fullDay(day)}'
                        : dates.capitalized(dates.fullDay(day)),
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w800),
                  ),
                ),
                const Divider(height: 1, color: ink),
                for (final event in items)
                  Builder(
                    builder: (anchor) => Column(
                      children: [
                        EventRow(
                          event,
                          showEnd: true,
                          onPressed: () => onEvent(anchor, event),
                        ),
                        const Divider(height: 1),
                      ],
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
