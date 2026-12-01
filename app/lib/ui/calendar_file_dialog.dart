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

class _CalendarFileDialogState<T> extends State<CalendarFileDialog<T>> {
  late int _calendar = widget.calendars
      .indexWhere((item) => item.href == widget.selected)
      .clamp(0, widget.calendars.length - 1);
  bool _busy = false;
  bool _dropParticipants = true;
  Object? _error;

  Future<void> _run() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final calendar = widget.calendars[_calendar];
      final import = widget.withParticipants;
      final result = await (import == null
          ? widget.run(calendar)
          : import(calendar, _dropParticipants));
      if (!mounted) return;
      if (result != null) Navigator.pop(context, result);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = Dates(context).l10n;
    return PopScope(
      canPop: !_busy,
      child: editorPanel(
        SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.title, style: Theme.of(context).textTheme.titleLarge),
              if (widget.filename case final filename?)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(filename, overflow: TextOverflow.ellipsis),
                ),
              const SizedBox(height: 18),
              selectField(l.calendar, _calendar, [
                for (final calendar in widget.calendars)
                  calendar.available
                      ? calendar.name
                      : '${calendar.name} · ${l.calendarUnavailable}',
              ], _busy ? null : (index) => setState(() => _calendar = index)),
              if (widget.withParticipants != null) ...[
                const SizedBox(height: 14),
                Text(l.importParticipantsNotice),
                CalendarToggleTile(
                  checkbox: true,
                  title: Text(l.importDropParticipants),
                  value: _dropParticipants,
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _dropParticipants = value),
                ),
              ],
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(eventWriteError(l, error)),
                ),
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  Tooltip(
                    message: 'Esc',
                    child: TextButton(
                      onPressed: _busy ? null : () => Navigator.pop(context),
                      child: Text(l.cancel),
                    ),
                  ),
                  FilledButton(
                    onPressed: _busy ? null : _run,
                    child: Text(widget.action),
                  ),
                ],
              ),
            ],
          ),
        ),
        width: 520,
      ),
    );
  }
}
