import 'package:material_ui/material_ui.dart';

import '../core/calendar.dart';
import '../data/account_service.dart';
import '../data/caldav.dart';
import '../l10n/app_localizations.dart';
import 'presentation.dart';
import 'window_header.dart';

typedef ConnectAccount = Future<void> Function(
  Uri url,
  String username,
  String password,
);

String calendarErrorText(AppLocalizations l, CalendarError error) =>
    switch (error) {
      CalendarError.network => l.networkError,
      CalendarError.authentication => l.authError,
      CalendarError.protocol => l.protocolError,
      CalendarError.origin => l.originError,
      CalendarError.noCalendars => l.noCalendars,
      CalendarError.calendarHomeRequired => l.calendarHomeRequired,
      CalendarError.secret => l.secretError,
      CalendarError.noPassword => l.missingPassword,
      CalendarError.storage => l.storageError,
      CalendarError.unsupportedEdit => l.unsupportedEdit,
      CalendarError.unusableEtag => l.unusableEtag,
      CalendarError.inputLimit => l.calendarInputLimit,
      CalendarError.writeNeedsSync => l.writeNeedsSync,
    };

class AccountScreen extends StatefulWidget {
  const AccountScreen({
    super.key,
    this.account,
    required this.connect,
    this.cancel,
  });

  final Account? account;
  final ConnectAccount connect;
  final VoidCallback? cancel;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  final _form = GlobalKey<FormState>();
  late final _url = TextEditingController(text: widget.account?.url.toString());
  late final _username = TextEditingController(text: widget.account?.username);
  final _password = TextEditingController();
  bool _busy = false;
  CalendarError? _error;

  @override
  void dispose() {
    _url.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.connect(
        accountUri(_url.text),
        _username.text.trim(),
        _password.text,
      );
    } on CalendarError catch (error) {
      if (mounted) setState(() => _error = error);
    } on Exception {
      if (mounted) setState(() => _error = CalendarError.storage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: windowHeader(context),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 540),
            child: OutlinedPanel(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(31, 29, 31, 28),
                child: Form(
                  key: _form,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.calendar_month_outlined, size: 25),
                          const SizedBox(width: 8),
                          Text(
                            l.appTitle,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        widget.account == null ? l.addAccount : l.account,
                        style: theme.textTheme.headlineMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(l.accountHint, style: theme.textTheme.bodyLarge),
                      const SizedBox(height: 21),
                      TextFormField(
                        controller: _url,
                        enabled: !_busy,
                        autofocus: widget.account == null,
                        decoration: InputDecoration(
                          labelText: l.url,
                          hintText: 'https://example.org/',
                        ),
                        keyboardType: TextInputType.url,
                        textInputAction: TextInputAction.next,
                        autocorrect: false,
                        validator: (value) {
                          try {
                            accountUri(value ?? '');
                            return null;
                          } on FormatException {
                            return l.urlRequired;
                          }
                        },
                      ),
                      const SizedBox(height: 14),
                      TextFormField(
                        controller: _username,
                        enabled: !_busy,
                        decoration: InputDecoration(labelText: l.username),
                        autofillHints: const [AutofillHints.username],
                        textInputAction: TextInputAction.next,
                        autocorrect: false,
                        validator: (value) {
                          final username = (value ?? '').trim();
                          return username.isEmpty || username.contains(':')
                              ? l.usernameRequired
                              : null;
                        },
                      ),
                      const SizedBox(height: 14),
                      TextFormField(
                        controller: _password,
                        enabled: !_busy,
                        decoration: InputDecoration(labelText: l.password),
                        autofillHints: const [AutofillHints.password],
                        obscureText: true,
                        enableSuggestions: false,
                        autocorrect: false,
                        onFieldSubmitted: (_) => _submit(),
                        validator: (value) => value == null || value.isEmpty
                            ? l.passwordRequired
                            : null,
                      ),
                      if (_error case final CalendarError error) ...[
                        const SizedBox(height: 14),
                        Text(
                          calendarErrorText(l, error),
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ],
                      const SizedBox(height: 22),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if (widget.cancel != null) ...[
                            TextButton(
                              onPressed: _busy ? null : widget.cancel,
                              child: Text(l.cancel),
                            ),
                            const SizedBox(width: 8),
                          ],
                          FilledButton(
                            onPressed: _busy ? null : _submit,
                            child: Text(
                              _busy
                                  ? l.connecting
                                  : widget.account == null
                                  ? l.connect
                                  : l.save,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
