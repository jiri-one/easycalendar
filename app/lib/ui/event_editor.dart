import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar.dart';
import '../core/calendar_time.dart';
import '../core/event_edit.dart';
import '../core/icalendar.dart';
import '../core/medication_edit.dart';
import '../core/medication_plan.dart';
import '../data/account_service.dart';
import '../data/event_writer.dart';
import '../l10n/app_localizations.dart';
import '../platform/desktop_window.dart';
import 'account_screen.dart';
import 'event_reminders.dart';
import 'medication_form.dart';
import 'presentation.dart';
import 'window_header.dart';

String eventWriteError(AppLocalizations l, Object error) => switch (error) {
  CalendarError.network => l.writeOffline,
  CalendarInputLimit() => l.calendarInputLimit,
  CalendarError() => calendarErrorText(l, error),
  EventMissing() => l.eventMissing,
  PartialCalendarWrite(planId: String(), :final present, :final unconfirmed) =>
    [
      l.medicationPartial,
      if (present.isNotEmpty) ...[
        l.medicationPresent,
        for (final href in present) href.path,
      ],
      if (unconfirmed.isNotEmpty) ...[
        l.medicationUnconfirmed,
        for (final href in unconfirmed) href.path,
      ],
    ].join('\n'),
  MedicationWritePending() => l.medicationWritePending,
  PartialCalendarWrite(:final source?, :final destination?) => [
    l.writeNeedsSync,
    source.path,
    destination.path,
  ].join('\n'),
  CalendarImportStopped(:final completed) => l.importStopped(completed),
  UnsupportedEventEdit() => l.unsupportedEdit,
  ResourceConflict() => l.eventConflict,
  MedicationProblem() => medicationProblemText(l, error),
  _ => l.storageError,
};

class QuickAdd extends StatefulWidget {
  const QuickAdd({
    super.key,
    required this.draft,
    required this.calendars,
    required this.defaultAlarms,
    required this.caption,
    required this.save,
    this.medicationEnabled = false,
  });

  final EventDraft draft;
  final List<CalendarInfo> calendars;
  final List<EventAlarm> defaultAlarms;
  final String caption;
  final Future<void> Function(EventDraft) save;
  final bool medicationEnabled;

  @override
  State<QuickAdd> createState() => _QuickAddState();
}

class _QuickAddState extends State<QuickAdd> with BusyAction {
  final _title = TextEditingController();
  final _typeMenu = GlobalKey<PopupMenuButtonState<int>>();
  late Uri _calendar = widget.draft.calendar;

  EventDraft _draft([EventKind kind = EventKind.event]) => EventDraft(
    calendar: _calendar,
    times: widget.draft.times,
    title: _title.text.trim(),
    alarms: widget.defaultAlarms,
    kind: kind,
  );

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (syncFirst || _title.text.trim().isEmpty) return;
    await runBusy(() async {
      await widget.save(_draft());
      if (mounted) Navigator.pop(context);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final blocked = busy || syncFirst;
    return PopScope(
      canPop: !busy,
      child: CallbackShortcuts(
        bindings: {
          if (widget.medicationEnabled && !blocked)
            const SingleActivator(LogicalKeyboardKey.keyT, alt: true): () =>
                _typeMenu.currentState?.showButtonMenu(),
        },
        child: Material(
          color: Colors.white,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(l.newEvent, style: Theme.of(context).textTheme.titleLarge),
                Text(widget.caption),
                const SizedBox(height: 14),
                TextField(
                  controller: _title,
                  autofocus: true,
                  enabled: !busy,
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _save(),
                  decoration: InputDecoration(labelText: l.eventTitleField),
                ),
                const SizedBox(height: 12),
                if (widget.medicationEnabled) ...[
                  selectField(
                    l.eventKind,
                    0,
                    [l.kindEvent, l.kindBirthday, l.kindMedication],
                    blocked
                        ? null
                        : (index) {
                            if (index > 0) {
                              Navigator.pop(
                                context,
                                _draft(EventKind.values[index]),
                              );
                            }
                          },
                    menuKey: _typeMenu,
                    tooltip: withKeys(l.eventKind, 'Alt+T'),
                  ),
                  const SizedBox(height: 12),
                ],
                calendarField(
                  l,
                  _calendar,
                  widget.calendars,
                  busy
                      ? null
                      : (calendar) => setState(() => _calendar = calendar.href),
                ),
                if (error case final error?)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(eventWriteError(l, error)),
                  ),
                const SizedBox(height: 12),
                dialogActions([
                  OutlinedButton(
                    onPressed: blocked
                        ? null
                        : () => Navigator.pop(context, _draft()),
                    child: Text(l.editDetails),
                  ),
                  Tooltip(
                    message: 'Enter',
                    child: FilledButton(
                      onPressed: blocked || _title.text.trim().isEmpty
                          ? null
                          : _save,
                      child: Text(l.saveEvent),
                    ),
                  ),
                ]),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class EventEditor extends StatefulWidget {
  const EventEditor({
    super.key,
    required this.initial,
    required this.calendars,
    required this.zone,
    required this.save,
    this.delete,
    this.participants = false,
    this.alarmsFor,
    this.startKind,
    this.medicationHistory,
    this.saveMedication,
    this.endMedication,
    this.medicationNow,
    this.retryMedication,
  });

  final EventDraft initial;
  final List<CalendarInfo> calendars;
  final tz.Location zone;
  final Future<bool> Function(EventDraft) save;
  final Future<bool> Function()? delete;
  final bool participants;
  final List<EventAlarm> Function(bool)? alarmsFor;
  final EventKind? startKind;
  final MedicationHistory? medicationHistory;
  final Future<bool> Function(MedicationChange)? saveMedication;
  final Future<bool> Function(MedicationChange)? endMedication;
  final DateTime? medicationNow;
  final Future<void> Function(String)? retryMedication;

  @override
  State<EventEditor> createState() => _EventEditorState();
}

class _EventEditorState extends State<EventEditor> with BusyAction {
  late final _title = TextEditingController(text: widget.initial.title);
  late final _location = TextEditingController(text: widget.initial.location);
  late final _notes = TextEditingController(text: widget.initial.notes);
  late final Dates _dates;
  final _startDate = TextEditingController();
  final _endDate = TextEditingController();
  final _startTime = TextEditingController();
  final _endTime = TextEditingController();
  final _age = TextEditingController();
  late final _RepeatFields _repeat;
  bool _initialized = false;
  late final List<String> _initialText;
  final _medicationForm = GlobalKey<MedicationFormState>();
  final _typeMenu = GlobalKey<PopupMenuButtonState<int>>();
  final _saveFocus = FocusNode();
  late bool _allDay = widget.initial.times.allDay;
  late EventKind _kind = widget.startKind == null
      ? widget.initial.kind
      : EventKind.event;
  late Uri _calendar =
      widget.medicationHistory?.calendar ?? widget.initial.calendar;
  late List<EventAlarm> _alarms = widget.initial.alarms;
  bool _alarmsEdited = false;
  DesktopWindow? _window;
  Future<bool>? _discarding;
  String? _retryPlanId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final window = desktopWindowOf(context);
    if (window != _window) {
      _window?.closeGuards.remove(_mayClose);
      _window = window?..closeGuards.add(_mayClose);
    }
    if (_initialized) return;
    _initialized = true;
    _dates = Dates(context);
    final times = widget.initial.times;
    _startDate.text = _dates.shortDate(times.start);
    _endDate.text = _dates.shortDate(
      times.allDay ? shiftDays(times.end, -1) : times.end,
    );
    _startTime.text = _dates.time(
      times.allDay ? DateTime.utc(2000, 1, 1, 9) : times.start,
    );
    _endTime.text = _dates.time(
      times.allDay ? DateTime.utc(2000, 1, 1, 10) : times.end,
    );
    _repeat = _RepeatFields(widget.initial.rule, times, widget.zone, _dates);
    if (widget.initial.birthYear case final born?) {
      final age = times.start.year - born;
      _age.text = '${age < 0 ? born : age}';
    }
    _initialText = [for (final field in _fields) field.text];
    if (widget.startKind case final kind?) _switchKind(kind.index);
  }

  List<TextEditingController> get _fields => [
    _title,
    _location,
    _notes,
    _startDate,
    _endDate,
    _startTime,
    _endTime,
    _age,
  ];

  // A new event is unsaved as soon as it has a title, even one typed in quick add.
  bool get _unsaved =>
      _retryPlanId == null &&
      ((widget.delete == null && _title.text.trim().isNotEmpty) ||
          _allDay != widget.initial.times.allDay ||
          _kind != widget.initial.kind ||
          (_medicationForm.currentState?.edited ?? false) ||
          _calendar !=
              (widget.medicationHistory?.calendar ?? widget.initial.calendar) ||
          _alarmsEdited ||
          _repeat._edited ||
          [
            for (final (i, field) in _fields.indexed)
              field.text != _initialText[i],
          ].any((changed) => changed));

  void _close() {
    if (busy) return;
    if (!_unsaved) {
      Navigator.pop(context);
      return;
    }
    unawaited(
      _confirmDiscard().then((discard) {
        if (discard && mounted) Navigator.pop(context);
      }),
    );
  }

  // A save in progress is a tracked write, so the window waits for it.
  Future<bool> _mayClose() async =>
      busy || !_unsaved || await _confirmDiscard();

  Future<bool> _confirmDiscard() =>
      _discarding ??= _askDiscard().whenComplete(() => _discarding = null);

  Future<bool> _askDiscard() async {
    final l = AppLocalizations.of(context);
    final discard = await editDialog<bool>(
      context,
      Builder(
        builder: (dialog) => dialogPanel(
          dialog,
          title: l.discardEdits,
          children: [
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(l.discardChanges),
            ),
            const SizedBox(height: 5),
            Tooltip(
              message: 'Esc',
              child: FilledButton(
                autofocus: true,
                onPressed: () => Navigator.pop(dialog, false),
                child: Text(l.keepEditing),
              ),
            ),
          ],
          width: 455,
        ),
      ),
    );
    return discard == true;
  }

  @override
  void dispose() {
    _window?.closeGuards.remove(_mayClose);
    for (final controller in _fields) {
      controller.dispose();
    }
    _repeat.dispose();
    _saveFocus.dispose();
    super.dispose();
  }

  EventTimes? _times() {
    var from = parseDateInput(_startDate.text, _dates);
    var to = parseDateInput(_endDate.text, _dates);
    if (from == null || to == null) return null;
    final initial = widget.initial.times;
    var utc = false;
    String? zone;
    if (_allDay) {
      to = shiftDays(to, 1);
    } else {
      final start = parseTimeInput(_startTime.text, _dates);
      final end = parseTimeInput(_endTime.text, _dates);
      if (start == null || end == null) return null;
      from = from.add(start);
      to = to.add(end);
      if (!initial.allDay) {
        if (from.hour == initial.start.hour &&
            from.minute == initial.start.minute) {
          from = from.add(Duration(seconds: initial.start.second));
        }
        if (to.hour == initial.end.hour && to.minute == initial.end.minute) {
          to = to.add(Duration(seconds: initial.end.second));
        }
      }
      utc = !initial.allDay && initial.utc;
      zone = initial.allDay ? widget.zone.name : initial.tzid;
      if (!initial.allDay && from == initial.start && to == initial.end) {
        return initial;
      }
      final location = EventTimes(
        from,
        to,
        allDay: false,
        tzid: zone,
        utc: utc,
        zones: initial.zones,
      ).location(widget.zone);
      if (location != null) {
        final startDate = IcalDate(from, location, allDay: false);
        final endDate = IcalDate(to, location, allDay: false);
        if ((from != initial.start &&
                startDate.instant(omitGap: true) == null) ||
            (to != initial.end && endDate.instant(omitGap: true) == null) ||
            endDate.instant()!.isBefore(startDate.instant()!)) {
          return null;
        }
      }
    }
    final times = EventTimes(
      from,
      to,
      allDay: _allDay,
      tzid: zone,
      utc: utc,
      zones: initial.zones,
    );
    return times.valid ? times : null;
  }

  void _switchAllDay(bool allDay) {
    final end = parseDateInput(_endDate.text, _dates);
    final start = parseDateInput(_startDate.text, _dates);
    if (end != null &&
        start != null &&
        parseTimeInput(_endTime.text, _dates) == Duration.zero) {
      if (allDay && end.isAfter(start)) {
        _endDate.text = _dates.shortDate(shiftDays(end, -1));
      } else if (!allDay && !end.isBefore(start)) {
        _endDate.text = _dates.shortDate(shiftDays(end, 1));
      }
    }
    setState(() {
      _allDay = allDay;
      if (widget.alarmsFor case final defaults? when !_alarmsEdited) {
        _alarms = defaults(allDay);
      }
    });
  }

  void _switchKind(int index) {
    final kind = EventKind.values[index];
    if (kind == _kind) return;
    if (kind == EventKind.birthday) {
      if (!_allDay) _switchAllDay(true);
      _endDate.text = _startDate.text;
      if (!_repeat.yearly) _repeat.setYearly();
    }
    setState(() => _kind = kind);
  }

  int get _ageYear => widget.initial.times.start.year;

  // Four digits are a birth year, anything shorter is the age in the edited occurrence's year.
  (bool, int?) _birthYear() {
    final text = _age.text.trim();
    if (text.isEmpty) return (true, null);
    final value = int.tryParse(text);
    if (value == null || value < 0) return (false, null);
    final year = value >= 1000 ? value : _ageYear - value;
    return year >= 1 && year <= _ageYear ? (true, year) : (false, null);
  }

  Future<void> _run(
    Future<bool> Function() action, {
    bool retry = false,
  }) async {
    if (syncFirst && !retry) return;
    await runBusy(() async {
      try {
        if (await action() && mounted) Navigator.pop(context);
      } on PartialCalendarWrite catch (error) {
        _retryPlanId ??= error.planId;
        rethrow;
      }
    });
    if (mounted && _retryPlanId != null && widget.retryMedication != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _saveFocus.requestFocus();
      });
    }
  }

  Future<void> _save() async {
    if (_retryPlanId case final id? when widget.retryMedication != null) {
      await _run(() async {
        await widget.retryMedication!(id);
        return true;
      }, retry: true);
      return;
    }
    if (_kind == EventKind.medication) {
      await _run(
        () => widget.saveMedication!(
          _medicationForm.currentState!.change(_calendar),
        ),
      );
      return;
    }
    final times = _times();
    final repeat = times == null
        ? null
        : _repeat.value(
            times,
            widget.zone,
            typeChanged: _allDay != widget.initial.times.allDay,
          );
    if (times == null || repeat == null) {
      setState(() => error = AppLocalizations.of(context).invalidSchedule);
      return;
    }
    final birthday = _kind == EventKind.birthday;
    final (validAge, birthYear) = _birthYear();
    if (birthday && !validAge) {
      setState(() => error = AppLocalizations.of(context).invalidAge);
      return;
    }
    await _run(
      () => widget.save(
        EventDraft(
          calendar: _calendar,
          times: times,
          title: _title.text == widget.initial.title
              ? _title.text
              : _title.text.trim(),
          location: _location.text,
          notes: _notes.text,
          rule: repeat.$1,
          alarms: _alarms,
          kind: _kind,
          // Another kind keeps the year, so switching back restores the age.
          birthYear: birthday ? birthYear : widget.initial.birthYear,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final medication = _kind == EventKind.medication;
    final retryingPlan = _retryPlanId != null && widget.retryMedication != null;
    final history = widget.medicationHistory;
    final medicationChoice =
        widget.saveMedication != null && widget.delete == null;
    // Esc, Ctrl+W and closing the window ask before unsaved changes are lost; Cancel discards them directly.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.enter, control: true): () =>
              unawaited(_save()),
          const SingleActivator(
            LogicalKeyboardKey.numpadEnter,
            control: true,
          ): () =>
              unawaited(_save()),
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): () =>
              unawaited(_save()),
          if (medicationChoice && history == null && !busy && !syncFirst)
            const SingleActivator(LogicalKeyboardKey.keyT, alt: true): () =>
                _typeMenu.currentState?.showButtonMenu(),
          if (medication && !busy && !syncFirst)
            const SingleActivator(LogicalKeyboardKey.keyA, alt: true): () =>
                _medicationForm.currentState?.addPack(),
          if (medication)
            const SingleActivator(LogicalKeyboardKey.keyS, alt: true): () =>
                _medicationForm.currentState?.focusSummary(),
        },
        child: editorPanel(
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                medication
                    ? (history == null ? l.medicationNew : l.medicationEdit)
                    : (widget.delete == null ? l.newEvent : l.editEvent),
                style: Theme.of(context).textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 3),
              Flexible(
                child: SingleChildScrollView(
                  primary: true,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(1, 12, 12, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (widget.participants) ...[
                          Text(l.participantsNotice),
                          const SizedBox(height: 12),
                        ],
                        if (!medication) ...[
                          _field(_title, l.eventTitleField, autofocus: true),
                          const SizedBox(height: 10),
                        ],
                        selectField(
                          l.eventKind,
                          _kind.index,
                          [
                            l.kindEvent,
                            l.kindBirthday,
                            if (medicationChoice) l.kindMedication,
                          ],
                          busy || history != null || syncFirst
                              ? null
                              : _switchKind,
                          menuKey: _typeMenu,
                          tooltip: medicationChoice && history == null
                              ? withKeys(l.eventKind, 'Alt+T')
                              : null,
                        ),
                        if (medication) ...[
                          const SizedBox(height: 10),
                          _calendarField(l),
                          const SizedBox(height: 10),
                          MedicationForm(
                            key: _medicationForm,
                            start: widget.initial.times.allDay
                                ? dayOf(widget.initial.times.start)
                                      .add(const Duration(hours: 7))
                                : widget.initial.times.start,
                            name: _title.text,
                            zone: widget.zone,
                            history: history,
                            now: widget.medicationNow ?? DateTime.now(),
                            enabled: !busy && !syncFirst,
                            autofocus: true,
                          ),
                        ] else ...[
                          if (_kind == EventKind.birthday) ...[
                            const SizedBox(height: 10),
                            _ageField(l),
                          ],
                          const SizedBox(height: 10),
                          _field(_location, l.location),
                          const SizedBox(height: 10),
                          _calendarField(l),
                          const SizedBox(height: 8),
                          CalendarToggleTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(l.allDay),
                            value: _allDay,
                            onChanged: busy ? null : _switchAllDay,
                          ),
                          _dateRow(
                            _startDate,
                            _startTime,
                            l.startDate,
                            l.startTime,
                          ),
                          const SizedBox(height: 10),
                          _dateRow(_endDate, _endTime, l.endDate, l.endTime),
                          if ((widget.initial.times.utc
                                  ? 'UTC'
                                  : widget.initial.times.tzid)
                              case final zone? when !_allDay) ...[
                            const SizedBox(height: 6),
                            Text(
                              zone,
                              style: const TextStyle(color: secondaryInk),
                            ),
                          ],
                          const SizedBox(height: 16),
                          _repeat.build(
                            context,
                            busy ? null : () => setState(() {}),
                          ),
                          const Divider(height: 26),
                          Text(
                            l.reminders,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 6),
                          IgnorePointer(
                            ignoring: busy,
                            child: ReminderList(
                              _alarms,
                              allDay: _allDay,
                              onChanged: (alarms) => setState(() {
                                _alarms = alarms;
                                _alarmsEdited = true;
                              }),
                            ),
                          ),
                          const SizedBox(height: 14),
                          _field(_notes, l.notes, lines: 3),
                        ],
                        const SizedBox(height: 4),
                      ],
                    ),
                  ),
                ),
              ),
              const Divider(height: 1),
              if (error case final error?)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 150),
                    child: SingleChildScrollView(
                      child: Text(switch (error) {
                        String message => message,
                        _ => eventWriteError(l, error),
                      }, style: const TextStyle(fontWeight: FontWeight.w700)),
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                runSpacing: 8,
                children: [
                  if (medication && history != null && !history.state.ended)
                    OutlinedButton.icon(
                      onPressed: busy || syncFirst
                          ? null
                          : () => _run(
                              () => widget.endMedication!(
                                _medicationForm.currentState!.change(
                                  history.calendar,
                                  ended: true,
                                ),
                              ),
                            ),
                      icon: const Icon(Icons.stop_circle_outlined),
                      label: Text(l.medicationEnd),
                    )
                  else if (widget.delete case final delete?)
                    OutlinedButton.icon(
                      onPressed: busy || syncFirst ? null : () => _run(delete),
                      icon: const Icon(Icons.delete_outline),
                      label: Text(l.deleteEvent),
                    )
                  else
                    const SizedBox.shrink(),
                  Wrap(
                    spacing: 8,
                    children: [
                      escButton(
                        l.cancel,
                        busy ? null : () => Navigator.pop(context),
                      ),
                      Tooltip(
                        message: 'Ctrl+Enter',
                        child: FilledButton(
                          focusNode: _saveFocus,
                          onPressed: busy || syncFirst && !retryingPlan
                              ? null
                              : _save,
                          child: Text(
                            retryingPlan ? l.medicationRetry : l.done,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          width: medication
              ? scaledExtent(context, 480).clamp(720.0, 860.0)
              : 590,
        ),
      ),
    );
  }

  Widget _calendarField(AppLocalizations l) => calendarField(
    l,
    _calendar,
    widget.calendars,
    busy || _kind == EventKind.medication && syncFirst
        ? null
        : (calendar) => setState(() => _calendar = calendar.href),
  );

  Widget _ageField(AppLocalizations l) {
    final (valid, year) = _birthYear();
    return TextField(
      controller: _age,
      enabled: !busy,
      keyboardType: TextInputType.number,
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        labelText: l.birthdayAge('$_ageYear'),
        hintText: l.ageHint,
        helperText: year == null ? null : l.bornIn('$year'),
        errorText: valid ? null : l.invalidAge,
      ),
    );
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    String? hint,
    int lines = 1,
    bool autofocus = false,
  }) => TextField(
    controller: controller,
    autofocus: autofocus,
    enabled: !busy,
    minLines: lines,
    maxLines: lines,
    decoration: InputDecoration(labelText: label, hintText: hint),
  );

  Widget _dateRow(
    TextEditingController date,
    TextEditingController time,
    String dateLabel,
    String timeLabel,
  ) => Row(
    children: [
      Expanded(child: _field(date, dateLabel, hint: _dates.dateHint)),
      if (!_allDay) ...[
        const SizedBox(width: 10),
        Expanded(
          child: _field(
            time,
            timeLabel,
            hint: _dates.time(DateTime.utc(2000, 1, 1, 14)),
          ),
        ),
      ],
    ],
  );
}

String calendarLabel(CalendarInfo calendar, AppLocalizations l) =>
    calendar.available
    ? calendar.name
    : '${calendar.name} · ${l.calendarUnavailable}';

CalendarInfo? preferredCalendar(List<CalendarInfo> calendars, Uri? href) =>
    calendars.where((calendar) => calendar.href == href).firstOrNull ??
    calendars.firstOrNull;

Widget calendarField(
  AppLocalizations l,
  Uri? current,
  List<CalendarInfo> calendars,
  ValueChanged<CalendarInfo>? change,
) {
  final index = calendars.indexWhere((candidate) => candidate.href == current);
  return selectField(l.calendar, index < 0 ? 0 : index, [
    for (final calendar in calendars) calendarLabel(calendar, l),
  ], change == null ? null : (index) => change(calendars[index]));
}

class _RepeatFields {
  _RepeatFields(
    this.original,
    EventTimes times,
    tz.Location local,
    this._dates,
  ) {
    if (original == null) return;
    final rule = original!.toUpperCase().split(';');
    final endings = rule
        .where((part) => part.startsWith('COUNT=') || part.startsWith('UNTIL='))
        .toList();
    final frequency = rule.where((part) => !endings.contains(part)).toList()
      ..sort();
    _frequency = _rules.indexOf(frequency.join(';'));
    if (_frequency < 1 || endings.length > 1) {
      _custom = true;
      return;
    }
    if (endings.firstOrNull case final ending?) {
      final value = ending.split('=').last;
      if (ending.startsWith('COUNT=')) {
        _end = 1;
        _count.text = value;
      } else {
        try {
          _end = 2;
          final zone = times.location(local) ?? local;
          final until = IcalDate.parse(value, zone);
          final wall = until.allDay
              ? until.wall
              : wallIn(until.instant()!, zone);
          _until.text = _dates.shortDate(wall);
        } on FormatException {
          _custom = true;
        }
      }
    }
  }

  static const _rules = [
    '',
    'FREQ=DAILY',
    'BYDAY=MO,TU,WE,TH,FR;FREQ=WEEKLY',
    'FREQ=WEEKLY',
    'FREQ=MONTHLY',
    'FREQ=YEARLY',
  ];
  final String? original;
  final Dates _dates;
  final _count = TextEditingController(text: '10');
  final _until = TextEditingController();
  bool _custom = false;
  bool _edited = false;
  int _frequency = 0;
  int _end = 0;

  void dispose() {
    _count.dispose();
    _until.dispose();
  }

  bool get yearly => _custom
      ? RegExp(r'(^|;)FREQ=YEARLY(;|$)').hasMatch(original!.toUpperCase()) &&
            !RegExp('COUNT=|UNTIL=').hasMatch(original!.toUpperCase())
      : _frequency == 5 && _end == 0;

  void setYearly() {
    _custom = false;
    _edited = true;
    _frequency = 5;
    _end = 0;
  }

  (String?,)? value(
    EventTimes times,
    tz.Location local, {
    required bool typeChanged,
  }) {
    if (!_edited && (!typeChanged || _custom || _end != 2)) return (original,);
    if (_frequency == 0) return (null,);
    final pattern = _frequency == 2
        ? 'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR'
        : _rules[_frequency];
    if (_frequency == 2 && times.start.weekday > DateTime.friday) return null;
    if (_end == 0) return (pattern,);
    if (_end == 1) {
      final count = int.tryParse(_count.text.trim());
      return count == null || count < 1 ? null : ('$pattern;COUNT=$count',);
    }
    final day = parseDateInput(_until.text, _dates);
    if (day == null || day.isBefore(dayOf(times.start))) return null;
    final last = day.add(const Duration(hours: 23, minutes: 59, seconds: 59));
    final zone = times.location(local) ?? local;
    final absolute = times.utc || times.tzid != null;
    final cutoff = !times.allDay && absolute
        ? IcalDate(last, zone, allDay: false).instant()!
        : last;
    return (
      '$pattern;UNTIL=${icalDateValue(cutoff, allDay: times.allDay, utc: absolute && !times.allDay)}',
    );
  }

  Widget build(BuildContext context, VoidCallback? change) {
    final l = AppLocalizations.of(context);
    if (_custom) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l.repeat, style: Theme.of(context).textTheme.titleMedium),
          SelectableText(original!),
          OutlinedButton(
            onPressed: change == null
                ? null
                : () {
                    _custom = false;
                    _edited = true;
                    _frequency = 0;
                    change();
                  },
            child: Text(l.replaceRule),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        selectField(
          l.repeat,
          _frequency,
          [l.noRepeat, l.daily, l.weekdayRepeat, l.weekly, l.monthly, l.yearly],
          change == null
              ? null
              : (value) {
                  _frequency = value;
                  _edited = true;
                  change();
                },
        ),
        if (_frequency > 0) ...[
          const SizedBox(height: 10),
          selectField(
            l.ends,
            _end,
            [l.neverEnds, l.repeatCount, l.repeatUntil],
            change == null
                ? null
                : (value) {
                    _end = value;
                    _edited = true;
                    change();
                  },
          ),
          if (_end > 0) ...[
            const SizedBox(height: 10),
            TextField(
              enabled: change != null,
              controller: _end == 1 ? _count : _until,
              onChanged: (_) => _edited = true,
              decoration: InputDecoration(
                labelText: _end == 1 ? l.repeatCount : l.endDate,
                hintText: _end == 2 ? 'YYYY-MM-DD' : null,
              ),
            ),
          ],
        ],
      ],
    );
  }
}

class DefaultRemindersDialog extends StatefulWidget {
  const DefaultRemindersDialog(this.timed, this.allDay, this.save, {super.key});
  final List<EventAlarm> timed;
  final List<EventAlarm> allDay;
  final Future<void> Function(List<EventAlarm>, List<EventAlarm>) save;

  @override
  State<DefaultRemindersDialog> createState() => _DefaultRemindersDialogState();
}

class _DefaultRemindersDialogState extends State<DefaultRemindersDialog>
    with BusyAction {
  late List<EventAlarm> _timed = widget.timed;
  late List<EventAlarm> _allDay = widget.allDay;

  Future<void> _save() => runBusy(() async {
    await widget.save(_timed, _allDay);
    if (mounted) Navigator.pop(context);
  });

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return dialogPanel(
      context,
      title: l.defaultReminders,
      children: [
        const SizedBox(height: 16),
        Text(l.timedEvents),
        ReminderList(
          _timed,
          allDay: false,
          onChanged: (alarms) => setState(() => _timed = alarms),
        ),
        const Divider(height: 26),
        Text(l.allDayEvents),
        ReminderList(
          _allDay,
          allDay: true,
          onChanged: (alarms) => setState(() => _allDay = alarms),
        ),
        if (error case final error?) Text(eventWriteError(l, error)),
        const SizedBox(height: 16),
      ],
      actions: [
        escButton(l.cancel, busy ? null : () => Navigator.pop(context)),
        FilledButton(onPressed: busy ? null : _save, child: Text(l.done)),
      ],
      width: 475,
    );
  }
}
