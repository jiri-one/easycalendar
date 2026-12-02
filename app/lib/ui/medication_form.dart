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
      MedicationProblem.stock => l.medicationBadStock,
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
  num count,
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
  ({DateTime at, int pack, String value})? _stockInput;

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

  String _unitLabel(MedicationPlan plan, num count) {
    final preset = plan.unitPreset;
    return preset == null
        ? plan.unit
        : medicationUnitLabel(_dates.l10n, preset, count);
  }

  ({int pack, int hundredths})? _stockAt(
    MedicationPlan plan,
    MedicationUsage usage,
  ) {
    final first = usage.units.keys.fold(0, (a, b) => a > b ? a : b);
    for (var index = first; index < plan.packs.length; index++) {
      final available =
          medicationHundredths(plan.packs[index].units) -
          medicationHundredths(usage.units[index] ?? 0);
      if (available > 0) return (pack: index, hundredths: available);
    }
    return null;
  }

  MedicationStock? _adjustment(
    MedicationPlan plan,
    MedicationUsage usage,
    DateTime? cutoff,
  ) {
    final input = _stockInput;
    if (input == null || input.at != cutoff) return null;
    final stock = _stockAt(plan, usage);
    if (stock == null || input.pack != stock.pack) return null;
    final amount = _parseQuantity(input.value);
    if (amount == null || !validMedicationQuantity(amount, allowZero: true)) {
      throw MedicationProblem.stock;
    }
    final delta = stock.hundredths - medicationHundredths(amount);
    return delta == 0
        ? null
        : (at: input.at, pack: input.pack, hundredths: delta);
  }

  MedicationUsage _withStock(
    MedicationUsage usage,
    MedicationStock? adjustment,
  ) {
    if (adjustment == null) return usage;
    final consumed = medicationHundredths(usage.units[adjustment.pack] ?? 0);
    return MedicationUsage(
      units: {
        ...usage.units,
        adjustment.pack: medicationQuantity(consumed + adjustment.hundredths),
      },
      last: usage.last,
    );
  }

  MedicationChange change(Uri calendar, {bool ended = false}) {
    final plan = ended ? _history!.state.plan : _plan();
    final cutoff = _cutoff();
    final usage = _usage(cutoff);
    final adjustment = ended ? null : _adjustment(plan, usage, cutoff);
    final schedule = scheduleMedication(
      plan,
      cutoff: cutoff,
      now: widget.now,
      usage: _withStock(usage, adjustment),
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
      stock: [
        for (final item in _history?.state.stock ?? const <MedicationStock>[])
          if (cutoff == null || !item.at.isAfter(cutoff)) item,
        ?adjustment,
      ],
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
        splitNote: (amount, unit) =>
            l.medicationSplit(medicationQuantityText(amount), unit),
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
      for (final MapEntry(key: pack, value: doses) in groups.entries)
        ..._packSummary(plan, pack, doses),
      if (schedule.remainder > 0)
        '${date(schedule.last!)} • ${l.medicationRemainder(medicationQuantityText(schedule.remainder), _unitLabel(plan, schedule.remainder))}',
      if (schedule.call case final call?)
        l.medicationSummaryCall(
          l.medicationCallTitle(plan.callSubject),
          date(call),
        )
      else if (plan.doctor.isNotEmpty || plan.phone.isNotEmpty)
        [plan.doctor, plan.phone].where((value) => value.isNotEmpty).join(', '),
      if (schedule.callBeforeCutoff) l.medicationPastCall,
      if (schedule.callAdjusted) l.medicationCallAdjusted,
    ].join('\n');
  }

  Iterable<String> _packSummary(
    MedicationPlan plan,
    int pack,
    List<MedicationDose> doses,
  ) sync* {
    final l = _dates.l10n;
    final size = plan.packs[pack].perDose;
    final full = doses.where((dose) => dose.units == size).toList();
    String date(DateTime at) => medicationMoment(_dates, at);
    if (full.isNotEmpty) {
      final first = date(full.first.at);
      yield l.medicationSummaryPack(
        pack + 1,
        full.length == 1 ? first : '$first – ${date(full.last.at)}',
        full.length,
        medicationQuantityText(size),
        _unitLabel(plan, size),
      );
    }
    for (final dose in full) {
      if (dose.fromNext > 0) {
        yield l.medicationSummarySplit(
          date(dose.at),
          l.medicationSplit(
            medicationQuantityText(dose.fromNext),
            _unitLabel(plan, dose.fromNext),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = _dates.l10n;
    final enabled = widget.enabled;
    String summary;
    var lastUsed = -1;
    ({int pack, int hundredths})? stock;
    DateTime? cutoff;
    try {
      cutoff = _cutoff();
      final usage = _usage(cutoff);
      for (final pack in usage.units.keys) {
        if (pack > lastUsed) lastUsed = pack;
      }
      final plan = _plan();
      if (cutoff != null) stock = _stockAt(plan, usage);
      summary = _description(
        plan,
        scheduleMedication(
          plan,
          cutoff: cutoff,
          now: widget.now,
          usage: _withStock(usage, _adjustment(plan, usage, cutoff)),
        ),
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
          if (cutoff != null && stock != null) _stockField(cutoff, stock),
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
            child: Padding(
              padding: const EdgeInsets.all(5),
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
        ),
      ],
    );
  }

  Widget _stockField(DateTime cutoff, ({int pack, int hundredths}) stock) {
    final input = _stockInput;
    return TextFormField(
      key: ValueKey((cutoff, stock)),
      enabled: widget.enabled,
      initialValue: input?.at == cutoff && input?.pack == stock.pack
          ? input!.value
          : medicationQuantityText(medicationQuantity(stock.hundredths)),
      decoration: InputDecoration(
        labelText: _dates.l10n.medicationStock,
        helperText: _dates.l10n.medicationPack(stock.pack + 1),
      ),
      onChanged: (value) => _edit(
        () => _stockInput = (at: cutoff, pack: stock.pack, value: value),
      ),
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
    final supply = _parseQuantity(units.text);
    final perDose = _parseQuantity(dose.text);
    if (supply == null ||
        perDose == null ||
        !validMedicationQuantity(supply) ||
        !validMedicationQuantity(perDose)) {
      throw MedicationProblem.pack;
    }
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

num? _parseQuantity(String text) =>
    num.tryParse(text.trim().replaceAll(',', '.'));
