import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar.dart';
import '../core/calendar_file.dart';
import '../core/calendar_preferences.dart';
import '../core/icalendar.dart';
import '../core/invitation.dart';
import '../data/event_writer.dart';
import '../platform/desktop.dart';
import '../core/calendar_time.dart';
import '../core/event_index.dart';
import '../core/event_edit.dart';
import '../core/event_mutation.dart';
import 'event_editor.dart';
import 'event_reminders.dart';
import 'calendar_views.dart';
import 'calendar_display.dart';
import 'calendar_file_dialog.dart';
import 'calendar_management.dart';
import 'settings_screen.dart';
import 'event_popover.dart';
import 'invitation_dialog.dart';
import 'presentation.dart';
import 'window_header.dart';

class CalendarEditing {
  const CalendarEditing({
    required this.create,
    required this.update,
    required this.saveDefaults,
    this.defaults = const ([], []),
    this.lastCalendar,
  });

  final Future<void> Function(EventDraft) create;
  final Future<void> Function(EventSource, EventPatch?, EditScope, bool) update;
  final Future<void> Function(List<EventAlarm>, List<EventAlarm>) saveDefaults;
  final (List<EventAlarm>, List<EventAlarm>) defaults;
  final Uri? lastCalendar;

  List<EventAlarm> alarmsFor(bool allDay) => allDay ? defaults.$2 : defaults.$1;
}

enum SyncStatus { idle, busy, done, error }

enum CalendarView { month, week, agenda }

const _headerLabelPadding = EdgeInsets.symmetric(horizontal: 12);
const _headerMenuStyle = MenuStyle(
  backgroundColor: WidgetStatePropertyAll(Colors.white),
  elevation: WidgetStatePropertyAll(0),
  side: WidgetStatePropertyAll(BorderSide(color: ink)),
  shape: WidgetStatePropertyAll(
    RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(5))),
  ),
);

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
    this.editing,
    this.invitations,
    this.importFile,
    this.exportCalendar,
    this.createCalendar,
    this.setCalendarVisibility,
    this.updateCalendar,
    this.setCalendarMarker,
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
  final CalendarEditing? editing;
  final InvitationActions? invitations;
  final Future<int> Function(
    Uri calendar,
    List<IcalComponent> objects,
    ChooseImportCollision choose,
    bool dropParticipants,
  )?
  importFile;
  final Future<CalendarInfo> Function(
    CalendarInfo calendar,
    String name,
    String? color,
  )?
  updateCalendar;
  final Future<CalendarInfo> Function(Uri calendar, String marker)?
  setCalendarMarker;
  final Future<String> Function(Uri calendar)? exportCalendar;
  final Future<CalendarInfo> Function(String name)? createCalendar;
  final Future<void> Function(Uri calendar, bool visible)?
  setCalendarVisibility;

  @override
  CalendarScreenState createState() => CalendarScreenState();
}

class CalendarScreenState extends State<CalendarScreen> {
  late DateTime _selected = _today;
  DateTime? _picked;
  DateTime get _now => widget.index.displayTime(widget.now());
  DateTime get _today => dayOf(_now);
  final _menu = MenuController();
  CalendarView _view = CalendarView.month;
  bool? _sidebar;
  bool _overlaySidebar = false;
  int _navigation = 0;
  DateTime? _selectedTime;
  final _zoomLevels = <GridZoom, int>{};
  Future<void> _preferenceWrites = Future.value();
  final _agenda = GlobalKey<AgendaViewState>();
  final _month = GlobalKey<MonthViewState>();
  final _calendarFocus = FocusNode(debugLabel: 'calendar');
  bool _agendaSaving = false;
  bool _usingFiles = false;
  Timer? _clock;
  (EventIndex, DateTime, DateTime)? _eventRange;
  List<CalendarEvent> _visibleEvents = [];
  bool _windowTruncated = false;
  final _createButton = GlobalKey();
  final _pendingChanges = <_PendingChange>[];
  final _commits = <Future<bool>>{};
  String? _operationError;

  List<CalendarInfo> get _writable => [
    for (final calendar in widget.calendars)
      if (calendar.writable) calendar,
  ];

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(minutes: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _calendarFocus.dispose();
    _clock?.cancel();
    for (final pending in _pendingChanges) {
      pending.timer.cancel();
    }
    super.dispose();
  }

  void _select(DateTime date, {DateTime? time, bool pick = false}) {
    setState(() {
      _selected = date;
      _selectedTime = time;
      if (pick) _picked = date;
      _navigation++;
    });
    // A picked day takes the keyboard back from a focused button, so Enter creates on it.
    if (pick) _calendarFocus.requestFocus();
  }

  void _pick(DateTime date) => _select(date, pick: true);

  void _goToToday() => _select(_today);

  GridZoom? get _activeZoom => switch (_view) {
    CalendarView.month => GridZoom.month,
    CalendarView.week => GridZoom.week,
    CalendarView.agenda => null,
  };

  int _zoomLevel(GridZoom grid) =>
      _zoomLevels[grid] ??
      CalendarDisplay.of(context)?.preferences.zoom(grid) ??
      grid.initial;

  bool _changeZoom(int? delta) {
    final grid = _activeZoom;
    if (grid == null) return false;
    final current = _zoomLevel(grid);
    final next = delta == null
        ? grid.initial
        : (current + delta).clamp(grid.min, grid.max);
    if (next == current) return false;
    setState(() => _zoomLevels[grid] = next);
    _savePreferences({grid.key: '$next'});
    return true;
  }

  void _savePreferences(Map<String, String> changes) {
    final save = CalendarDisplay.of(context)?.save;
    if (save == null) return;
    _preferenceWrites = _preferenceWrites.then((_) async {
      try {
        await save(changes);
      } on Exception {
        if (mounted) {
          setState(() => _operationError = Dates(context).l10n.storageError);
        }
      }
    });
  }

  Future<void> _toggleAgenda() async {
    final display = CalendarDisplay.of(context);
    final save = display?.save;
    if (save == null || _agendaSaving) return;
    _agendaSaving = true;
    try {
      await save({
        'agendaCollapsed': '${!display!.preferences.agendaCollapsed}',
      });
    } on Exception {
      if (mounted) {
        setState(() => _operationError = Dates(context).l10n.storageError);
      }
    } finally {
      _agendaSaving = false;
    }
  }

  void _setView(CalendarView view) => setState(() => _view = view);
  bool _sidebarFits(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= scaledExtent(context, 820);

  // Only the docked sidebar is saved, so a narrow window never starts with the calendar covered.
  bool _sidebarOpen(BuildContext context) => _sidebarFits(context)
      ? _sidebar ?? CalendarDisplay.of(context)?.preferences.sidebar ?? true
      : _overlaySidebar;

  void _toggleSidebar() {
    final open = !_sidebarOpen(context);
    if (!_sidebarFits(context)) {
      setState(() => _overlaySidebar = open);
      return;
    }
    setState(() => _sidebar = open);
    _savePreferences({'sidebar': '$open'});
  }

  void _toggleMenu() => _menu.isOpen ? _menu.close() : _menu.open();

  void _stepView(int offset) => _setView(
    CalendarView.values[(_view.index + offset) % CalendarView.values.length],
  );

  void _stepPeriod(int offset) {
    if (_view == CalendarView.month) {
      final first = DateTime.utc(_selected.year, _selected.month + offset);
      final days = DateTime.utc(first.year, first.month + 1, 0).day;
      _select(shiftDays(first, math.min(_selected.day, days) - 1));
    } else if (_view == CalendarView.agenda && _agenda.currentState != null) {
      _agenda.currentState!.stepWeek(offset);
    } else {
      _select(shiftDays(_selected, offset * 7));
    }
  }

  void _stepDay(int offset) {
    if (_view == CalendarView.month) _pick(shiftDays(_selected, offset));
  }

  // A focused button keeps Enter for itself, so the calendar only takes it when it has the focus.
  KeyEventResult _onCalendarKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent ||
        !node.hasPrimaryFocus ||
        (event.logicalKey != LogicalKeyboardKey.enter &&
            event.logicalKey != LogicalKeyboardKey.numpadEnter) ||
        _view != CalendarView.month ||
        widget.editing == null ||
        _writable.isEmpty) {
      return KeyEventResult.ignored;
    }
    unawaited(_createOnSelected());
    return KeyEventResult.handled;
  }

  Future<void> _createOnSelected() async {
    final day = _selected;
    _pick(day);
    // Picking may scroll the grid in a post-frame callback, so the cell settles one frame later.
    await WidgetsBinding.instance.endOfFrame;
    await WidgetsBinding.instance.endOfFrame;
    if (mounted && _selected == day) _month.currentState?.createOn(day);
  }

  void _openEvent(BuildContext anchor, CalendarEvent event) {
    final actions = widget.invitations;
    final invitation = actions == null || event.cancelled
        ? null
        : MeetingInvitation.fromEvent(event, actions.addresses);
    if (invitation == null) {
      unawaited(
        calendarPopover(
          anchor,
          EventDetails(
            event,
            _today,
            onEdit: widget.editing == null ? null : _edit,
            onExport: widget.exportCalendar == null ? null : _exportEvent,
          ),
        ),
      );
      return;
    }
    unawaited(_openInvitation(invitation, anchor: anchor, event: event));
  }

  Future<void> _openInvitation(
    MeetingInvitation message, {
    BuildContext? anchor,
    CalendarEvent? event,
  }) async {
    final lookup = widget.invitations?.find;
    if (lookup == null) return;
    final existing = message.source?.resource ?? await lookup(message);
    if (!mounted || anchor != null && !anchor.mounted) return;
    final actions = widget.invitations!;
    final view = InvitationDialog(
      message: message,
      existing: existing,
      occurrence: event,
      calendars: [
        for (final calendar in widget.calendars)
          if (existing == null
              ? calendar.writable
              : calendar.href == existing.calendar)
            calendar,
      ],
      zone: widget.index.zone,
      actions: actions,
      popover: anchor != null,
      onEdit: event == null || event.calendar.readOnly || widget.editing == null
          ? null
          : () => _edit(event),
      onExport: event == null || widget.exportCalendar == null
          ? null
          : () => _exportEvent(event),
      selected: widget.editing?.lastCalendar,
    );
    final result = anchor == null
        ? await editDialog<InvitationWrite>(context, view)
        : await calendarPopover<InvitationWrite>(anchor, view, width: 550);
    if (!mounted || result == null) return;
    await _offerReply(message, actions, result);
  }

  Future<void> _offerReply(
    MeetingInvitation message,
    InvitationActions actions,
    InvitationWrite result,
  ) async {
    final l = Dates(context).l10n;
    if (result.serverScheduled || result.reply == null) {
      await _messageDialog(
        l.meetingInvitation,
        Text(result.serverScheduled ? l.replyServerHandled : l.invitationSaved),
      );
      return;
    }
    final preferences = CalendarDisplay.of(context)?.preferences.values ?? {};
    final delivery =
        ReplyDelivery.values.asNameMap()[preferences['replyDelivery']] ??
        ReplyDelivery.ask;
    final title =
        message.event.property('SUMMARY')?.text ?? l.meetingInvitation;
    final reply = await editDialog<ReplyOutcome>(
      context,
      ReplyDialog(
        recipient: message.recipient!,
        initial: delivery,
        serverFailure: result.serverFailure,
        run: (method) => actions.deliver(
          method,
          message.recipient!,
          '${l.invitationReply} · $title',
          l.meetingInvitation,
          result.reply!,
        ),
      ),
    );
    if (!mounted) return;
    await _messageDialog(
      l.invitationReply,
      Text(switch (reply) {
        ReplyOutcome.sent => l.replySent,
        ReplyOutcome.composed => l.replyComposed,
        ReplyOutcome.saved => l.replySaved,
        ReplyOutcome.uncertain => l.replyUncertain,
        _ => l.replyNotSent,
      }),
    );
  }

  Future<void>? _fileAction;

  Future<void> importCalendar([String? dropped]) async {
    if (dropped == null && (_fileAction != null || _usingFiles)) return;
    while (_fileAction != null) {
      await _fileAction;
      if (!mounted) return;
    }
    final run = _importCalendar(dropped);
    _fileAction = run;
    try {
      await run;
    } finally {
      if (identical(_fileAction, run)) _fileAction = null;
    }
  }

  Future<void> _importCalendar(String? dropped) async {
    final save = widget.importFile;
    if (save == null) return;
    final l = Dates(context).l10n;
    _usingFiles = true;
    try {
      final filename = dropped ?? await chooseCalendarFile();
      if (filename == null || !mounted) return;
      final (:invitations, calendars: objects) = await readCalendarFile(
        filename,
      );
      if (!mounted) return;
      if (invitations.isNotEmpty) {
        for (final invitation in invitations) {
          if (!mounted) return;
          await _openInvitation(invitation);
        }
        return;
      }
      final calendars = _writable;
      if (calendars.isEmpty) {
        await _messageDialog(l.importCalendarFile, Text(l.noWritableCalendar));
        return;
      }
      final count = await editDialog<int>(
        context,
        CalendarFileDialog(
          title: l.importCalendarFile,
          action: l.importAction,
          calendars: calendars,
          selected: widget.editing?.lastCalendar,
          filename: path.basename(filename),
          run: (calendar) => save(calendar.href, objects, _chooseImport, false),
          withParticipants: importHasParticipants(objects)
              ? (calendar, drop) =>
                    save(calendar.href, objects, _chooseImport, drop)
              : null,
        ),
      );
      if (mounted && count != null) {
        await _messageDialog(
          l.importCalendarFile,
          Text(l.importCompleted(count)),
        );
      }
    } on FormatException {
      if (mounted) {
        await _messageDialog(l.importCalendarFile, Text(l.invalidCalendarFile));
      }
    } catch (error) {
      if (mounted) {
        await _messageDialog(
          l.importCalendarFile,
          Text(eventWriteError(l, error)),
        );
      }
    } finally {
      _usingFiles = false;
    }
  }

  Future<ImportChoice> _chooseImport(ImportCollision conflict) async {
    if (!mounted) return ImportChoice.skip;
    final l = Dates(context).l10n;
    return await editDialog<ImportChoice>(
          context,
          _EditChoices(
            title: '${l.importDuplicate} · ${conflict.title ?? conflict.uid}',
            choices: [
              if (conflict.canUpdate) (l.importUpdate, ImportChoice.update),
              (l.importKeepBoth, ImportChoice.keepBoth),
              (l.importSkip, ImportChoice.skip),
            ],
            cancel: false,
          ),
        ) ??
        ImportChoice.skip;
  }

  Future<bool?> _saveFile(String title, List<int> bytes) async {
    final name = title.replaceAll(RegExp(r'[/\\\x00-\x1f]'), '_').trim();
    final target = await chooseCalendarFile(
      exportName: '${name.isEmpty ? 'calendar' : name}.ics',
    );
    if (target == null) return null;
    await writeCalendarFile(target, bytes);
    return true;
  }

  Future<void> _exportEvent(CalendarEvent event) async {
    final l = Dates(context).l10n;
    try {
      await _saveFile(eventTitle(event, l), event.source!.resource.bytes);
    } on Exception {
      if (mounted) _dialog(l.exportEventFile, Text(l.storageError));
    }
  }

  Future<void> _exportCalendar() async {
    final l = Dates(context).l10n;
    if (widget.calendars.isEmpty) {
      _dialog(l.exportCalendarFile, Text(l.noCalendars));
      return;
    }
    await editDialog<bool>(
      context,
      CalendarFileDialog(
        title: l.exportCalendarFile,
        action: l.exportAction,
        calendars: widget.calendars,
        selected: widget.editing?.lastCalendar,
        run: (calendar) async {
          final data = await widget.exportCalendar!(calendar.href);
          return _saveFile(calendar.name, encodeIcalendar(data));
        },
      ),
    );
  }

  void _manageCalendars() => unawaited(
    editDialog<void>(
      context,
      CalendarManagement(
        calendars: widget.calendars,
        create: widget.createCalendar!,
        setVisible: widget.setCalendarVisibility!,
        update: widget.updateCalendar,
        setMarker: widget.setCalendarMarker,
      ),
    ),
  );

  void _createToday() {
    final anchor = _createButton.currentContext;
    if (anchor == null) return;
    final now = _now;
    final start = _today.add(
      Duration(minutes: (now.hour * 60 + now.minute) ~/ 30 * 30),
    );
    unawaited(
      _quickAdd(
        anchor,
        EventTimes(
          start,
          start.add(const Duration(minutes: 30)),
          allDay: false,
        ),
      ),
    );
  }

  void _createOnGrid(
    BuildContext anchor,
    EventTimes times,
    Offset location, {
    double anchorHeight = 0,
  }) => unawaited(_quickAdd(anchor, times, location, anchorHeight));

  Future<void> _quickAdd(
    BuildContext anchor,
    EventTimes selected, [
    Offset? location,
    double? anchorHeight,
  ]) async {
    final editing = widget.editing!;
    final l = Dates(context).l10n;
    final calendars = _writable;
    if (calendars.isEmpty) {
      _dialog(l.newEvent, Text(l.noWritableCalendar));
      return;
    }
    final calendar =
        calendars
            .where((item) => item.href == editing.lastCalendar)
            .firstOrNull ??
        calendars.first;
    final times = EventTimes(
      selected.start,
      selected.end,
      allDay: selected.allDay,
      tzid: selected.allDay ? null : widget.index.zone.name,
    );
    final initial = EventDraft(calendar: calendar.href, times: times);
    final caption = Dates(context).range(
      CalendarEvent(
        calendar: calendar,
        start: times.start,
        end: times.end,
        allDay: times.allDay,
        title: '',
      ),
      _today,
    );
    final draft = await calendarPopover<EventDraft>(
      anchor,
      QuickAdd(
        draft: initial,
        calendars: calendars,
        caption: caption,
        defaultAlarms: editing.alarmsFor(times.allDay),
        save: (draft) async {
          await editing.create(draft);
          return true;
        },
      ),
      width: 410,
      location: location,
      anchorHeight: anchorHeight,
    );
    if (!mounted || draft == null) return;
    await editDialog<void>(
      context,
      EventEditor(
        initial: draft,
        calendars: calendars,
        zone: widget.index.zone,
        alarmsFor: editing.alarmsFor,
        save: (draft) async {
          await editing.create(draft);
          return true;
        },
      ),
    );
  }

  void _edit(CalendarEvent event) {
    final source = event.source;
    final editing = widget.editing;
    if (event.calendar.readOnly || source == null || editing == null) return;
    final initial = EventDraft.forEvent(event, widget.index.zone);
    unawaited(
      editDialog<void>(
        context,
        EventEditor(
          initial: initial,
          calendars: _writable,
          zone: widget.index.zone,
          participants: source.hasParticipants,
          save: (draft) async {
            var patch = EventPatch(initial, draft);
            if (!patch.hasChanges) return true;
            final scope = await _editScope(source, patch: patch);
            if (scope == null || !mounted) return false;
            try {
              await _writeWithConflict(
                (overwrite) => editing.update(source, patch, scope, overwrite),
              );
            } on DetachedOccurrences catch (detached) {
              if (!mounted) return false;
              final l = Dates(context).l10n;
              final remove = await editDialog<bool>(
                context,
                _EditChoices<bool>(
                  title: l.detachedOccurrences(detached.count),
                  choices: [(l.removeAndSave, true)],
                ),
              );
              if (remove != true || !mounted) return false;
              patch = EventPatch(initial, draft, dropDetached: true);
              await _writeWithConflict(
                (overwrite) => editing.update(source, patch, scope, overwrite),
              );
            }
            return true;
          },
          delete: () async {
            final scope = await _editScope(source, deleting: true);
            if (scope == null || !mounted) return false;
            return _stageEventDeletion(event, source, scope, editing);
          },
        ),
      ),
    );
  }

  void _move(CalendarEvent event, DateTime when, {required bool dateOnly}) {
    final source = event.source;
    final editing = widget.editing;
    if (source == null || editing == null || event.calendar.readOnly) return;
    final systemZone = widget.index.zone;
    final draft = EventDraft.forEvent(event, systemZone);
    final original = draft.times;
    DateTime start;
    if (event.allDay) {
      start = dayOf(when);
    } else {
      final display = wallClock(event.start);
      final target = dateOnly
          ? DateTime.utc(
              when.year,
              when.month,
              when.day,
              display.hour,
              display.minute,
              display.second,
            )
          : when;
      final instant = IcalDate(
        target,
        systemZone,
        allDay: false,
      ).instant(omitGap: true);
      if (instant == null) {
        setState(() => _operationError = Dates(context).l10n.invalidSchedule);
        return;
      }
      final zone = original.location(systemZone);
      if (zone == null) {
        setState(() => _operationError = Dates(context).l10n.unsupportedEdit);
        return;
      }
      start = wallClock(tz.TZDateTime.from(instant, zone));
    }
    final shift = start.difference(original.start);
    if (shift == Duration.zero) return;
    final patch = EventPatch(
      draft,
      EventDraft(
        calendar: draft.calendar,
        title: draft.title,
        location: draft.location,
        notes: draft.notes,
        rule: draft.rule,
        alarms: draft.alarms,
        times: EventTimes(
          start,
          original.end.add(shift),
          allDay: original.allDay,
          tzid: original.tzid,
          utc: original.utc,
          zones: original.zones,
        ),
      ),
    );
    unawaited(_saveMove(source, patch, editing));
  }

  Future<void> _saveMove(
    EventSource source,
    EventPatch patch,
    CalendarEditing editing,
  ) async {
    final scope = await _editScope(source, patch: patch);
    if (scope == null || !mounted) return;
    if (source.hasParticipants) {
      final l = Dates(context).l10n;
      final confirm = await editDialog<bool>(
        context,
        _EditChoices<bool>(
          title: l.moveMeetingConfirm,
          choices: [(l.moveEvent, true)],
        ),
      );
      if (confirm != true || !mounted) return;
    }
    _stageChange(_PendingChange(source, scope, editing, patch: patch));
  }

  Future<bool> _stageEventDeletion(
    CalendarEvent event,
    EventSource source,
    EditScope scope,
    CalendarEditing editing,
  ) async {
    final actions = widget.invitations;
    final wholeSeries =
        scope == EditScope.all ||
        EventResource(
          source.resource,
          source,
          widget.index.zone,
        ).removesResource(null, scope);
    if (actions == null || scope == EditScope.following && !wholeSeries) {
      _stageChange(_PendingChange(source, scope, editing));
      return true;
    }
    final invitation = MeetingInvitation.fromEvent(
      event,
      actions.addresses,
      includeAnswered: true,
      local: widget.index.zone,
    );
    final message = wholeSeries
        ? invitation?.series
        : invitation?.atOccurrence(event, widget.index.zone);
    final attendee = message
        ?.invitees(actions.addresses)
        .where(
          (identity) =>
              identity.parameter('PARTSTAT')?.toUpperCase() == 'ACCEPTED',
        )
        .firstOrNull;
    if (message == null || attendee == null) {
      _stageChange(_PendingChange(source, scope, editing));
      return true;
    }
    final l = Dates(context).l10n;
    final send = await editDialog<bool>(
      context,
      _EditChoices<bool>(
        title: l.deleteAcceptedMeeting,
        choices: [(l.sendDecline, true), (l.deleteWithoutReply, false)],
      ),
    );
    if (send == null || !mounted) return false;
    _stageChange(
      _PendingChange(
        source,
        scope,
        editing,
        decline: send
            ? () async {
                final result = await actions.respond(
                  message,
                  InvitationAction.decline,
                  attendee,
                  source.resource.calendar,
                  source.resource,
                );
                if (mounted) await _offerReply(message, actions, result);
              }
            : null,
      ),
    );
    return true;
  }

  Future<EditScope?> _editScope(
    EventSource source, {
    EventPatch? patch,
    bool deleting = false,
  }) async {
    if (!source.recurring) return EditScope.all;
    final l = Dates(context).l10n;
    final onlyAllowed =
        patch == null ||
        (!patch.ruleChanged &&
            !patch.typeChanged &&
            patch.before.calendar == patch.after.calendar);
    return editDialog<EditScope>(
      context,
      _EditChoices<EditScope>(
        title: deleting ? l.deletingSeries : l.modifyingSeries,
        choices: [
          (l.onlyThis, onlyAllowed ? EditScope.only : null),
          (
            l.thisFollowing,
            patch?.typeChanged == true ? null : EditScope.following,
          ),
          (l.allOccurrences, EditScope.all),
        ],
      ),
    );
  }

  Future<void> _writeWithConflict(Future<void> Function(bool) write) async {
    try {
      await write(false);
    } on ResourceConflict {
      if (!mounted) return;
      final l = Dates(context).l10n;
      final overwrite = await editDialog<bool>(
        context,
        _EditChoices<bool>(
          title: l.eventConflict,
          choices: [(l.overwriteEvent, true), (l.discardChanges, false)],
          cancel: false,
        ),
      );
      if (overwrite == true) {
        await write(true);
      } else if (mounted) {
        widget.sync();
      }
    }
  }

  void _stageChange(_PendingChange pending) {
    pending.timer = Timer(
      const Duration(seconds: 6),
      () => unawaited(_commitChange(pending)),
    );
    setState(() {
      _pendingChanges.add(pending);
      _operationError = null;
    });
  }

  void _undo(_PendingChange pending) {
    pending.timer.cancel();
    setState(() => _pendingChanges.remove(pending));
  }

  Future<bool> _commitChange(_PendingChange pending) {
    pending.timer.cancel();
    final commit = _performChange(pending);
    _commits.add(commit);
    unawaited(commit.whenComplete(() => _commits.remove(commit)));
    return commit;
  }

  Future<bool> _performChange(_PendingChange pending) async {
    setState(() => pending.saving = true);
    try {
      if (pending.decline case final decline?) {
        await decline();
      } else {
        await _writeWithConflict(
          (overwrite) => pending.editing.update(
            pending.source,
            pending.patch,
            pending.scope,
            overwrite,
          ),
        );
      }
      return true;
    } catch (error) {
      if (mounted) {
        setState(
          () => _operationError = eventWriteError(Dates(context).l10n, error),
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => _pendingChanges.remove(pending));
    }
  }

  Future<bool> flushPendingDeletes() async {
    final results = await Future.wait([
      ..._commits,
      for (final pending in _pendingChanges.toList())
        if (!pending.saving) _commitChange(pending),
    ]);
    return results.every((saved) => saved);
  }

  void _openDefaults() {
    final editing = widget.editing!;
    unawaited(
      editDialog<void>(
        context,
        DefaultRemindersDialog(
          editing.defaults.$1,
          editing.defaults.$2,
          editing.saveDefaults,
        ),
      ),
    );
  }

  void _openSettings() {
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => CalendarSettingsScreen(
            openReminders: widget.editing == null ? null : _openDefaults,
            invitations: widget.invitations,
          ),
        ),
      ),
    );
  }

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
    if (mounted && result != null) {
      _select(
        dayOf(result.start),
        time: result.allDay ? null : result.start,
        pick: true,
      );
    }
  }

  void _dialog(String title, Widget content) =>
      unawaited(_messageDialog(title, content));

  Future<void> _messageDialog(String title, Widget content) =>
      showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: MaterialLocalizations.of(context)
            .modalBarrierDismissLabel,
        barrierColor: const Color(0x24000000),
        transitionDuration: Duration.zero,
        pageBuilder: (context, _, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(25),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: scaledExtent(context, 545)),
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
      );

  void _showShortcuts(Dates dates) {
    final l = dates.l10n;
    final entries = [
      (l.settings, 'Ctrl+,'),
      (l.menu, 'F10'),
      (l.sidebar, 'F9'),
      if (widget.createCalendar != null) (l.manageCalendars, 'F8'),
      (l.sync, 'F5 / Ctrl+R'),
      if (widget.editing != null) (l.newEvent, 'Ctrl+N'),
      (l.close, 'Ctrl+Q / Ctrl+W'),
      (l.search, 'Ctrl+F'),
      (l.shortcuts, 'Ctrl+?'),
      (l.previous, 'Alt+← / Page Up'),
      (l.next, 'Alt+→ / Page Down'),
      (l.today, 'Alt+↓ / Ctrl+T / Home'),
      (l.changeViews, 'Ctrl+Page Up / Ctrl+Page Down'),
      ('${l.month} / ${l.week} / ${l.agenda}', 'Alt+1 / Alt+2 / Alt+3'),
      (l.changeDays, '↑ ↓ ← →'),
      if (widget.editing != null) (l.newEventOnDay, 'Enter'),
      (l.zoomCalendar, 'Ctrl+Scroll / Ctrl++ / Ctrl+−'),
      (l.resetCalendarZoom, 'Ctrl+0'),
    ];
    _dialog(
      l.shortcuts,
      Table(
        key: const Key('shortcuts-table'),
        columnWidths: const {
          0: MinColumnWidth(IntrinsicColumnWidth(), FractionColumnWidth(0.5)),
          1: FlexColumnWidth(),
        },
        defaultVerticalAlignment: TableCellVerticalAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          for (final (label, key) in entries)
            TableRow(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(0, 5, 20, 5),
                  child: Text(label),
                ),
                Text(key, style: const TextStyle(fontWeight: FontWeight.w700)),
              ],
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final l = dates.l10n;
    final preferences = CalendarDisplay.of(context)?.preferences;
    final week = weekOf(_selected, dates.firstWeekday);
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
      CalendarView.agenda => (week, shiftDays(week, 35)),
    };
    final range = (widget.index, first, last);
    if (_eventRange != range) {
      final previous = _eventRange;
      _eventRange = range;
      final index = widget.index;
      if (index.needsWorker) {
        if (previous?.$2 != first || previous?.$3 != last) {
          _visibleEvents = [];
          _windowTruncated = false;
        } else {
          final visible = {
            for (final calendar in widget.calendars)
              if (calendar.available && calendar.visible) calendar.href,
          };
          _visibleEvents = _visibleEvents
              .where((event) => visible.contains(event.calendar.href))
              .toList();
        }
        unawaited(
          index
              .windowInWorker(first, last)
              .then(
                (result) {
                  if (!mounted || _eventRange != range) return;
                  setState(() {
                    _visibleEvents = result.events;
                    _windowTruncated = result.truncated;
                  });
                },
                onError: (Object _) {
                  if (!mounted || _eventRange != range) return;
                  setState(() => _windowTruncated = true);
                },
              ),
        );
      } else {
        final result = index.window(first, last);
        _visibleEvents = result.events;
        _windowTruncated = result.truncated;
      }
    }
    String periodTitle({required bool includeYear}) {
      if (_view != CalendarView.week) {
        return dates.capitalized(
          includeYear ? dates.monthYear(_selected) : dates.month(_selected),
        );
      }
      return [
        if (dates.weekNumbers) l.weekNumberLabel(dates.weekNumber(first)),
        dates.period(first, shiftDays(last, -1), includeYear: includeYear),
      ].join(' · ');
    }

    final period = periodTitle(includeYear: true);
    final shortPeriod = _selected.year == _today.year
        ? periodTitle(includeYear: false)
        : period;

    final displayed = _pendingChanges.isEmpty
        ? _visibleEvents
        : _visibleEvents
              .where(
                (event) => !_pendingChanges.any(
                  (pending) =>
                      pending.patch == null && pending.covers(event.source),
                ),
              )
              .toList();
    final editing = widget.editing != null;
    final canCreateOnGrid = editing && _writable.isNotEmpty;
    final view = switch (_view) {
      CalendarView.month => MonthView(
        key: _month,
        first: first,
        selected: _selected,
        markSelected: _picked == _selected,
        today: _today,
        navigation: _navigation,
        zoom: _zoomLevel(GridZoom.month),
        onZoom: _changeZoom,
        events: displayed,
        onSelect: _pick,
        onEvent: _openEvent,
        onCreate: canCreateOnGrid ? _createOnGrid : null,
        onMove: editing ? _move : null,
      ),
      CalendarView.week => WeekView(
        first: first,
        selected: _selected,
        now: _now,
        navigation: _navigation,
        selectedTime: _selectedTime,
        zoom: _zoomLevel(GridZoom.week),
        onZoom: _changeZoom,
        events: displayed,
        onEvent: _openEvent,
        onCreate: canCreateOnGrid ? _createOnGrid : null,
        onMove: editing ? _move : null,
      ),
      CalendarView.agenda => AgendaView(
        key: _agenda,
        first: first,
        last: last,
        today: _today,
        selected: _selected,
        navigation: _navigation,
        collapsed: preferences?.agendaCollapsed ?? false,
        onToggle: _toggleAgenda,
        onSelect: _select,
        events: displayed,
        onEvent: _openEvent,
      ),
    };
    final sidebarOpen = _sidebarOpen(context);
    final legend = [
      if (!sidebarOpen && _view != CalendarView.agenda)
        for (final calendar in widget.calendars)
          if (calendar.visible && calendar.available) calendar,
    ];
    final sidebar = sidebarOpen
        ? SizedBox(
            key: const Key('calendar-sidebar'),
            width: scaledExtent(context, 246).clamp(246.0, 420.0),
            child: _Sidebar(
              selected: _selected,
              markSelected: _picked == _selected,
              today: _today,
              calendars: widget.calendars,
              onSelect: _pick,
              onMonth: _select,
              onToggle: widget.toggleCalendar,
            ),
          )
        : null;

    return CallbackShortcuts(
      bindings: {
        if (editing)
          const SingleActivator(LogicalKeyboardKey.keyN, control: true):
              _createToday,
        const SingleActivator(LogicalKeyboardKey.f10): _toggleMenu,
        const SingleActivator(LogicalKeyboardKey.comma, control: true):
            _openSettings,
        const SingleActivator(LogicalKeyboardKey.f9): _toggleSidebar,
        if (widget.createCalendar != null)
          const SingleActivator(LogicalKeyboardKey.f8): _manageCalendars,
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
        const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true):
            _goToToday,
        const SingleActivator(LogicalKeyboardKey.keyT, control: true):
            _goToToday,
        const SingleActivator(LogicalKeyboardKey.home): _goToToday,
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
        if (_activeZoom != null) ...{
          for (final key in [
            LogicalKeyboardKey.equal,
            LogicalKeyboardKey.add,
            LogicalKeyboardKey.numpadAdd,
          ])
            SingleActivator(key, control: true): () => _changeZoom(1),
          for (final key in [LogicalKeyboardKey.equal, LogicalKeyboardKey.add])
            SingleActivator(key, control: true, shift: true): () =>
                _changeZoom(1),
          for (final key in [
            LogicalKeyboardKey.minus,
            LogicalKeyboardKey.numpadSubtract,
          ])
            SingleActivator(key, control: true): () => _changeZoom(-1),
          for (final key in [
            LogicalKeyboardKey.digit0,
            LogicalKeyboardKey.numpad0,
          ])
            SingleActivator(key, control: true): () => _changeZoom(null),
        },
        if (_view == CalendarView.agenda) ...{
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
              _stepPeriod(-1),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
              _stepPeriod(1),
        },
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
        focusNode: _calendarFocus,
        autofocus: true,
        onKeyEvent: _onCalendarKey,
        child: Scaffold(
          body: Column(
            children: [
              _header(dates, period, shortPeriod, sidebarOpen),
              if (_windowTruncated)
                _Notice(Icons.info_outline, l.recurrenceLimit),
              if (widget.statusDetail case final detail?)
                _Notice(Icons.sync_problem, detail),
              if (_operationError case final error?)
                _Notice(Icons.error_outline, error),
              if (widget.notice case final notice?)
                _Notice(Icons.schedule, notice),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, size) => Column(
                    children: [
                      Expanded(
                        child: _sidebarFits(context)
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
                      if (legend.isNotEmpty)
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: size.maxHeight / 4,
                          ),
                          child: _CalendarLegend(legend),
                        ),
                    ],
                  ),
                ),
              ),
              for (final pending in _pendingChanges)
                if (!pending.saving)
                  Container(
                    color: ink,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 15,
                      vertical: 4,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          pending.patch == null
                              ? l.eventDeleted
                              : l.eventMovePending,
                          style: const TextStyle(color: Colors.white),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.white,
                          ),
                          onPressed: () => _undo(pending),
                          child: Text(l.undo),
                        ),
                      ],
                    ),
                  ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(
    Dates dates,
    String period,
    String shortPeriod,
    bool sidebarOpen,
  ) {
    final l = dates.l10n;
    final views = {
      CalendarView.month: l.month,
      CalendarView.week: l.week,
      CalendarView.agenda: l.agenda,
    };
    return _CalendarHeaderSurface(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final control = scaledExtent(context, headerControlExtent);
          final headingStyle = Theme.of(context).textTheme.headlineSmall!
              .copyWith(fontSize: 24, fontWeight: FontWeight.w800);
          final todayStyle = controlText(context, 15);
          final viewStyle = controlText(context, 14, FontWeight.w700);

          double textWidth(String text, TextStyle? style) {
            final painter = TextPainter(
              text: TextSpan(text: text, style: style),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
              locale: Localizations.localeOf(context),
            )..layout();
            final width = painter.width.ceilToDouble();
            painter.dispose();
            return width;
          }

          final todayWidth = math.max(
            control,
            textWidth(l.today, todayStyle) + _headerLabelPadding.horizontal,
          );
          final viewWidths = [
            for (final label in views.values)
              math.max(
                60.0,
                textWidth(label, viewStyle) + _headerLabelPadding.horizontal,
              ),
          ];
          final segmentWidth = 2 + viewWidths.reduce((a, b) => a + b);
          const gap = 12.0;
          final navigationButtons = widget.editing == null ? 3 : 4;
          const actionButtons = 3;
          final desktop = hasWindowHeader(context);
          final windowButtons = desktop ? 3 : 0;
          final windowGap = desktop ? gap : 0.0;
          final width = constraints.maxWidth;
          final buttonWidth = !desktop
              ? control
              : ((width - todayWidth - 8 - 2 * gap - windowGap) /
                        (navigationButtons + actionButtons + windowButtons + 1))
                    .clamp(scaledExtent(context, 24), control);
          final buttonSize = Size(buttonWidth, control);
          final fixedWidth =
              (navigationButtons + actionButtons) * buttonWidth +
              todayWidth +
              8 +
              2 * gap;
          final calendarWidth = width - windowGap - windowButtons * buttonWidth;
          final fullTitleWidth = textWidth(period, headingStyle);
          final shortTitleWidth = textWidth(shortPeriod, headingStyle);
          final minimumTitleWidth = math.min(fullTitleWidth, shortTitleWidth);
          final centerWidth = calendarWidth - fixedWidth;
          final useMenu =
              centerWidth < segmentWidth ||
              (desktop &&
                  centerWidth - segmentWidth - gap < minimumTitleWidth &&
                  centerWidth - buttonWidth - gap >= minimumTitleWidth);
          final switcherWidth = useMenu ? buttonWidth : segmentWidth;
          final controlsWidth = fixedWidth + switcherWidth;
          final titleSpace = centerWidth - switcherWidth - gap;
          final fullTitleFits = fullTitleWidth <= titleSpace;
          final titleInRow = minimumTitleWidth <= titleSpace;
          final heading = windowDragArea(
            context,
            Text(
              titleInRow && !fullTitleFits ? shortPeriod : period,
              key: const Key('calendar-period'),
              semanticsLabel: period,
              style: headingStyle,
            ),
          );

          final navigation = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _icon(
                l.sidebar,
                Icons.view_sidebar_outlined,
                _toggleSidebar,
                buttonSize,
                selected: sidebarOpen,
              ),
              if (widget.editing != null)
                KeyedSubtree(
                  key: _createButton,
                  child: _icon(l.newEvent, Icons.add, _createToday, buttonSize),
                ),
              const SizedBox(width: 4),
              SizedBox(
                width: todayWidth,
                height: control,
                child: OutlinedButton(
                  onPressed: _goToToday,
                  style: OutlinedButton.styleFrom(
                    padding: _headerLabelPadding,
                    textStyle: todayStyle,
                  ),
                  child: Text(l.today),
                ),
              ),
              const SizedBox(width: 4),
              _icon(
                l.previous,
                Icons.chevron_left,
                () => _stepPeriod(-1),
                buttonSize,
              ),
              _icon(
                l.next,
                Icons.chevron_right,
                () => _stepPeriod(1),
                buttonSize,
              ),
            ],
          );
          final switcher = useMenu
              ? MenuAnchor(
                  style: _headerMenuStyle,
                  menuChildren: [
                    for (final entry in views.entries)
                      MenuItemButton(
                        onPressed: () => _setView(entry.key),
                        leadingIcon: Icon(
                          Icons.check,
                          color: entry.key == _view ? ink : Colors.transparent,
                        ),
                        child: Semantics(
                          selected: entry.key == _view,
                          child: Text(entry.value),
                        ),
                      ),
                  ],
                  builder: (_, controller, _) => _icon(
                    '${l.changeViews} · ${views[_view]}',
                    switch (_view) {
                      CalendarView.month => Icons.calendar_month_outlined,
                      CalendarView.week => Icons.view_week_outlined,
                      CalendarView.agenda => Icons.view_agenda_outlined,
                    },
                    () => controller.isOpen
                        ? controller.close()
                        : controller.open(),
                    buttonSize,
                    dropdown: true,
                  ),
                )
              : _ViewSwitcher(
                  current: _view,
                  onSelect: _setView,
                  views: views,
                  widths: viewWidths,
                  height: control,
                  style: viewStyle,
                );
          final actions = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _syncIndicator(dates, buttonSize),
              _icon(l.search, Icons.search, _search, buttonSize),
              _mainMenu(dates, buttonSize),
            ],
          );
          final controls = Row(
            children: [
              navigation,
              const SizedBox(width: gap),
              Expanded(
                child: titleInRow
                    ? Row(
                        children: [
                          Expanded(child: heading),
                          const SizedBox(width: gap),
                          switcher,
                        ],
                      )
                    : Center(child: switcher),
              ),
              const SizedBox(width: gap),
              actions,
            ],
          );

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: calendarWidth + 0.01 >= controlsWidth
                        ? controls
                        : SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: SizedBox(
                              width: controlsWidth,
                              child: controls,
                            ),
                          ),
                  ),
                  if (desktop) ...[
                    const SizedBox(width: gap),
                    WindowControls(buttonWidth: buttonWidth),
                  ],
                ],
              ),
              if (!titleInRow) ...[const SizedBox(height: 6), heading],
            ],
          );
        },
      ),
    );
  }

  Widget _syncIndicator(Dates dates, Size buttonSize) {
    final l = dates.l10n;
    final (icon, label) = switch (widget.status) {
      SyncStatus.idle => (Icons.sync, l.sync),
      SyncStatus.busy => (Icons.hourglass_top, l.syncing),
      SyncStatus.done => (Icons.cloud_done_outlined, l.synced),
      SyncStatus.error => (Icons.sync_problem, l.syncError),
    };
    return Semantics(
      liveRegion: true,
      // A disabled icon fades below e-ink contrast, so busy stays enabled but inert.
      child: _icon(
        label,
        icon,
        widget.status == SyncStatus.busy ? () {} : widget.sync,
        buttonSize,
      ),
    );
  }

  Widget _mainMenu(Dates dates, Size buttonSize) {
    final l = dates.l10n;
    return MenuAnchor(
      controller: _menu,
      style: _headerMenuStyle,
      menuChildren: [
        MenuItemButton(
          onPressed: widget.sync,
          leadingIcon: const Icon(Icons.sync),
          child: Text(l.sync),
        ),
        MenuItemButton(
          onPressed: _openSettings,
          leadingIcon: const Icon(Icons.settings_outlined),
          child: Text(l.settings),
        ),
        if (widget.createCalendar != null)
          MenuItemButton(
            onPressed: _manageCalendars,
            leadingIcon: const Icon(Icons.calendar_month_outlined),
            child: Text(l.manageCalendars),
          ),
        if (widget.importFile != null)
          MenuItemButton(
            onPressed: importCalendar,
            leadingIcon: const Icon(Icons.file_open_outlined),
            child: Text(l.importCalendarFile),
          ),
        if (widget.exportCalendar != null)
          MenuItemButton(
            onPressed: _exportCalendar,
            leadingIcon: const Icon(Icons.save_alt),
            child: Text(l.exportCalendarFile),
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
          onPressed: () => _dialog(l.about, Text(l.aboutBody)),
          leadingIcon: const Icon(Icons.info_outline),
          child: Text(l.about),
        ),
      ],
      builder: (_, _, _) => _icon(l.menu, Icons.menu, _toggleMenu, buttonSize),
    );
  }

  Widget _icon(
    String tooltip,
    IconData icon,
    VoidCallback? onPressed,
    Size buttonSize, {
    bool selected = false,
    bool dropdown = false,
  }) => IconButton(
    onPressed: onPressed,
    tooltip: tooltip,
    isSelected: selected,
    style: IconButton.styleFrom(
      foregroundColor: ink,
      backgroundColor: Colors.white,
      side: selected || dropdown
          ? BorderSide(color: ink, width: selected ? 2 : 1)
          : BorderSide.none,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      minimumSize: buttonSize,
      fixedSize: buttonSize,
      padding: dropdown || buttonSize.width < buttonSize.height
          ? EdgeInsets.zero
          : null,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    icon: dropdown
        ? FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 17),
                const Icon(Icons.arrow_drop_down, size: 12),
              ],
            ),
          )
        : Icon(icon, size: 21),
  );
}

class _CalendarHeaderSurface extends StatelessWidget {
  const _CalendarHeaderSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    key: const Key('calendar-header'),
    decoration: const BoxDecoration(
      border: Border(bottom: BorderSide(color: ink)),
    ),
    child: Stack(
      children: [
        if (hasWindowHeader(context))
          Positioned.fill(
            child: windowDragArea(context, const SizedBox.expand()),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: child,
        ),
      ],
    ),
  );
}

class _CalendarLegend extends StatelessWidget {
  const _CalendarLegend(this.calendars);

  final List<CalendarInfo> calendars;

  @override
  Widget build(BuildContext context) => Container(
    key: const Key('calendar-legend'),
    width: double.infinity,
    decoration: const BoxDecoration(
      border: Border(top: BorderSide(color: rule)),
    ),
    child: SingleChildScrollView(
      primary: false,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Wrap(
        spacing: 16,
        runSpacing: 6,
        children: [
          for (final calendar in calendars)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                CalendarMarker(calendar, announce: false),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    calendar.name,
                    semanticsLabel: Dates(context).l10n
                        .calendarTooltip(calendar.markerText, calendar.name),
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
        ],
      ),
    ),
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

class _ViewSwitcher extends StatelessWidget {
  const _ViewSwitcher({
    required this.current,
    required this.onSelect,
    required this.views,
    required this.widths,
    required this.height,
    required this.style,
  });

  final CalendarView current;
  final ValueChanged<CalendarView> onSelect;
  final Map<CalendarView, String> views;
  final List<double> widths;
  final double height;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Container(
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      border: Border.all(color: ink),
      borderRadius: BorderRadius.circular(5),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, entry) in views.entries.indexed)
          SizedBox(
            width: widths[i],
            height: height - 2,
            child: Semantics(
              selected: entry.key == current,
              child: TextButton(
                onPressed: () => onSelect(entry.key),
                style: TextButton.styleFrom(
                  shape: const RoundedRectangleBorder(),
                  backgroundColor: entry.key == current ? ink : Colors.white,
                  foregroundColor: entry.key == current ? Colors.white : ink,
                  minimumSize: Size.zero,
                  padding: _headerLabelPadding,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  textStyle: style,
                ),
                child: Text(entry.value),
              ),
            ),
          ),
      ],
    ),
  );
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.selected,
    required this.markSelected,
    required this.today,
    required this.calendars,
    required this.onSelect,
    required this.onMonth,
    required this.onToggle,
  });

  final DateTime selected;
  final bool markSelected;
  final DateTime today;
  final List<CalendarInfo> calendars;
  final ValueChanged<DateTime> onSelect;
  final ValueChanged<DateTime> onMonth;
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
                      onMonth(DateTime.utc(selected.year, selected.month - 1)),
                  icon: const Icon(Icons.chevron_left, size: 17),
                  visualDensity: VisualDensity.compact,
                ),
                IconButton(
                  tooltip: l.next,
                  onPressed: () =>
                      onMonth(DateTime.utc(selected.year, selected.month + 1)),
                  icon: const Icon(Icons.chevron_right, size: 17),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
            const SizedBox(height: 5),
            Row(
              children: [
                if (dates.weekNumbers) const Spacer(),
                for (var i = 0; i < 7; i++)
                  Expanded(
                    child: Center(
                      child: Text(
                        dates.weekday(shiftDays(first, i)),
                        style: const TextStyle(
                          fontSize: 12,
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
                  if (dates.weekNumbers)
                    Expanded(
                      child: WeekNumber(
                        dates.weekNumber(shiftDays(first, row * 7)),
                      ),
                    ),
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
              _calendarRow(calendar, l.readOnly, l.calendarUnavailable),
          ],
        ),
      ),
    );
  }

  Widget _miniDay(BuildContext context, DateTime day, Dates dates) {
    final current = day == today;
    final picked = markSelected && day == selected;
    // Today is already filled with ink, so picking it draws a ring around it.
    final ring = current && picked ? 3.0 : 0.0;
    final button = TextButton(
      onPressed: () => onSelect(day),
      style: TextButton.styleFrom(
        foregroundColor: current
            ? Colors.white
            : day.month == selected.month
            ? ink
            : secondaryInk,
        backgroundColor: current ? ink : null,
        side: picked && !current
            ? const BorderSide(color: ink)
            : BorderSide.none,
        minimumSize: Size(0, scaledExtent(context, 29) - 2 * ring),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: controlText(context, 13),
      ),
      child: Text('${day.day}', semanticsLabel: dates.fullDay(day)),
    );
    if (ring == 0) return button;
    return DecoratedBox(
      key: const Key('mini-picked-today'),
      decoration: BoxDecoration(
        border: Border.all(color: ink),
        borderRadius: BorderRadius.circular(4 + ring),
      ),
      child: Padding(padding: EdgeInsets.all(ring), child: button),
    );
  }

  Widget _calendarRow(
    CalendarInfo calendar,
    String readOnly,
    String unavailable,
  ) => TextButton(
    onPressed: calendar.available
        ? () => onToggle(calendar.href, !calendar.visible)
        : null,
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
        Expanded(
          child: Text(
            calendar.available
                ? calendar.name
                : '${calendar.name} · $unavailable',
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (!calendar.available)
          Tooltip(
            message: unavailable,
            child: Icon(
              Icons.cloud_off_outlined,
              size: 16,
              semanticLabel: unavailable,
            ),
          )
        else if (calendar.readOnly)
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
  int _searchGeneration = 0;
  bool _searching = false;

  Future<void> _search(String input) async {
    final generation = ++_searchGeneration;
    final index = widget.index;
    final worker = index.needsWorker && input.trim().isNotEmpty;
    setState(() {
      _term = input.trim();
      _searching = worker;
      _hits = worker ? [] : index.search(input, widget.today);
    });
    if (!worker) return;
    final hits = await index.searchInWorker(input, widget.today);
    if (!mounted || generation != _searchGeneration) return;
    setState(() {
      _hits = hits;
      _searching = false;
    });
  }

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
                  onChanged: _search,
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
        if (!_searching && _term.isNotEmpty && _hits.isEmpty)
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

class _PendingChange {
  _PendingChange(
    this.source,
    this.scope,
    this.editing, {
    this.patch,
    this.decline,
  });

  final EventSource source;
  final EditScope scope;
  final CalendarEditing editing;
  final EventPatch? patch;
  final Future<void> Function()? decline;
  late final Timer timer;
  bool saving = false;

  bool covers(EventSource? other) {
    if (other?.resource.href != source.resource.href) return false;
    return switch (scope) {
      EditScope.only => other!.anchor == source.anchor,
      EditScope.following => !other!.anchor.isBefore(source.anchor),
      EditScope.all => true,
    };
  }
}

class _EditChoices<T> extends StatelessWidget {
  const _EditChoices({
    required this.title,
    required this.choices,
    this.cancel = true,
  });

  final String title;
  final List<(String, T?)> choices;
  final bool cancel;

  @override
  Widget build(BuildContext context) => editorPanel(
    SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          for (final (label, value) in choices)
            Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: OutlinedButton(
                onPressed: value == null
                    ? null
                    : () => Navigator.pop(context, value),
                child: Text(label),
              ),
            ),
          if (cancel)
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(Dates(context).l10n.cancel),
            ),
        ],
      ),
    ),
    width: 455,
  );
}
