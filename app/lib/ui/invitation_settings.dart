import 'package:material_ui/material_ui.dart';

import '../core/invitation.dart';
import '../data/reply_mail.dart';
import '../data/smtp_credentials.dart';
import 'calendar_display.dart';
import 'event_reminders.dart';
import 'invitation_dialog.dart';
import 'presentation.dart';

class InvitationSettings extends StatefulWidget {
  const InvitationSettings({super.key, required this.actions});

  final InvitationActions actions;

  @override
  State<InvitationSettings> createState() => _InvitationSettingsState();
}

class _InvitationSettingsState extends State<InvitationSettings> {
  final _form = GlobalKey<FormState>();
  final _password = TextEditingController();
  Map<String, String>? _values;
  bool _saving = false;
  bool? _saved;
  bool _passwordRequired = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _values ??= Map.of(CalendarDisplay.of(context)?.preferences.values ?? {});
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    _form.currentState!.save();
    final values = _values!;
    final addresses = (values['calendarAliases'] ?? '')
        .split(RegExp(r'[,\s]+'))
        .where((value) => value.isNotEmpty)
        .toSet();
    setState(() {
      _saving = true;
      _saved = null;
      _passwordRequired = false;
    });
    try {
      if (addresses.any((value) => mailbox(value) == null)) {
        throw const FormatException('Invalid address');
      }
      if (values['replyDelivery'] == ReplyDelivery.smtp.name) {
        SmtpSettings(values).validate();
      }
      await widget.actions.mailPreferences({
        'calendarAliases': addresses.join(', '),
        for (final key in [
          'replyDelivery',
          'smtpHost',
          'smtpPort',
          'smtpSecurity',
          'smtpUser',
          'smtpSender',
          'smtpFingerprint',
        ])
          key: values[key] ?? '',
      }, _password.text.isEmpty ? null : _password.text);
      _password.clear();
      if (mounted) setState(() => _saved = true);
    } on SmtpPasswordRequired {
      if (mounted) {
        setState(() {
          _saved = false;
          _passwordRequired = true;
        });
      }
    } on Exception {
      if (mounted) setState(() => _saved = false);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = Dates(context).l10n;
    final values = _values!;
    final delivery =
        ReplyDelivery.values.asNameMap()[values['replyDelivery']] ??
        ReplyDelivery.ask;
    final smtp = SmtpSettings(values);
    Widget field(
      String key,
      String label, {
      TextInputType? input,
      String? hint,
    }) => Padding(
      padding: const EdgeInsets.only(top: 14),
      child: TextFormField(
        enabled: !_saving,
        initialValue: values[key],
        keyboardType: input,
        decoration: InputDecoration(labelText: label, hintText: hint),
        onChanged: (value) => values[key] = value.trim(),
        onSaved: (value) => values[key] = value?.trim() ?? '',
      ),
    );
    return Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l.meetingInvitationSettings,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          field(
            'calendarAliases',
            l.invitationAliases,
            input: TextInputType.emailAddress,
          ),
          const SizedBox(height: 14),
          selectField(
            l.replyMethod,
            delivery.index,
            ReplyDelivery.values
                .map((value) => deliveryName(l, value))
                .toList(),
            _saving
                ? null
                : (i) => setState(
                    () =>
                        values['replyDelivery'] = ReplyDelivery.values[i].name,
                  ),
          ),
          if (delivery == ReplyDelivery.smtp) ...[
            field('smtpHost', l.smtpHost),
            field(
              'smtpPort',
              l.smtpPort,
              input: TextInputType.number,
              hint: '${smtp.port}',
            ),
            const SizedBox(height: 14),
            selectField(
              l.smtpSecurity,
              smtp.security.index,
              ['STARTTLS', 'TLS'],
              _saving
                  ? null
                  : (i) => setState(
                      () =>
                          values['smtpSecurity'] = SmtpSecurity.values[i].name,
                    ),
            ),
            field('smtpUser', l.username),
            const SizedBox(height: 14),
            TextFormField(
              enabled: !_saving,
              controller: _password,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: l.password,
                helperText: l.smtpPasswordHelp,
                helperMaxLines: 3,
                errorText: _passwordRequired ? l.smtpPasswordRequired : null,
                errorMaxLines: 3,
              ),
            ),
            field(
              'smtpSender',
              l.replySender,
              input: TextInputType.emailAddress,
            ),
            field('smtpFingerprint', l.smtpFingerprint),
          ],
          const SizedBox(height: 12),
          if (_saved case final result? when !_passwordRequired)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                result
                    ? l.invitationSettingsSaved
                    : l.invitationSettingsInvalid,
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              onPressed: _saving ? null : _save,
              child: Text(l.saveInvitationSettings),
            ),
          ),
        ],
      ),
    );
  }
}
