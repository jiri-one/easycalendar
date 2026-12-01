import 'package:material_ui/material_ui.dart';

import '../core/calendar.dart';
import 'event_editor.dart';
import 'event_reminders.dart';
import 'presentation.dart';

class CalendarManagement extends StatefulWidget {
  const CalendarManagement({
    super.key,
    required this.calendars,
    required this.create,
    required this.setVisible,
    this.update,
    this.setMarker,
  });

  final List<CalendarInfo> calendars;
  final Future<CalendarInfo> Function(String name) create;
  final Future<void> Function(Uri calendar, bool visible) setVisible;
  final Future<CalendarInfo> Function(CalendarInfo, String, String?)? update;
  final Future<CalendarInfo> Function(Uri, String)? setMarker;

  @override
  State<CalendarManagement> createState() => _CalendarManagementState();
}

class _CalendarManagementState extends State<CalendarManagement>
    with BusyAction {
  late final _calendars = [...widget.calendars];
  late final _visible = {
    for (final calendar in _calendars) calendar.href: calendar.visible,
  };
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() => runBusy(() async {
    final calendar = await widget.create(_name.text.trim());
    if (!mounted) return;
    _visible[calendar.href] = calendar.visible;
    _calendars.add(calendar);
    _calendars.sort(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
    _name.clear();
  });

  Future<void> _edit(CalendarInfo calendar) async {
    final result = await editDialog<CalendarInfo>(
      context,
      _CalendarProperties(
        calendar: calendar,
        canRename: calendar.writable && widget.update != null,
        markers: widget.setMarker != null,
        save: (name, color, marker) async {
          var result = calendar;
          if (calendar.writable &&
              widget.update != null &&
              (name != calendar.name || color != calendar.color)) {
            result = await widget.update!(calendar, name, color);
          }
          if (widget.setMarker != null && marker != calendar.markerText) {
            result = await widget.setMarker!(calendar.href, marker);
          }
          return result;
        },
      ),
    );
    if (!mounted || result == null) return;
    setState(() {
      _calendars[_calendars.indexOf(calendar)] = result;
      _calendars.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = Dates(context).l10n;
    return PopScope(
      canPop: !busy,
      child: dialogPanel(
        context,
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
                tooltip: withKeys(l.close, 'Esc'),
                icon: const Icon(Icons.close),
                onPressed: busy ? null : () => Navigator.pop(context),
              ),
            ],
          ),
          for (final calendar in _calendars)
            Row(
              children: [
                Expanded(
                  child: CalendarToggleTile(
                    checkbox: true,
                    title: Text(
                      calendar.available
                          ? calendar.name
                          : '${calendar.name} · ${l.calendarUnavailable}',
                    ),
                    leading: CalendarMarker(calendar),
                    value: _visible[calendar.href] ?? false,
                    onChanged: busy || !calendar.available
                        ? null
                        : (value) => runBusy(() async {
                            await widget.setVisible(calendar.href, value);
                            _visible[calendar.href] = value;
                          }),
                  ),
                ),
                if (widget.setMarker != null ||
                    calendar.writable && widget.update != null)
                  IconButton(
                    tooltip: l.editCalendar,
                    onPressed: busy ? null : () => _edit(calendar),
                    icon: const Icon(Icons.edit_outlined),
                  ),
              ],
            ),
          const Divider(height: 32),
          TextField(
            controller: _name,
            enabled: !busy && !syncFirst,
            decoration: InputDecoration(labelText: l.newCalendarName),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) {
              if (_name.text.trim().isNotEmpty) _create();
            },
          ),
          if (error case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(eventWriteError(l, error)),
            ),
          const SizedBox(height: 12),
        ],
        actions: [
          FilledButton(
            onPressed: busy || syncFirst || _name.text.trim().isEmpty
                ? null
                : _create,
            child: Text(l.createCalendar),
          ),
        ],
        width: 520,
      ),
    );
  }
}

class _CalendarProperties extends StatefulWidget {
  const _CalendarProperties({
    required this.calendar,
    required this.save,
    required this.canRename,
    required this.markers,
  });

  final CalendarInfo calendar;
  final Future<CalendarInfo> Function(String, String?, String) save;
  final bool canRename;
  final bool markers;

  @override
  State<_CalendarProperties> createState() => _CalendarPropertiesState();
}

class _CalendarPropertiesState extends State<_CalendarProperties>
    with BusyAction {
  late final _name = TextEditingController(text: widget.calendar.name);
  late final _color = TextEditingController(text: widget.calendar.color);
  late final _marker = TextEditingController(text: widget.calendar.markerText);

  @override
  void dispose() {
    _name.dispose();
    _color.dispose();
    _marker.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (busy) return;
    final name = _name.text.trim();
    final color = _color.text.trim();
    final marker = _marker.text.trim().toUpperCase();
    if (widget.markers && !validCalendarMarker(marker) ||
        name.isEmpty ||
        color.isNotEmpty &&
            color != widget.calendar.color &&
            !RegExp(r'^#[0-9a-fA-F]{6}([0-9a-fA-F]{2})?$').hasMatch(color)) {
      setState(() => error = const FormatException());
      return;
    }
    await runBusy(() async {
      final saved = await widget.save(
        name,
        color.isEmpty ? null : color,
        marker,
      );
      if (mounted) Navigator.pop(context, saved);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = Dates(context).l10n;
    return PopScope(
      canPop: !busy,
      child: dialogPanel(
        context,
        title: l.editCalendar,
        children: [
          const SizedBox(height: 14),
          if (widget.canRename) ...[
            TextField(
              controller: _name,
              enabled: !busy,
              decoration: InputDecoration(labelText: l.calendarName),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _color,
              enabled: !busy,
              decoration: InputDecoration(
                labelText: l.calendarColor,
                helperText: l.calendarColorFormat,
              ),
            ),
          ],
          if (widget.markers)
            TextField(
              controller: _marker,
              enabled: !busy,
              decoration: InputDecoration(labelText: l.calendarMarker),
            ),
          if (error case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(switch (error) {
                FormatException() => l.invalidCalendarProperties,
                ResourceConflict() => l.calendarChangedElsewhere,
                _ => eventWriteError(l, error),
              }),
            ),
          const SizedBox(height: 14),
        ],
        actions: [
          escButton(l.cancel, busy ? null : () => Navigator.pop(context)),
          FilledButton(onPressed: busy ? null : _save, child: Text(l.done)),
        ],
        width: 510,
      ),
    );
  }
}
