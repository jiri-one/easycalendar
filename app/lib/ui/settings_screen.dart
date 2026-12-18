import 'package:material_ui/material_ui.dart';

import '../core/calendar_preferences.dart';
import 'calendar_display.dart';
import 'event_reminders.dart';
import 'invitation_dialog.dart';
import 'invitation_settings.dart';
import 'presentation.dart';
import 'window_header.dart';

class CalendarSettingsScreen extends StatefulWidget {
  const CalendarSettingsScreen({
    super.key,
    this.openReminders,
    this.invitations,
  });

  final VoidCallback? openReminders;
  final InvitationActions? invitations;

  @override
  State<CalendarSettingsScreen> createState() => _CalendarSettingsScreenState();
}

class _CalendarSettingsScreenState extends State<CalendarSettingsScreen>
    with BusyAction {
  Future<void> _save(Map<String, String> changes) async {
    if (CalendarDisplay.of(context)?.save case final save?) {
      await runBusy<Exception>(() => save(changes));
    }
  }

  @override
  Widget build(BuildContext context) {
    final display = CalendarDisplay.of(context);
    final preferences = display?.preferences ?? const CalendarPreferences();
    final desktop = display?.desktop;
    final l = Dates(context).l10n;
    final family = preferences.fontFamily ?? desktop?.family ?? 'Sans';
    final families = {family, ...?desktop?.families}.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    final sizes = {
      for (var points = 8; points <= 24; points++) points.toDouble(),
      preferences.fontPoints,
    }.toList()..sort();
    final enabled = !busy && display?.save != null;
    final back = calendarTooltip(
      l.close,
      control: true,
      child: IconButton(
        onPressed: () => Navigator.pop(context),
        icon: const Icon(Icons.arrow_back),
      ),
    );
    final title = Text(l.settings);
    return Scaffold(
      appBar:
          windowHeader(context, leading: back, title: title) ??
          AppBar(leading: back, title: title),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
            children: [
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Text(l.storageError),
                ),
              selectField(
                l.languageSetting,
                preferences.language.index,
                [l.systemSetting, 'Čeština', 'English'],
                enabled
                    ? (i) =>
                          _save({'language': CalendarLanguage.values[i].name})
                    : null,
              ),
              const SizedBox(height: 16),
              selectField(
                l.dateTimeSetting,
                preferences.formats.index,
                [l.systemSetting, l.appLanguageSetting],
                enabled
                    ? (i) =>
                          _save({'dateFormats': CalendarFormats.values[i].name})
                    : null,
              ),
              const SizedBox(height: 16),
              selectField(
                l.firstWeekdaySetting,
                preferences.firstWeekday.index,
                [
                  l.systemSetting,
                  l.mondaySetting,
                  l.sundaySetting,
                  l.saturdaySetting,
                ],
                enabled
                    ? (i) =>
                          _save({'firstWeekday': FirstWeekday.values[i].name})
                    : null,
              ),
              CalendarToggleTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l.showWeekNumbers),
                value: preferences.weekNumbers,
                onChanged: enabled
                    ? (value) => _save({'weekNumbers': '$value'})
                    : null,
              ),
              const Divider(height: 26),
              selectField(
                l.fontSetting,
                preferences.fontFamily == null ? 0 : 1,
                [l.systemSetting, l.customSetting],
                enabled
                    ? (i) => _save({
                        'customFont': '${i == 1}',
                        if (i == 1)
                          'fontFamily':
                              preferences.values['fontFamily'] ?? family,
                      })
                    : null,
              ),
              if (preferences.fontFamily != null) ...[
                const SizedBox(height: 16),
                selectField(
                  l.fontFamilySetting,
                  families.indexOf(family),
                  families,
                  enabled ? (i) => _save({'fontFamily': families[i]}) : null,
                ),
                const SizedBox(height: 16),
                selectField(
                  l.fontSizeSetting,
                  sizes.indexOf(preferences.fontPoints),
                  [
                    for (final size in sizes)
                      size.toStringAsFixed(size % 1 == 0 ? 0 : 1),
                  ],
                  enabled ? (i) => _save({'fontPoints': '${sizes[i]}'}) : null,
                ),
              ],
              const Divider(height: 32),
              Text(
                l.reminders,
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              CalendarToggleTile(
                key: const Key('reminders-enabled'),
                contentPadding: EdgeInsets.zero,
                title: Text(l.showReminders),
                value: preferences.remindersEnabled,
                onChanged: enabled
                    ? (value) => _save({'remindersEnabled': '$value'})
                    : null,
              ),
              CalendarToggleTile(
                key: const Key('reminder-sound'),
                contentPadding: EdgeInsets.zero,
                title: Text(l.reminderSound),
                value: preferences.reminderSound,
                onChanged: enabled
                    ? (value) => _save({'reminderSound': '$value'})
                    : null,
              ),
              if (widget.openReminders case final open?) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: open,
                    icon: const Icon(Icons.notifications_none),
                    label: Text(l.defaultReminders),
                  ),
                ),
              ],
              if (widget.invitations case final actions?) ...[
                const Divider(height: 32),
                InvitationSettings(actions: actions),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
