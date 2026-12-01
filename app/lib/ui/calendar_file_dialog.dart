import 'package:material_ui/material_ui.dart';

import '../core/calendar.dart';
import 'event_editor.dart';
import 'event_reminders.dart';
import 'presentation.dart';

class CalendarFileDialog<T> extends StatefulWidget {
  const CalendarFileDialog({
    super.key,
    required this.title,
    required this.action,
    required this.calendars,
    required this.run,
    this.selected,
    this.filename,
    this.withParticipants,
  });

  final String title;
  final String action;
  final List<CalendarInfo> calendars;
  final Uri? selected;
  final String? filename;
  final Future<T?> Function(CalendarInfo) run;
  final Future<T?> Function(CalendarInfo, bool dropParticipants)?
  withParticipants;

  @override
  State<CalendarFileDialog<T>> createState() => _CalendarFileDialogState<T>();
}

class _CalendarFileDialogState<T> extends State<CalendarFileDialog<T>>
    with BusyAction {
  late var _calendar = preferredCalendar(widget.calendars, widget.selected)!;
  bool _dropParticipants = true;

  Future<void> _run() => runBusy(() async {
    final import = widget.withParticipants;
    final result = await (import == null
        ? widget.run(_calendar)
        : import(_calendar, _dropParticipants));
    if (result != null && mounted) Navigator.pop(context, result);
  });

  @override
  Widget build(BuildContext context) {
    final l = Dates(context).l10n;
    return PopScope(
      canPop: !busy,
      child: dialogPanel(
        context,
        title: widget.title,
        children: [
          if (widget.filename case final filename?)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(filename, overflow: TextOverflow.ellipsis),
            ),
          const SizedBox(height: 18),
          calendarField(
            l,
            _calendar.href,
            widget.calendars,
            busy ? null : (calendar) => setState(() => _calendar = calendar),
          ),
          if (widget.withParticipants != null) ...[
            const SizedBox(height: 14),
            Text(l.importParticipantsNotice),
            CalendarToggleTile(
              checkbox: true,
              title: Text(l.importDropParticipants),
              value: _dropParticipants,
              onChanged: busy
                  ? null
                  : (value) => setState(() => _dropParticipants = value),
            ),
          ],
          if (error case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(eventWriteError(l, error)),
            ),
          const SizedBox(height: 16),
        ],
        actions: [
          escButton(l.cancel, busy ? null : () => Navigator.pop(context)),
          FilledButton(
            onPressed: busy ? null : _run,
            child: Text(widget.action),
          ),
        ],
        width: 520,
      ),
    );
  }
}
