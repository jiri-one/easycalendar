import 'package:material_ui/material_ui.dart';
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar_time.dart';
import '../core/event_edit.dart';
import '../data/account_service.dart';
import '../data/event_writer.dart';
import '../l10n/app_localizations.dart';
import 'presentation.dart';

// Esc closes it as Cancel does, even from a text field, while a click outside must not.
Future<T?> editDialog<T>(BuildContext context, Widget child) =>
    showGeneralDialog<T>(
      context: context,
      barrierColor: const Color(0x35000000),
      transitionDuration: Duration.zero,
      pageBuilder: (dialog, _, _) => Actions(
        actions: {
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) => Navigator.maybePop(dialog),
          ),
        },
        child: child,
      ),
    );

Widget editorPanel(Widget child, {double width = 590}) => Center(
  child: Padding(
    padding: const EdgeInsets.all(20),
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width),
      child: OutlinedPanel(
        child: Padding(padding: const EdgeInsets.all(20), child: child),
      ),
    ),
  ),
);

Widget dialogPanel(
  BuildContext context, {
  String? title,
  required List<Widget> children,
  List<Widget>? actions,
  double width = 590,
}) => editorPanel(
  SingleChildScrollView(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title != null)
          Text(title, style: Theme.of(context).textTheme.titleLarge),
        ...children,
        if (actions != null) dialogActions(actions),
      ],
    ),
  ),
  width: width,
);

Widget dialogActions(List<Widget> children) => Wrap(
  alignment: WrapAlignment.end,
  spacing: 8,
  runSpacing: 8,
  children: children,
);

Widget escButton(
  String label,
  VoidCallback? onPressed, {
  bool autofocus = false,
}) => calendarTooltip(
  'Esc',
  control: true,
  child: TextButton(
    autofocus: autofocus,
    onPressed: onPressed,
    child: Text(label),
  ),
);

bool needsSync(Object error) =>
    error == CalendarError.writeNeedsSync || error is PartialCalendarWrite;

mixin BusyAction<T extends StatefulWidget> on State<T> {
  bool busy = false;
  Object? error;
  // Unlike [error], a later success keeps it: only a sync brings the cache up to date.
  bool syncFirst = false;

  Future<void> runBusy<E extends Object>(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } on E catch (failure) {
      if (mounted) {
        setState(() {
          error = failure;
          syncFirst |= needsSync(failure);
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }
}

DateTime? parseDateInput(String input, Dates dates) {
  final value = input.trim();
  if (value.isEmpty) return null;
  final iso = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})$').firstMatch(value);
  if (iso != null) {
    final year = int.parse(iso[1]!);
    final month = int.parse(iso[2]!);
    final day = int.parse(iso[3]!);
    final date = DateTime.utc(year, month, day);
    return year > 0 && date.month == month && date.day == day ? date : null;
  }
  final format = dates.dateFormat;
  final normalized = format.pattern!.contains('. ')
      ? value.replaceAllMapped(RegExp(r'\.\s*(?=\d)'), (_) => '. ')
      : value;
  try {
    return format.parseStrict(normalized, true);
  } on FormatException {
    return null;
  }
}

Duration? parseTimeInput(String input, Dates dates) {
  final value = input.trim();
  final match = RegExp(r'^(\d{1,2}):?(\d{2})$').firstMatch(value);
  if (match != null) {
    final hour = int.parse(match[1]!);
    final minute = int.parse(match[2]!);
    return hour < 24 && minute < 60
        ? Duration(hours: hour, minutes: minute)
        : null;
  }
  try {
    final parsed = dates.clockFormat.parseStrict(value, true);
    return Duration(hours: parsed.hour, minutes: parsed.minute);
  } on FormatException {
    return null;
  }
}

const _presets = [
  Duration.zero,
  Duration(minutes: 5),
  Duration(minutes: 10),
  Duration(minutes: 15),
  Duration(minutes: 30),
  Duration(hours: 1),
  Duration(days: 1),
  Duration(days: 2),
  Duration(days: 3),
  Duration(days: 7),
];

String _offsetText(AppLocalizations l, Duration length) {
  final value = length.abs();
  if (value.inDays > 0 &&
      value.inDays % 7 == 0 &&
      value.inSeconds % 86400 == 0) {
    return l.weekOffset(value.inDays ~/ 7);
  }
  if (value.inDays > 0 && value.inSeconds % 86400 == 0) {
    return l.dayOffsetLabel(value.inDays);
  }
  if (value.inHours > 0 && value.inSeconds % 3600 == 0) {
    return l.hourOffset(value.inHours);
  }
  if (value.inSeconds % 60 != 0) {
    return '${value.inMinutes}m ${value.inSeconds % 60}s';
  }
  return l.minuteOffset(value.inMinutes);
}

String alarmLabel(BuildContext context, EventAlarm alarm, bool allDay) {
  final l = AppLocalizations.of(context);
  if (alarm.before case final before?) {
    return _beforeLabel(context, before, allDay);
  }
  final trigger = alarm.trigger;
  final action = switch (alarm.action?.toUpperCase()) {
    'DISPLAY' => l.reminderDisplay,
    'AUDIO' => l.reminderAudio,
    'EMAIL' => l.reminderEmail,
    _ => alarm.action ?? l.reminders,
  };
  if (trigger == null) return action;
  final raw = trigger.rawValue;
  if (raw.startsWith(RegExp(r'[+-]?P'))) {
    try {
      final length = IcalDuration.parse(raw.replaceFirst('-', '')).approximate;
      final end = trigger.parameter('RELATED')?.toUpperCase() == 'END';
      if (alarm.action?.toUpperCase() == 'DISPLAY' &&
          !end &&
          alarm.original?.property('REPEAT') == null) {
        if (raw.startsWith('-') || length == Duration.zero) {
          return _beforeLabel(context, length, allDay);
        }
        if (allDay && length < const Duration(days: 1)) {
          return _beforeLabel(context, Duration.zero - length, allDay);
        }
      }
      final edge = end ? l.relativeEnd : l.relativeStart;
      final offset = raw.startsWith('-')
          ? l.reminderBefore(_offsetText(l, length))
          : l.reminderAfter(_offsetText(l, length));
      return '$action · $offset · $edge';
    } on FormatException {
      return '$action · $raw';
    }
  }
  var time = raw;
  try {
    final date = IcalDate.parse(raw, tz.UTC);
    if (!date.allDay) {
      final formats = Dates(context);
      time =
          '${formats.shortDate(date.wall)} ${formats.time(date.wall)}${raw.endsWith('Z') ? ' UTC' : ''}';
    }
  } on FormatException {
    // An unreadable trigger is shown as written.
  }
  return '$action · ${l.absoluteReminder} · $time';
}

String _beforeLabel(BuildContext context, Duration before, bool allDay) {
  final l = AppLocalizations.of(context);
  if (before == Duration.zero) return l.atStart;
  if (allDay &&
      before.inSeconds % 86400 != 0 &&
      before.inSeconds % 60 == 0 &&
      before > const Duration(days: -1)) {
    final days = (before.inMinutes + 1439) ~/ 1440;
    final time = Dates(context)
        .time(DateTime.utc(2000).add(Duration(days: days) - before));
    return days == 0
        ? l.reminderOnDay(time)
        : l.reminderAtTime(l.dayOffsetLabel(days), time);
  }
  return before.isNegative
      ? l.reminderAfter(_offsetText(l, before))
      : l.reminderBefore(_offsetText(l, before));
}

class ReminderList extends StatelessWidget {
  const ReminderList(
    this.alarms, {
    super.key,
    required this.allDay,
    required this.onChanged,
  });
  final List<EventAlarm> alarms;
  final bool allDay;
  final ValueChanged<List<EventAlarm>> onChanged;

  Future<void> _change(BuildContext context, [int? index]) async {
    final alarm = await editDialog<EventAlarm>(
      context,
      _ReminderPicker(allDay: allDay),
    );
    if (context.mounted && alarm != null) {
      onChanged([
        for (var i = 0; i < alarms.length; i++) i == index ? alarm : alarms[i],
        if (index == null) alarm,
      ]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < alarms.length; i++)
          Row(
            children: [
              const Icon(Icons.notifications_none, size: 19),
              const SizedBox(width: 10),
              Expanded(child: Text(alarmLabel(context, alarms[i], allDay))),
              calendarTooltip(
                l.editReminder,
                control: true,
                child: IconButton(
                  onPressed: () => _change(context, i),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                ),
              ),
              calendarTooltip(
                l.removeReminder,
                control: true,
                child: IconButton(
                  onPressed: () => onChanged([...alarms]..removeAt(i)),
                  icon: const Icon(Icons.close, size: 18),
                ),
              ),
            ],
          ),
        if (alarms.isNotEmpty) const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () => _change(context),
          icon: const Icon(Icons.add),
          label: Text(l.addReminder),
        ),
      ],
    );
  }
}

class _ReminderPicker extends StatefulWidget {
  const _ReminderPicker({required this.allDay});
  final bool allDay;

  @override
  State<_ReminderPicker> createState() => _ReminderPickerState();
}

class _ReminderPickerState extends State<_ReminderPicker> {
  final _amount = TextEditingController(text: '1');
  final _time = TextEditingController();
  bool _initialized = false;
  int _mode = 0;
  int _unit = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    _time.text = Dates(context).time(DateTime.utc(2000, 1, 1, 9));
  }

  @override
  void dispose() {
    _amount.dispose();
    _time.dispose();
    super.dispose();
  }

  bool get _custom => _mode == _presets.length;
  bool get _onDay => _mode == _presets.length + 1;
  bool get _daysBefore => _mode == _presets.length + 2;

  Duration? get _offset {
    if (_mode < _presets.length) return _presets[_mode];
    final time = parseTimeInput(_time.text, Dates(context));
    if (_onDay) return time == null ? null : Duration.zero - time;
    final amount = int.tryParse(_amount.text);
    if (amount == null || amount < 1 || amount > 99999) return null;
    if (_custom) {
      return Duration(minutes: amount * const [1, 60, 1440, 10080][_unit]);
    }
    return time == null ? null : Duration(days: amount) - time;
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final choices = [
      for (final offset in _presets)
        offset == Duration.zero
            ? l.atStart
            : l.reminderBefore(_offsetText(l, offset)),
      l.customReminder,
      if (widget.allDay) ...[l.onDayReminder, l.allDayReminder],
    ];
    final offset = _offset;
    return dialogPanel(
      context,
      title: l.addReminder,
      children: [
        const SizedBox(height: 16),
        selectField(
          l.reminders,
          _mode,
          choices,
          (value) => setState(() => _mode = value),
        ),
        if (_custom || _daysBefore) ...[
          const SizedBox(height: 12),
          TextField(
            controller: _amount,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: _daysBefore ? l.dayOffset : l.amount,
            ),
          ),
        ],
        if (_custom) ...[
          const SizedBox(height: 12),
          selectField(l.unit, _unit, [
            l.minutes,
            l.hours,
            l.days,
            l.weeks,
          ], (value) => setState(() => _unit = value)),
        ],
        if (_onDay || _daysBefore) ...[
          const SizedBox(height: 12),
          TextField(
            controller: _time,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: l.reminderTime,
              hintText: Dates(context).time(DateTime.utc(2000, 1, 1, 9)),
            ),
          ),
        ],
        const SizedBox(height: 16),
      ],
      actions: [
        escButton(l.cancel, () => Navigator.pop(context)),
        FilledButton(
          onPressed: offset == null
              ? null
              : () => Navigator.pop(context, EventAlarm.before(offset)),
          child: Text(l.done),
        ),
      ],
      width: 415,
    );
  }
}

Widget selectField(
  String label,
  int value,
  List<String> labels,
  ValueChanged<int>? onChange, {
  GlobalKey<PopupMenuButtonState<int>>? menuKey,
  String? tooltip,
}) => LayoutBuilder(
  builder: (context, size) => calendarTooltip(
    tooltip ?? label,
    control: true,
    child: PopupMenuButton<int>(
      key: menuKey,
      enabled: onChange != null,
      onSelected: onChange,
      tooltip: '',
      initialValue: value,
      elevation: 0,
      color: Colors.white,
      surfaceTintColor: Colors.transparent,
      popUpAnimationStyle: AnimationStyle.noAnimation,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(4),
        side: const BorderSide(color: ink),
      ),
      constraints: BoxConstraints.tightFor(width: size.maxWidth),
      menuPadding: EdgeInsets.zero,
      itemBuilder: (_) => [
        for (var i = 0; i < labels.length; i++)
          _FocusMenuItem(
            value: i,
            child: Text(labels[i], overflow: TextOverflow.ellipsis),
          ),
      ],
      child: Builder(
        builder: (context) => InputDecorator(
          isFocused: Focus.maybeOf(context)?.hasFocus ?? false,
          decoration: InputDecoration(
            labelText: label,
            enabled: onChange != null,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(labels[value], overflow: TextOverflow.ellipsis),
              ),
              const Icon(Icons.arrow_drop_down, size: 20),
            ],
          ),
        ),
      ),
    ),
  ),
);

class _FocusMenuItem extends PopupMenuItem<int> {
  const _FocusMenuItem({required super.value, required super.child});

  @override
  PopupMenuItemState<int, _FocusMenuItem> createState() =>
      _FocusMenuItemState();
}

class _FocusMenuItemState extends PopupMenuItemState<int, _FocusMenuItem> {
  @override
  Widget build(BuildContext context) =>
      FocusOutlineWhenFocused(child: super.build(context));
}
