import 'package:material_ui/material_ui.dart';
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar_time.dart';
import '../core/event_edit.dart';
import '../core/medication_edit.dart';
import '../core/medication_plan.dart';
import '../core/medication_text.dart';
import 'event_reminders.dart';
import 'presentation.dart';

MedicationText medicationTexts(Dates dates) =>
    MedicationText(dates.l10n.localeName, dates.locale);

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
  late final MedicationText _texts;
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
  late final TextEditingController _eveningTime;
  late final List<_PackFields> _packs;
  late final DateTime _defaultCutoff;
  late final String _defaultCutoffDate;
  late final String _defaultCutoffTime;
  late bool _doseAlarm;
  late bool _eveningAlarm;
  late bool _callAlarm;
  late MedicationUnit? _unitPreset;
  final _summary = FocusNode(debugLabel: 'Medication summary');
  bool _ready = false;
  bool edited = false;
  ({DateTime at, int pack, String value})? _stockInput;
  var _stockReset = 0;

  MedicationHistory? get _history => widget.history;
  tz.Location get _zone => _history?.state.plan.zone ?? widget.zone;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready) return;
    _ready = true;
    _dates = Dates(context);
    _texts = medicationTexts(_dates);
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
    _eveningAlarm = plan?.eveningReminderTime != null;
    _eveningTime = TextEditingController(
      text: _clock(plan?.eveningReminderTime ?? defaultEveningReminderTime),
    );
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
      _eveningTime,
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
    final eveningTime = _eveningAlarm
        ? parseTimeInput(_eveningTime.text, _dates)?.inMinutes ??
              (throw MedicationProblem.eveningReminder)
        : null;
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
      eveningReminderTime: eveningTime,
      callLead: callLead,
      callTime: callTime?.inMinutes ?? 480,
    );
  }

  MedicationUsage _usage(DateTime? cutoff) =>
      cutoff == null ? const MedicationUsage() : _history!.usageBefore(cutoff);

  num? _stockAmount(
    MedicationPlan plan,
    MedicationUsage usage,
    DateTime? cutoff,
  ) {
    final input = _stockInput;
    if (input == null ||
        input.at != cutoff ||
        input.pack != medicationStockAt(plan, usage)?.pack) {
      return null;
    }
    return _parseQuantity(input.value) ??
        (throw plan.packNumbers.where((pack) => pack == input.pack).length > 1
            ? MedicationProblem.stockCapacity
            : MedicationProblem.stock);
  }

  MedicationChange change(Uri calendar) {
    final plan = _plan();
    final cutoff = _cutoff();
    final usage = _usage(cutoff);
    return MedicationChange.save(
      plan,
      calendar,
      previewMedication(
        plan,
        cutoff: cutoff,
        now: widget.now,
        usage: usage,
        remainingUnits: _stockAmount(plan, usage, cutoff),
      ),
      _texts,
      id: _history?.state.id ?? randomCalendarUid(),
      history: _history,
      cutoff: cutoff,
    );
  }

  MedicationChange end() => MedicationChange.end(_history!, _cutoff()!);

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

  int _physicalPack(int index) =>
      _packs
          .take(index + 1)
          .where((pack) => !pack.continuesPreviousPack)
          .length -
      1;

  // A kept field state would go on showing a count the model no longer uses.
  void _discardStockFrom(int pack) {
    if (_stockInput case final input? when input.pack >= pack) {
      _stockInput = null;
      _stockReset++;
    }
  }

  void _removePack(int index) {
    final removed = _packs[index];
    final changed = _physicalPack(index);
    _edit(() {
      _packs.removeAt(index);
      if (!removed.continuesPreviousPack && index < _packs.length) {
        _packs[index].continuesPreviousPack = false;
      }
      _discardStockFrom(changed);
    });
    _packs[index.clamp(0, _packs.length - 1)].quantityFocus.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) => removed.dispose());
  }

  @override
  Widget build(BuildContext context) {
    final l = _dates.l10n;
    final enabled = widget.enabled;
    final packNumbers = medicationPackNumbers(
      _packs.map((pack) => pack.continuesPreviousPack),
    );
    String summary;
    MedicationDoseOverview? records;
    var lastUsed = -1;
    ({int pack, int hundredths})? stock;
    DateTime? cutoff;
    try {
      records = _history?.doseOverview(widget.now);
      cutoff = _cutoff();
      final usage = _usage(cutoff);
      for (final pack in usage.units.keys) {
        if (pack > lastUsed) lastUsed = pack;
      }
      final plan = _plan();
      if (cutoff != null) stock = medicationStockAt(plan, usage);
      summary = _texts.summary(
        plan,
        previewMedication(
          plan,
          cutoff: cutoff,
          now: widget.now,
          usage: usage,
          remainingUnits: _stockAmount(plan, usage, cutoff),
        ).schedule,
      );
    } on MedicationProblem catch (problem) {
      summary = medicationProblemMessage(l.localeName, problem);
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
                _texts.unit(preset, 1),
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
            packNumbers[index] + 1,
            removable: index > lastUsed && _packs.length > 1,
          ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: calendarTooltip(
            withKeys(l.medicationAddPack, 'Alt+A'),
            control: true,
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
          title: Text(l.medicationEveningAlarm),
          value: _eveningAlarm,
          onChanged: enabled
              ? (value) => _edit(() => _eveningAlarm = value)
              : null,
          contentPadding: EdgeInsets.zero,
        ),
        if (_eveningAlarm)
          _field(
            _eveningTime,
            l.medicationEveningTime,
            hint: _clock(defaultEveningReminderTime),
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
        calendarTooltip(
          withKeys(l.medicationSummary, 'Alt+S'),
          control: true,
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
                        if (records case final overview?) ...[
                          for (final MapEntry(key: pack, value: count)
                              in overview.packs.entries)
                            Text(
                              l.medicationTakenCount(
                                l.medicationPack(pack + 1),
                                count.taken,
                                count.due,
                              ),
                            ),
                          if (overview.missing.isNotEmpty) ...[
                            Text(
                              l.medicationMissingRecords,
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            for (final event in overview.missing)
                              Text(
                                '${_texts.moment(event.start)} · ${event.title}',
                              ),
                            if (overview.more > 0)
                              Text(l.medicationMoreMissing(overview.more)),
                          ],
                        ],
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
      key: ValueKey((cutoff, stock, _stockReset)),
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
    int index,
    int number, {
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
                      _texts.packLabel(
                        number,
                        doseChange: pack.continuesPreviousPack,
                      ),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  calendarTooltip(
                    withKeys(
                      pack.continuesPreviousPack
                          ? l.medicationRemoveDoseChange
                          : l.medicationRemovePack(number),
                      'Enter',
                    ),
                    control: true,
                    child: IconButton(
                      onPressed: widget.enabled && removable
                          ? () => _removePack(index)
                          : null,
                      icon: const Icon(Icons.remove_circle_outline),
                    ),
                  ),
                ],
              ),
              if (index > 0)
                calendarTooltip(
                  withKeys(l.medicationContinuePack, 'Space'),
                  control: true,
                  child: CalendarToggleTile(
                    title: Text(l.medicationContinuePack),
                    checkbox: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                    value: pack.continuesPreviousPack,
                    onChanged: widget.enabled
                        ? (value) => _edit(() {
                            pack.continuesPreviousPack = value;
                            _discardStockFrom(_physicalPack(index - 1));
                          })
                        : null,
                  ),
                ),
              _row(
                _field(
                  pack.units,
                  pack.continuesPreviousPack
                      ? l.medicationContinuationUnits
                      : l.medicationPackUnits,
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
              _field(
                pack.notes,
                pack.continuesPreviousPack
                    ? l.medicationDoseChangeNotes
                    : l.medicationDoseNotes,
                multiline: true,
              ),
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
      continuesPreviousPack = pack.continuesPreviousPack,
      days = pack.weekdays.toSet();

  _PackFields.copyOf(_PackFields pack)
    : units = TextEditingController(text: pack.units.text),
      dose = TextEditingController(text: pack.dose.text),
      dailyTimes = TextEditingController(text: pack.dailyTimes.text),
      weeklyTime = TextEditingController(text: pack.weeklyTime.text),
      notes = TextEditingController(text: pack.notes.text),
      weekly = pack.weekly,
      continuesPreviousPack = false,
      days = pack.days.toSet();

  final TextEditingController units;
  final TextEditingController dose;
  final TextEditingController dailyTimes;
  final TextEditingController weeklyTime;
  final TextEditingController notes;
  final FocusNode quantityFocus = FocusNode();
  final Set<int> days;
  bool weekly;
  bool continuesPreviousPack;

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
      weekdays: weekly ? (days.toList()..sort()) : const [],
      notes: notes.text.trim(),
      continuesPreviousPack: continuesPreviousPack,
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
