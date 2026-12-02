import 'package:material_ui/material_ui.dart';
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar_time.dart';
import '../core/event_edit.dart';
import '../core/medication_edit.dart';
import '../core/medication_metadata.dart';
import '../core/medication_plan.dart';
import '../l10n/app_localizations.dart';
import 'event_reminders.dart';
import 'presentation.dart';

String medicationMoment(Dates dates, DateTime moment) =>
    '${dates.weekday(moment)} ${dates.shortDate(moment)} ${dates.time(moment)}';

String medicationProblemText(AppLocalizations l, MedicationProblem problem) =>
    switch (problem) {
      MedicationProblem.nameOrUnit => l.medicationBadName,
      MedicationProblem.contact => l.medicationBadContact,
      MedicationProblem.firstDose => l.medicationBadStart,
      MedicationProblem.cutoff => l.medicationBadCutoff,
      MedicationProblem.pack => l.medicationBadPack,
      MedicationProblem.times => l.medicationBadTimes,
      MedicationProblem.skips => l.medicationBadSkips,
      MedicationProblem.call => l.medicationBadCall,
      MedicationProblem.consumed => l.medicationBadConsumed,
      MedicationProblem.split => l.medicationBadSplit,
      MedicationProblem.noDose => l.medicationBadNoDose,
      MedicationProblem.tooLong => l.medicationBadLength,
      MedicationProblem.clockGap => l.medicationBadClock,
    };

String medicationUnitLabel(
  AppLocalizations l,
  MedicationUnit unit,
  int count,
) => switch (unit) {
  MedicationUnit.tbl => l.medicationTbl,
  MedicationUnit.tablet => l.medicationTablet(count),
  MedicationUnit.capsule => l.medicationCapsule(count),
  MedicationUnit.vial => l.medicationVial(count),
  MedicationUnit.ampoule => l.medicationAmpoule(count),
  MedicationUnit.sachet => l.medicationSachet(count),
  MedicationUnit.drop => l.medicationDrop(count),
  MedicationUnit.millilitre => l.medicationMl,
};

class MedicationForm extends StatefulWidget {
  const MedicationForm({
    super.key,
    required this.start,
    required this.name,
    required this.zone,
    required this.now,
    required this.enabled,
    this.history,
    this.autofocus = false,
  });

  final DateTime start;
  final String name;
  final tz.Location zone;
  final DateTime now;
  final bool enabled;
  final bool autofocus;
  final MedicationHistory? history;

  @override
  State<MedicationForm> createState() => MedicationFormState();
}

class MedicationFormState extends State<MedicationForm> {
  late final Dates _dates;
  late final TextEditingController _name;
  late final TextEditingController _unit;
  late final TextEditingController _person;
  late final TextEditingController _doctor;
  late final TextEditingController _phone;
  late final TextEditingController _firstDate;
  late final TextEditingController _firstTime;
  late final TextEditingController _changeDate;
  late final TextEditingController _changeTime;
  late final TextEditingController _skips;
  late final TextEditingController _lead;
  late final TextEditingController _callTime;
  late final List<_PackFields> _packs;
  late final DateTime _defaultCutoff;
  late final String _defaultCutoffDate;
  late final String _defaultCutoffTime;
  late bool _doseAlarm;
  late bool _callAlarm;
  late MedicationUnit? _unitPreset;
  final _summary = FocusNode(debugLabel: 'Medication summary');
  bool _ready = false;
  bool edited = false;

  MedicationHistory? get _history => widget.history;
  tz.Location get _zone => _history?.state.plan.zone ?? widget.zone;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready) return;
    _ready = true;
    _dates = Dates(context);
    final plan = _history?.state.plan;
    final start = plan?.start ?? widget.start;
    final cutWall = wallIn(widget.now, _zone);
    _defaultCutoff = widget.now.toUtc();
    _defaultCutoffDate = _dates.shortDate(cutWall);
    _defaultCutoffTime = _dates.time(cutWall);
    _name = TextEditingController(text: plan?.name ?? widget.name);
    _unitPreset = plan == null ? MedicationUnit.tbl : plan.unitPreset;
    _unit = TextEditingController(
      text: _unitPreset == null ? plan?.unit : null,
    );
    _person = TextEditingController(text: plan?.person);
    _doctor = TextEditingController(text: plan?.doctor);
    _phone = TextEditingController(text: plan?.phone);
    _firstDate = TextEditingController(text: _dates.shortDate(start));
    _firstTime = TextEditingController(text: _dates.time(start));
    _changeDate = TextEditingController(text: _defaultCutoffDate);
    _changeTime = TextEditingController(text: _defaultCutoffTime);
    _skips = TextEditingController(
      text: plan?.skips.map(_dates.shortDate).join('\n'),
    );
    _lead = TextEditingController(text: '${plan?.callLead ?? 5}');
    _callTime = TextEditingController(text: _clock(plan?.callTime ?? 480));
    _doseAlarm = plan?.doseAlarm ?? true;
    _callAlarm = plan == null || plan.callLead != null;
    _packs = [
      for (final pack in plan?.packs ?? [MedicationPack.initial])
        _PackFields(pack, _clock),
    ];
  }

  @override
  void dispose() {
    for (final field in [
      _name,
      _unit,
      _person,
      _doctor,
      _phone,
      _firstDate,
      _firstTime,
      _changeDate,
      _changeTime,
      _skips,
      _lead,
      _callTime,
    ]) {
      field.dispose();
    }
    for (final pack in _packs) {
      pack.dispose();
    }
    _summary.dispose();
    super.dispose();
  }

  String _clock(int minutes) =>
      _dates.time(DateTime.utc(2000).add(Duration(minutes: minutes)));

  DateTime? _dateTime(TextEditingController date, TextEditingController time) {
    final day = parseDateInput(date.text, _dates);
    final offset = parseTimeInput(time.text, _dates);
    return day == null || offset == null ? null : day.add(offset);
  }

  DateTime? _cutoff() {
    if (_history == null) return null;
    if (_changeDate.text == _defaultCutoffDate &&
        _changeTime.text == _defaultCutoffTime) {
      return _defaultCutoff;
    }
    final wall = _dateTime(_changeDate, _changeTime);
    if (wall == null || wall.year < 1 || wall.year > 9999) {
      throw MedicationProblem.cutoff;
    }
    return IcalDate(wall, _zone, allDay: false).instant(omitGap: true) ??
        (throw MedicationProblem.cutoff);
  }

  MedicationPlan _plan() {
    final start = _dateTime(_firstDate, _firstTime);
    if (start == null) throw MedicationProblem.firstDose;
    final callLead = _callAlarm ? int.tryParse(_lead.text.trim()) : null;
    final callTime = parseTimeInput(_callTime.text, _dates);
    if (_callAlarm && (callLead == null || callTime == null)) {
      throw MedicationProblem.call;
    }
    final skips = <DateTime>{};
    for (final line in _skips.text.split('\n')) {
      if (line.trim().isEmpty) continue;
      skips.add(
        parseDateInput(line, _dates) ?? (throw MedicationProblem.skips),
      );
    }
    return MedicationPlan(
      name: _name.text.trim(),
      unit: _unitPreset?.name ?? _unit.text,
      unitPreset: _unitPreset,
      person: _person.text.trim(),
      doctor: _doctor.text.trim(),
      phone: _phone.text.trim(),
      start: start,
      zone: _zone,
      packs: _packs.map((pack) => pack.value(_dates)).toList(),
      skips: skips.toList()..sort(),
      doseAlarm: _doseAlarm,
      callLead: callLead,
      callTime: callTime?.inMinutes ?? 480,
    );
  }

  MedicationUsage _usage(DateTime? cutoff) =>
      cutoff == null ? const MedicationUsage() : _history!.usageBefore(cutoff);

  String _unitLabel(MedicationPlan plan, int count) {
    final preset = plan.unitPreset;
    return preset == null
        ? plan.unit
        : medicationUnitLabel(_dates.l10n, preset, count);
  }

  MedicationChange change(Uri calendar, {bool ended = false}) {
    final plan = ended ? _history!.state.plan : _plan();
    final cutoff = _cutoff();
    final schedule = scheduleMedication(
      plan,
      cutoff: cutoff,
      usage: _usage(cutoff),
      ended: ended,
    );
    final l = _dates.l10n;
    final oldCall = _history?.state.call;
    final oldCallRemains =
        oldCall != null &&
        cutoff != null &&
        plan.instant(oldCall)?.isBefore(cutoff) == true;
    final state = MedicationState(
      _history?.state.id ?? randomCalendarUid(),
      (_history?.state.revision ?? 0) + 1,
      plan,
      schedule.last,
      schedule.callBeforeCutoff
          ? (oldCallRemains ? oldCall : null)
          : schedule.call,
      ended: ended,
      calendar: calendar,
    );
    return MedicationChange(
      calendar: calendar,
      state: state,
      history: _history,
      cutoff: cutoff,
      drafts: medicationDrafts(
        state,
        schedule,
        calendar,
        packNote: (pack, end) =>
            l.medicationPackEnd(pack, medicationMoment(_dates, end)),
        splitNote: l.medicationSplit,
        unitLabel: (count) => _unitLabel(plan, count),
        callTitle: l.medicationCallTitle,
        supplyNote: (end) =>
            l.medicationSupplyEnd(medicationMoment(_dates, end)),
        phoneNote: l.medicationPhoneNote,
      ),
    );
  }

  void _edit([VoidCallback? update]) => setState(() {
    update?.call();
    edited = true;
  });

  void addPack() {
    if (!widget.enabled || _packs.length == medicationPackLimit) return;
    final pack = _packs.last.copy();
    _edit(() => _packs.add(pack));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _packs.contains(pack)) pack.quantityFocus.requestFocus();
    });
  }

  void focusSummary() => _summary.requestFocus();

  void _removePack(int index) {
    final removed = _packs[index];
    _edit(() => _packs.removeAt(index));
    _packs[index.clamp(0, _packs.length - 1)].quantityFocus.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) => removed.dispose());
  }

  String _description(MedicationPlan plan, MedicationSchedule schedule) {
    final l = _dates.l10n;
    final groups = <int, List<MedicationDose>>{};
    for (final dose in schedule.doses) {
      groups.putIfAbsent(dose.pack, () => []).add(dose);
    }
    String date(DateTime at) => medicationMoment(_dates, at);
    return [
      plan.forPerson(plan.name),
      if (schedule.doses.isEmpty) l.medicationNoFuture,
      for (final MapEntry(key: pack, value: doses) in groups.entries) ...[
        l.medicationSummaryPack(
          pack + 1,
          doses.length == 1
              ? date(doses.first.at)
              : '${date(doses.first.at)} – ${date(doses.last.at)}',
          doses.length,
          doses.first.units,
          _unitLabel(plan, doses.first.units),
        ),
        for (final dose in doses)
          if (dose.fromNext > 0)
            l.medicationSummarySplit(
              date(dose.at),
              l.medicationSplit(dose.fromNext, _unitLabel(plan, dose.fromNext)),
            ),
      ],
      if (schedule.remainder > 0)
        l.medicationRemainder(
          schedule.remainder,
          _unitLabel(plan, schedule.remainder),
        ),
      if (schedule.call case final call?)
        l.medicationSummaryCall(
          l.medicationCallTitle(plan.callSubject),
          date(call),
        )
      else if (plan.doctor.isNotEmpty || plan.phone.isNotEmpty)
        [plan.doctor, plan.phone].where((value) => value.isNotEmpty).join(', '),
      if (schedule.callBeforeCutoff) l.medicationPastCall,
    ].join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final l = _dates.l10n;
    final enabled = widget.enabled;
    String summary;
    var lastUsed = -1;
    try {
      final cutoff = _cutoff();
      final usage = _usage(cutoff);
      for (final pack in usage.units.keys) {
        if (pack > lastUsed) lastUsed = pack;
      }
      final plan = _plan();
      summary = _description(
        plan,
        scheduleMedication(plan, cutoff: cutoff, usage: usage),
      );
    } on MedicationProblem catch (problem) {
      summary = medicationProblemText(l, problem);
    } on Exception {
      summary = l.unsupportedEdit;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        _field(_name, l.medicationName, autofocus: widget.autofocus),
        _row(
          selectField(
            l.medicationUnit,
            _unitPreset?.index ?? MedicationUnit.values.length,
            [
              for (final preset in MedicationUnit.values)
                medicationUnitLabel(l, preset, 1),
              l.medicationCustomUnit,
            ],
            enabled
                ? (index) => _edit(() {
                    _unitPreset = index < MedicationUnit.values.length
                        ? MedicationUnit.values[index]
                        : null;
                  })
                : null,
          ),
          _field(_person, l.medicationPerson),
        ),
        if (_unitPreset == null) _field(_unit, l.medicationCustomUnit),
        _row(
          _field(_doctor, l.medicationDoctor),
          _field(_phone, l.medicationPhone),
        ),
        _row(
          _field(_firstDate, l.medicationFirstDate, hint: _dates.dateHint),
          _field(_firstTime, l.medicationFirstTime, hint: _clock(1140)),
        ),
        if (_history != null) ...[
          _row(
            _field(_changeDate, l.medicationFromDate, hint: _dates.dateHint),
            _field(_changeTime, l.medicationFromTime, hint: _clock(1140)),
          ),
          if (_history!.state.ended) Text(l.medicationEnded),
        ],
        for (final (index, pack) in _packs.indexed)
          _pack(
            context,
            pack,
            index,
            removable: index > lastUsed && _packs.length > 1,
          ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Tooltip(
            message: withKeys(l.medicationAddPack, 'Alt+A'),
            child: OutlinedButton.icon(
              onPressed: enabled && _packs.length < medicationPackLimit
                  ? addPack
                  : null,
              icon: const Icon(Icons.add),
              label: Text(l.medicationAddPack),
            ),
          ),
        ),
        _field(
          _skips,
          l.medicationSkips,
          hint: _dates.dateHint,
          multiline: true,
        ),
        CalendarToggleTile(
          title: Text(l.medicationDoseAlarm),
          value: _doseAlarm,
          onChanged: enabled
              ? (value) => _edit(() => _doseAlarm = value)
              : null,
          contentPadding: EdgeInsets.zero,
        ),
        CalendarToggleTile(
          title: Text(l.medicationCallAlarm),
          value: _callAlarm,
          onChanged: enabled
              ? (value) => _edit(() => _callAlarm = value)
              : null,
          contentPadding: EdgeInsets.zero,
        ),
        if (_callAlarm)
          _row(
            _field(_lead, l.medicationLead),
            _field(_callTime, l.medicationCallTime, hint: _clock(480)),
          ),
        Tooltip(
          message: withKeys(l.medicationSummary, 'Alt+S'),
          child: Focus(
            focusNode: _summary,
            onFocusChange: (focused) {
              setState(() {});
              if (_summary.context case final context? when focused) {
                Scrollable.ensureVisible(context, alignment: 1);
              }
            },
            child: FocusOutline(
              enabled: _summary.hasFocus,
              around: true,
              child: OutlinedPanel(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 8,
                    children: [
                      Text(
                        l.medicationSummary,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text(summary),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _pack(
    BuildContext context,
    _PackFields pack,
    int index, {
    required bool removable,
  }) {
    final l = _dates.l10n;
    return Padding(
      key: ObjectKey(pack),
      padding: const EdgeInsets.only(top: 6),
      child: OutlinedPanel(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l.medicationPack(index + 1),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: withKeys(
                      l.medicationRemovePack(index + 1),
                      'Enter',
                    ),
                    onPressed: widget.enabled && removable
                        ? () => _removePack(index)
                        : null,
                    icon: const Icon(Icons.remove_circle_outline),
                  ),
                ],
              ),
              _row(
                _field(
                  pack.units,
                  l.medicationPackUnits,
                  focus: pack.quantityFocus,
                ),
                _field(pack.dose, l.medicationDoseUnits),
              ),
              selectField(
                l.medicationFrequency,
                pack.weekly ? 1 : 0,
                [l.medicationDaily, l.medicationWeekdays],
                widget.enabled
                    ? (value) => _edit(() => pack.weekly = value == 1)
                    : null,
              ),
              if (pack.weekly)
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (var offset = 0; offset < 7; offset++)
                      _weekday(
                        pack,
                        ((_dates.firstWeekday - 1 + offset) % 7) + 1,
                      ),
                  ],
                ),
              if (pack.weekly)
                _field(pack.weeklyTime, l.medicationDoseTime, hint: _clock(390))
              else
                _field(
                  pack.dailyTimes,
                  l.medicationDoseTimes,
                  hint: [420, 720, 1140].map(_clock).join(', '),
                ),
              _field(pack.notes, l.medicationDoseNotes, multiline: true),
            ],
          ),
        ),
      ),
    );
  }

  Widget _weekday(_PackFields pack, int day) {
    final selected = pack.days.contains(day);
    return Semantics(
      selected: selected,
      child: OutlinedButton(
        onPressed: widget.enabled
            ? () => _edit(() {
                if (selected) {
                  pack.days.remove(day);
                } else {
                  pack.days.add(day);
                }
              })
            : null,
        child: Text(
          '${selected ? '✓ ' : ''}${_dates.weekday(DateTime.utc(2026, 11, 30 + day - 1))}',
        ),
      ),
    );
  }

  Widget _row(Widget first, Widget second) => LayoutBuilder(
    builder: (context, constraints) =>
        constraints.maxWidth < scaledExtent(context, 390)
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [first, second],
          )
        : Row(
            children: [
              Expanded(child: first),
              const SizedBox(width: 10),
              Expanded(child: second),
            ],
          ),
  );

  Widget _field(
    TextEditingController controller,
    String label, {
    String? hint,
    FocusNode? focus,
    bool multiline = false,
    bool autofocus = false,
  }) => TextField(
    controller: controller,
    autofocus: autofocus,
    enabled: widget.enabled,
    focusNode: focus,
    minLines: 1,
    maxLines: multiline ? 3 : 1,
    onChanged: (_) => _edit(),
    decoration: InputDecoration(labelText: label, hintText: hint),
  );
}

class _PackFields {
  _PackFields(MedicationPack pack, String Function(int) clock)
    : units = TextEditingController(text: '${pack.units}'),
      dose = TextEditingController(text: '${pack.perDose}'),
      dailyTimes = TextEditingController(
        text:
            (pack.weekdays.isEmpty ? pack.times : MedicationPack.initial.times)
                .map(clock)
                .join(', '),
      ),
      weeklyTime = TextEditingController(
        text: clock(pack.weekdays.isEmpty ? 390 : pack.times.first),
      ),
      notes = TextEditingController(text: pack.notes),
      weekly = pack.weekdays.isNotEmpty,
      days = pack.weekdays.toSet();

  _PackFields.copyOf(_PackFields pack)
    : units = TextEditingController(text: pack.units.text),
      dose = TextEditingController(text: pack.dose.text),
      dailyTimes = TextEditingController(text: pack.dailyTimes.text),
      weeklyTime = TextEditingController(text: pack.weeklyTime.text),
      notes = TextEditingController(text: pack.notes.text),
      weekly = pack.weekly,
      days = pack.days.toSet();

  final TextEditingController units;
  final TextEditingController dose;
  final TextEditingController dailyTimes;
  final TextEditingController weeklyTime;
  final TextEditingController notes;
  final FocusNode quantityFocus = FocusNode();
  final Set<int> days;
  bool weekly;

  _PackFields copy() => _PackFields.copyOf(this);

  MedicationPack value(Dates dates) {
    final supply = int.tryParse(units.text.trim());
    final perDose = int.tryParse(dose.text.trim());
    if (supply == null || perDose == null) throw MedicationProblem.pack;
    if (weekly && days.isEmpty) throw MedicationProblem.times;
    int minute(String text) =>
        parseTimeInput(text, dates)?.inMinutes ??
        (throw MedicationProblem.times);
    return MedicationPack(
      supply,
      perDose,
      weekly
          ? [minute(weeklyTime.text)]
          : dailyTimes.text.split(',').map(minute).toList(),
      weekdays: days.toList()..sort(),
      notes: notes.text.trim(),
    );
  }

  void dispose() {
    for (final field in [units, dose, dailyTimes, weeklyTime, notes]) {
      field.dispose();
    }
    quantityFocus.dispose();
  }
}
