import 'package:material_ui/material_ui.dart';

import '../core/calendar.dart';
import '../data/account_service.dart';
import 'event_editor.dart';
import 'event_reminders.dart';
import 'presentation.dart';

class CalendarManagement extends StatefulWidget {
  const CalendarManagement({
    super.key,
    required this.calendars,
    required this.create,
    required this.setVisible,
  });

  final List<CalendarInfo> calendars;
  final Future<CalendarInfo> Function(String name) create;
  final Future<void> Function(Uri calendar, bool visible) setVisible;

  @override
  State<CalendarManagement> createState() => _CalendarManagementState();
}

class _CalendarManagementState extends State<CalendarManagement> {
  late final _calendars = [...widget.calendars];
  late final _visible = {
    for (final calendar in _calendars) calendar.href: calendar.visible,
  };
  final _name = TextEditingController();
  bool _busy = false;
  bool _needsSync = false;
  Object? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _perform(Future<void> Function() work) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await work();
    } catch (error) {
      if (mounted) {
        _error = error;
        _needsSync = error == CalendarError.writeNeedsSync;
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create() => _perform(() async {
    final calendar = await widget.create(_name.text.trim());
    if (!mounted) return;
    _visible[calendar.href] = calendar.visible;
    _calendars.add(calendar);
    _calendars.sort(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
    _name.clear();
  });

  @override
  Widget build(BuildContext context) {
    final l = Dates(context).l10n;
    return PopScope(
      canPop: !_busy,
      child: editorPanel(
        SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l.manageCalendars,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: l.close,
                    icon: const Icon(Icons.close),
                    onPressed: _busy ? null : () => Navigator.pop(context),
                  ),
                ],
              ),
              for (final calendar in _calendars)
                CheckboxListTile(
                  title: Text(calendar.name),
                  secondary: CalendarMarker(calendar),
                  value: _visible[calendar.href],
                  onChanged: _busy
                      ? null
                      : (value) => _perform(() async {
                          await widget.setVisible(calendar.href, value!);
                          _visible[calendar.href] = value;
                        }),
                ),
              const Divider(height: 32),
              TextField(
                controller: _name,
                enabled: !_busy && !_needsSync,
                decoration: InputDecoration(labelText: l.newCalendarName),
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) {
                  if (_name.text.trim().isNotEmpty) _create();
                },
              ),
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(eventWriteError(l, error)),
                ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: _busy || _needsSync || _name.text.trim().isEmpty
                      ? null
                      : _create,
                  child: Text(l.createCalendar),
                ),
              ),
            ],
          ),
        ),
        width: 520,
      ),
    );
  }
}
