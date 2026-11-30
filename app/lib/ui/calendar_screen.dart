import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../core/calendar.dart';
import '../core/calendar_time.dart';
import '../core/event_index.dart';
import 'calendar_views.dart';
import 'event_popover.dart';
import 'presentation.dart';

enum SyncStatus { idle, busy, done, error }

enum CalendarView { month, week, agenda }

class CalendarScreen extends StatefulWidget {
  const CalendarScreen({
    super.key,
    required this.index,
    required this.calendars,
    required this.sync,
    required this.toggleCalendar,
    required this.openAccount,
    this.now = DateTime.now,
    this.status = SyncStatus.idle,
    this.statusDetail,
    this.notice,
  });

  final EventIndex index;
  final List<CalendarInfo> calendars;
  final VoidCallback sync;
  final void Function(Uri calendar, bool visible) toggleCalendar;
  final VoidCallback openAccount;
  final DateTime Function() now;
  final SyncStatus status;
  final String? statusDetail;
  final String? notice;

  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends State<CalendarScreen> {
  late DateTime _selected = _today;
  DateTime get _now => widget.index.displayTime(widget.now());
  DateTime get _today => dayOf(_now);
  final _menu = MenuController();
  CalendarView _view = CalendarView.month;
  bool _sidebar = true;
  Timer? _clock;
  (EventIndex, DateTime, DateTime)? _eventRange;
  List<CalendarEvent> _visibleEvents = [];

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(minutes: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  void _select(DateTime date) => setState(() => _selected = date);
  void _setView(CalendarView view) => setState(() => _view = view);
  void _toggleSidebar() => setState(() => _sidebar = !_sidebar);
  void _toggleMenu() => _menu.isOpen ? _menu.close() : _menu.open();

  void _stepView(int offset) => _setView(
    CalendarView.values[(_view.index + offset) % CalendarView.values.length],
  );

  void _stepPeriod(int offset) {
    if (_view == CalendarView.month) {
      final first = DateTime.utc(_selected.year, _selected.month + offset);
      final days = DateTime.utc(first.year, first.month + 1, 0).day;
      _select(shiftDays(first, math.min(_selected.day, days) - 1));
    } else {
      _select(
        shiftDays(_selected, offset * (_view == CalendarView.week ? 7 : 30)),
      );
    }
  }

  void _stepDay(int offset) {
    if (_view == CalendarView.month) _select(shiftDays(_selected, offset));
  }

  void _openEvent(BuildContext anchor, CalendarEvent event) =>
      unawaited(calendarPopover(anchor, EventDetails(event, _today)));

  Future<void> _search() async {
    final result = await showGeneralDialog<CalendarEvent>(
      context: context,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.transparent,
      transitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 75, 18, 18),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 590, maxHeight: 520),
            child: OutlinedPanel(
              child: _Search(
                key: const Key('calendar-search-panel'),
                index: widget.index,
                today: _today,
              ),
            ),
          ),
        ),
      ),
    );
    if (mounted && result != null) _select(dayOf(result.start));
  }

  void _dialog(String title, Widget content) => unawaited(
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: const Color(0x24000000),
      transitionDuration: Duration.zero,
      pageBuilder: (context, _, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(25),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 545),
            child: OutlinedPanel(
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(22, 10, 12, 22),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              title,
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                          ),
                          IconButton(
                            tooltip: Dates(context).l10n.close,
                            icon: const Icon(Icons.close),
                            onPressed: () => Navigator.pop(context),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      content,
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  void _showShortcuts(Dates dates) {
    final l = dates.l10n;
    final entries = [
      (l.menu, 'F10'),
      (l.sidebar, 'F9'),
      (l.sync, 'F5 / Ctrl+R'),
      (l.close, 'Ctrl+Q / Ctrl+W'),
      (l.search, 'Ctrl+F'),
      (l.shortcuts, 'Ctrl+?'),
      (l.previous, 'Alt+← / Page Up'),
      (l.next, 'Alt+→ / Page Down'),
      (l.today, 'Alt+↓ / Ctrl+T / Home'),
      (l.changeViews, 'Ctrl+Page Up / Ctrl+Page Down'),
      ('${l.month} / ${l.week} / ${l.agenda}', 'Alt+1 / Alt+2 / Alt+3'),
      (l.changeDays, '↑ ↓ ← →'),
    ];
    _dialog(
      l.shortcuts,
      Column(
        children: [
          for (final (label, key) in entries)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                children: [
                  Expanded(child: Text(label)),
                  Flexible(
                    child: Text(
                      key,
                      textAlign: TextAlign.right,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final l = dates.l10n;
    final (first, last) = switch (_view) {
      CalendarView.month => switch (weekOf(
        DateTime.utc(_selected.year, _selected.month),
        dates.firstWeekday,
      )) {
        final first => (first, shiftDays(first, 42)),
      },
      CalendarView.week => switch (weekOf(_selected, dates.firstWeekday)) {
        final first => (first, shiftDays(first, 7)),
      },
      CalendarView.agenda => (_selected, shiftDays(_selected, 30)),
    };
    final range = (widget.index, first, last);
    if (_eventRange != range) {
      _eventRange = range;
      _visibleEvents = widget.index.between(first, last);
    }
    final period = _view == CalendarView.month
        ? dates.capitalized(dates.monthYear(_selected))
        : '${dates.shortDay(first)} – ${dates.shortDay(shiftDays(last, -1))} ${shiftDays(last, -1).year}';

    final view = switch (_view) {
      CalendarView.month => MonthView(
        first: first,
        selected: _selected,
        today: _today,
        events: _visibleEvents,
        onSelect: _select,
        onEvent: _openEvent,
      ),
      CalendarView.week => WeekView(
        first: first,
        selected: _selected,
        now: _now,
        events: _visibleEvents,
        onEvent: _openEvent,
      ),
      CalendarView.agenda => AgendaView(
        first: first,
        last: last,
        today: _today,
        events: _visibleEvents,
        onEvent: _openEvent,
      ),
    };
    final sidebar = _sidebar
        ? SizedBox(
            key: const Key('calendar-sidebar'),
            width: 246,
            child: _Sidebar(
              selected: _selected,
              today: _today,
              calendars: widget.calendars,
              onSelect: _select,
              onToggle: widget.toggleCalendar,
            ),
          )
        : null;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.f10): _toggleMenu,
        const SingleActivator(LogicalKeyboardKey.f9): _toggleSidebar,
        const SingleActivator(LogicalKeyboardKey.f5): widget.sync,
        const SingleActivator(LogicalKeyboardKey.keyR, control: true):
            widget.sync,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): _search,
        const SingleActivator(
          LogicalKeyboardKey.slash,
          control: true,
          shift: true,
        ): () =>
            _showShortcuts(dates),
        const SingleActivator(LogicalKeyboardKey.question, control: true): () =>
            _showShortcuts(dates),
        const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): () =>
            _stepPeriod(-1),
        const SingleActivator(LogicalKeyboardKey.pageUp): () => _stepPeriod(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true): () =>
            _stepPeriod(1),
        const SingleActivator(LogicalKeyboardKey.pageDown): () =>
            _stepPeriod(1),
        const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true): () =>
            _select(_today),
        const SingleActivator(LogicalKeyboardKey.keyT, control: true): () =>
            _select(_today),
        const SingleActivator(LogicalKeyboardKey.home): () => _select(_today),
        const SingleActivator(LogicalKeyboardKey.pageUp, control: true): () =>
            _stepView(-1),
        const SingleActivator(LogicalKeyboardKey.pageDown, control: true): () =>
            _stepView(1),
        const SingleActivator(LogicalKeyboardKey.digit1, alt: true): () =>
            _setView(CalendarView.month),
        const SingleActivator(LogicalKeyboardKey.digit2, alt: true): () =>
            _setView(CalendarView.week),
        const SingleActivator(LogicalKeyboardKey.digit3, alt: true): () =>
            _setView(CalendarView.agenda),
        if (_view == CalendarView.month) ...{
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
              _stepDay(-1),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
              _stepDay(1),
          const SingleActivator(LogicalKeyboardKey.arrowUp): () => _stepDay(-7),
          const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
              _stepDay(7),
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: Column(
            children: [
              LayoutBuilder(
                builder: (context, size) {
                  final compact = size.maxWidth < 900;
                  final navigation = Row(
                    children: [
                      _icon(
                        l.sidebar,
                        Icons.view_sidebar_outlined,
                        _toggleSidebar,
                        selected: _sidebar,
                      ),
                      const SizedBox(width: 10),
                      OutlinedButton(
                        onPressed: () => _select(_today),
                        child: Text(l.today),
                      ),
                      const SizedBox(width: 8),
                      _icon(
                        l.previous,
                        Icons.chevron_left,
                        () => _stepPeriod(-1),
                      ),
                      _icon(l.next, Icons.chevron_right, () => _stepPeriod(1)),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Text(
                          period,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.headlineSmall
                              ?.copyWith(
                                fontSize: compact ? 20 : 24,
                                fontWeight: FontWeight.w800,
                              ),
                        ),
                      ),
                    ],
                  );
                  final trailing = Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _SyncIndicator(
                        status: widget.status,
                        onPressed: widget.sync,
                        compact: compact,
                      ),
                      const SizedBox(width: 6),
                      _icon(l.search, Icons.search, _search),
                      MenuAnchor(
                        controller: _menu,
                        style: MenuStyle(
                          backgroundColor: const WidgetStatePropertyAll(
                            Colors.white,
                          ),
                          elevation: const WidgetStatePropertyAll(0),
                          side: const WidgetStatePropertyAll(
                            BorderSide(color: ink),
                          ),
                          shape: WidgetStatePropertyAll(
                            RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(5),
                            ),
                          ),
                        ),
                        menuChildren: [
                          MenuItemButton(
                            onPressed: widget.sync,
                            leadingIcon: const Icon(Icons.sync),
                            child: Text(l.sync),
                          ),
                          MenuItemButton(
                            onPressed: widget.openAccount,
                            leadingIcon: const Icon(Icons.person_outline),
                            child: Text(l.account),
                          ),
                          MenuItemButton(
                            onPressed: () => _showShortcuts(dates),
                            leadingIcon: const Icon(Icons.keyboard_outlined),
                            child: Text(l.shortcuts),
                          ),
                          MenuItemButton(
                            onPressed: () =>
                                _dialog(l.about, Text(l.aboutBody)),
                            leadingIcon: const Icon(Icons.info_outline),
                            child: Text(l.about),
                          ),
                        ],
                        builder: (_, _, _) =>
                            _icon(l.menu, Icons.menu, _toggleMenu),
                      ),
                    ],
                  );
                  final switcher = _ViewSwitcher(
                    current: _view,
                    onSelect: _setView,
                  );
                  return Container(
                    padding: const EdgeInsets.fromLTRB(14, 9, 14, 9),
                    decoration: const BoxDecoration(
                      border: Border(bottom: BorderSide(color: ink)),
                    ),
                    child: compact
                        ? Column(
                            children: [
                              navigation,
                              const SizedBox(height: 5),
                              Row(
                                children: [
                                  Expanded(child: switcher),
                                  trailing,
                                ],
                              ),
                            ],
                          )
                        : Row(
                            children: [
                              Expanded(child: navigation),
                              switcher,
                              const SizedBox(width: 22),
                              trailing,
                            ],
                          ),
                  );
                },
              ),
              if (widget.statusDetail case final detail?)
                _Notice(Icons.sync_problem, detail),
              if (widget.notice case final notice?)
                _Notice(Icons.schedule, notice),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, size) => size.maxWidth >= 820
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            ?sidebar,
                            Expanded(child: view),
                          ],
                        )
                      : Stack(
                          children: [
                            Positioned.fill(child: view),
                            if (sidebar != null)
                              Positioned(
                                top: 0,
                                bottom: 0,
                                left: 0,
                                child: sidebar,
                              ),
                          ],
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _icon(
    String tooltip,
    IconData icon,
    VoidCallback onPressed, {
    bool selected = false,
  }) => IconButton(
    onPressed: onPressed,
    tooltip: tooltip,
    isSelected: selected,
    style: IconButton.styleFrom(
      foregroundColor: ink,
      backgroundColor: selected ? wash : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      minimumSize: const Size(36, 36),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    icon: Icon(icon, size: 21),
  );
}

class _Notice extends StatelessWidget {
  const _Notice(this.icon, this.text);

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    decoration: const BoxDecoration(
      color: wash,
      border: Border(bottom: BorderSide(color: rule)),
    ),
    padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
    child: Row(
      children: [
        Icon(icon, size: 19),
        const SizedBox(width: 8),
        Expanded(child: Text(text)),
      ],
    ),
  );
}

class _SyncIndicator extends StatelessWidget {
  const _SyncIndicator({
    required this.status,
    required this.onPressed,
    required this.compact,
  });

  final SyncStatus status;
  final VoidCallback onPressed;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final l = Dates(context).l10n;
    final (icon, label) = switch (status) {
      SyncStatus.idle => (Icons.sync, l.sync),
      SyncStatus.busy => (Icons.sync, l.syncing),
      SyncStatus.done => (Icons.cloud_done_outlined, l.synced),
      SyncStatus.error => (Icons.sync_problem, l.syncError),
    };
    return Semantics(
      liveRegion: true,
      child: Tooltip(
        message: label,
        child: TextButton(
          onPressed: status == SyncStatus.busy ? null : onPressed,
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            minimumSize: const Size(36, 36),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18),
              if (!compact && status != SyncStatus.idle) ...[
                const SizedBox(width: 6),
                Text(label, style: const TextStyle(fontSize: 13)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ViewSwitcher extends StatelessWidget {
  const _ViewSwitcher({required this.current, required this.onSelect});

  final CalendarView current;
  final ValueChanged<CalendarView> onSelect;

  @override
  Widget build(BuildContext context) {
    final l = Dates(context).l10n;
    return Container(
      clipBehavior: Clip.antiAlias,
      padding: const EdgeInsets.all(1),
      decoration: BoxDecoration(
        border: Border.all(color: ink),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Wrap(
        children: [
          for (final (view, label) in [
            (CalendarView.month, l.month),
            (CalendarView.week, l.week),
            (CalendarView.agenda, l.agenda),
          ])
            Semantics(
              selected: view == current,
              child: TextButton(
                onPressed: () => onSelect(view),
                style: TextButton.styleFrom(
                  shape: const RoundedRectangleBorder(),
                  backgroundColor: view == current ? ink : Colors.white,
                  foregroundColor: view == current ? Colors.white : ink,
                  minimumSize: const Size(60, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  textStyle: controlText(context, 14, FontWeight.w700),
                ),
                child: Text(label),
              ),
            ),
        ],
      ),
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.selected,
    required this.today,
    required this.calendars,
    required this.onSelect,
    required this.onToggle,
  });

  final DateTime selected;
  final DateTime today;
  final List<CalendarInfo> calendars;
  final ValueChanged<DateTime> onSelect;
  final void Function(Uri, bool) onToggle;

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final l = dates.l10n;
    final first = weekOf(
      DateTime.utc(selected.year, selected.month),
      dates.firstWeekday,
    );
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(right: BorderSide(color: ink)),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    dates.capitalized(dates.monthYear(selected)),
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
                IconButton(
                  tooltip: l.previous,
                  onPressed: () =>
                      onSelect(DateTime.utc(selected.year, selected.month - 1)),
                  icon: const Icon(Icons.chevron_left, size: 17),
                  visualDensity: VisualDensity.compact,
                ),
                IconButton(
                  tooltip: l.next,
                  onPressed: () =>
                      onSelect(DateTime.utc(selected.year, selected.month + 1)),
                  icon: const Icon(Icons.chevron_right, size: 17),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
            const SizedBox(height: 5),
            Row(
              children: [
                for (var i = 0; i < 7; i++)
                  Expanded(
                    child: Center(
                      child: Text(
                        dates.weekday(shiftDays(first, i)),
                        style: const TextStyle(
                          fontSize: 11,
                          color: secondaryInk,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            for (var row = 0; row < 6; row++)
              Row(
                children: [
                  for (var column = 0; column < 7; column++)
                    Expanded(
                      child: _miniDay(
                        context,
                        shiftDays(first, row * 7 + column),
                        dates,
                      ),
                    ),
                ],
              ),
            const SizedBox(height: 13),
            const Divider(color: ink),
            const SizedBox(height: 10),
            Text(
              l.calendars,
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 6),
            if (calendars.isEmpty) Text(l.noCalendars),
            for (final calendar in calendars)
              _calendarRow(calendar, l.readOnly),
          ],
        ),
      ),
    );
  }

  Widget _miniDay(BuildContext context, DateTime day, Dates dates) =>
      TextButton(
        onPressed: () => onSelect(day),
        style: TextButton.styleFrom(
          foregroundColor: day == selected
              ? Colors.white
              : day.month == selected.month
              ? ink
              : secondaryInk,
          backgroundColor: day == selected ? ink : null,
          side: day == today && day != selected
              ? const BorderSide(color: ink)
              : BorderSide.none,
          minimumSize: const Size(0, 29),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: controlText(context, 13),
        ),
        child: Text('${day.day}', semanticsLabel: dates.fullDay(day)),
      );

  Widget _calendarRow(CalendarInfo calendar, String readOnly) => TextButton(
    onPressed: () => onToggle(calendar.href, !calendar.visible),
    style: TextButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
      alignment: Alignment.centerLeft,
    ),
    child: Row(
      children: [
        Icon(
          calendar.visible
              ? Icons.check_box_outlined
              : Icons.check_box_outline_blank,
          size: 19,
        ),
        const SizedBox(width: 9),
        CalendarMarker(calendar),
        const SizedBox(width: 8),
        Expanded(child: Text(calendar.name, overflow: TextOverflow.ellipsis)),
        if (calendar.readOnly)
          Tooltip(
            message: readOnly,
            child: Icon(Icons.lock_outline, size: 14, semanticLabel: readOnly),
          ),
      ],
    ),
  );
}

class _Search extends StatefulWidget {
  const _Search({super.key, required this.index, required this.today});

  final EventIndex index;
  final DateTime today;

  @override
  State<_Search> createState() => _SearchState();
}

class _SearchState extends State<_Search> {
  List<CalendarEvent> _hits = [];
  String _term = '';

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final l = dates.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.all(13),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: l.search,
                    hintText: l.searchHint,
                    prefixIcon: const Icon(Icons.search),
                  ),
                  onChanged: (value) => setState(() {
                    _term = value.trim();
                    _hits = widget.index.search(value, widget.today);
                  }),
                  onSubmitted: (_) {
                    if (_hits.isNotEmpty) Navigator.pop(context, _hits.first);
                  },
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: l.close,
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
        ),
        if (_term.isNotEmpty && _hits.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            child: Text(l.noResults),
          ),
        if (_hits.isNotEmpty)
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: _hits.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final event = _hits[i];
                return TextButton(
                  onPressed: () => Navigator.pop(context, event),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                  ),
                  child: Row(
                    children: [
                      CalendarMarker(event.calendar),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              eventTitle(event, l),
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              dates.range(event, widget.today),
                              style: const TextStyle(color: secondaryInk),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}
