import 'package:material_ui/material_ui.dart';
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar.dart';
import '../core/calendar_time.dart';
import '../core/icalendar.dart';
import '../core/invitation.dart';
import '../data/event_writer.dart';
import '../data/reply_mail.dart';
import '../l10n/app_localizations.dart';
import 'event_editor.dart';
import 'event_reminders.dart';
import 'presentation.dart';
import 'window_header.dart';

class InvitationActions {
  const InvitationActions({
    required this.addresses,
    required this.find,
    required this.respond,
    required this.deliver,
    required this.mailPreferences,
  });

  final Set<String> addresses;
  final Future<CalendarResource?> Function(MeetingInvitation) find;
  final Future<InvitationWrite> Function(
    MeetingInvitation,
    InvitationAction,
    IcalProperty?,
    Uri?,
    CalendarResource?,
  )
  respond;
  final Future<bool> Function(ReplyDelivery, String, String, String, String)
  deliver;
  final Future<void> Function(Map<String, String> values, String? password)
  mailPreferences;
}

String deliveryName(AppLocalizations l, ReplyDelivery delivery) =>
    switch (delivery) {
      ReplyDelivery.ask => l.replyAsk,
      ReplyDelivery.smtp => l.replySmtp,
      ReplyDelivery.thunderbird => l.replyThunderbird,
      ReplyDelivery.file => l.replyFile,
    };

class InvitationDialog extends StatefulWidget {
  const InvitationDialog({
    super.key,
    required this.message,
    required this.calendars,
    required this.zone,
    required this.actions,
    this.occurrence,
    this.existing,
    this.selected,
    this.popover = false,
    this.onEdit,
    this.onExport,
  });

  final MeetingInvitation message;
  final CalendarResource? existing;
  final CalendarEvent? occurrence;
  final List<CalendarInfo> calendars;
  final Uri? selected;
  final InvitationActions actions;
  final tz.Location zone;
  final bool popover;
  final VoidCallback? onEdit;
  final VoidCallback? onExport;

  @override
  State<InvitationDialog> createState() => _InvitationDialogState();
}

class _InvitationDialogState extends State<InvitationDialog> {
  var _identity = 0;
  late var _calendar = widget.calendars
      .indexWhere((c) => c.href == widget.selected)
      .clamp(0, widget.calendars.isEmpty ? 0 : widget.calendars.length - 1);
  late var _thisInstance = widget.message.fromRange;
  var _busy = false;
  Object? _error;
  bool get _canPickInstance =>
      widget.occurrence?.source?.recurring == true &&
      (widget.message.recurrenceId == null || widget.message.fromRange);
  late final _instance = widget.message.atOccurrence(
    widget.occurrence!,
    widget.zone,
  );
  MeetingInvitation get _message => _thisInstance
      ? _instance
      : widget.message.fromRange
      ? widget.message.series
      : widget.message;
  CalendarResource? get _stored =>
      widget.existing ?? widget.message.source?.resource;

  List<IcalProperty> _identities(MeetingInvitation message) {
    final found = message.invitees(widget.actions.addresses);
    if (found.isNotEmpty || !message.cancellation || _stored == null) {
      return found;
    }
    final root = _stored!.parse().calendars.single;
    return MeetingInvitation(
      root,
      invitationMaster(root),
    ).invitees(widget.actions.addresses);
  }

  Future<void> _apply(InvitationAction action) async {
    final l = Dates(context).l10n;
    final message = _message;
    if (_stored != null &&
        (action == InvitationAction.decline ||
            action == InvitationAction.remove)) {
      final confirmed = await editDialog<bool>(
        context,
        editorPanel(
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l.confirmInvitationRemoval),
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                children: [
                  Tooltip(
                    message: 'Esc',
                    child: TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: Text(l.cancel),
                    ),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(l.removeInvitation),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    final identities = _identities(message);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.actions.respond(
        message,
        action,
        identities.elementAtOrNull(_identity),
        widget.calendars.elementAtOrNull(_calendar)?.href,
        _stored,
      );
      if (mounted) Navigator.pop(context, result);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final message = _message;
    final dates = Dates(context);
    final l = dates.l10n;
    final current = _stored;
    final writable = current == null
        ? widget.calendars.any((calendar) => calendar.writable)
        : widget.calendars.any(
            (calendar) =>
                calendar.href == current.calendar && calendar.writable,
          );
    final identities = _identities(message);
    final original = current?.parse().calendars.single;
    final canUpdate =
        original != null &&
        message.source == null &&
        compareEventRevision(message.event, invitationMaster(original)) > 0;
    final title =
        (message.event.property('SUMMARY') ??
                (original == null
                    ? null
                    : invitationMaster(original).property('SUMMARY')))
            ?.text;
    final organizer = message.organizer;
    final location = message.event.property('LOCATION')?.text;
    final notes = message.event.property('DESCRIPTION')?.text;
    final available = !_busy && identities.isNotEmpty;
    final detail = SingleChildScrollView(
      padding: EdgeInsets.all(widget.popover ? 18 : 2),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            message.cancellation ? l.cancelledInvitation : l.meetingInvitation,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          if (title != null && title.isNotEmpty)
            Text(title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 10),
          if (organizer != null)
            Text('${l.meetingOrganizer} · ${_person(organizer)}'),
          if (widget.occurrence case final event?)
            Row(
              children: [
                CalendarMarker(event.calendar),
                const SizedBox(width: 8),
                Expanded(child: Text(event.calendar.name)),
              ],
            ),
          ..._times(message, dates),
          if (location != null && location.isNotEmpty)
            Text('${l.location} · $location'),
          if (notes != null && notes.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: SelectableText(notes),
            ),
          if (message.attendees.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              l.meetingAttendees,
              style: Theme.of(context).textTheme.titleSmall,
            ),
            for (final attendee in message.attendees)
              Text('${_person(attendee)} · ${_partstat(l, attendee)}'),
          ],
          if (_canPickInstance) ...[
            const SizedBox(height: 14),
            selectField(
              l.invitationScope,
              _thisInstance ? 1 : 0,
              [l.invitationEntireSeries, l.invitationOneOccurrence],
              _busy
                  ? null
                  : (index) => setState(() => _thisInstance = index == 1),
            ),
          ],
          if (identities.length > 1) ...[
            const SizedBox(height: 14),
            selectField(
              l.replySender,
              _identity,
              identities.map(_person).toList(),
              _busy ? null : (index) => setState(() => _identity = index),
            ),
          ],
          if (current == null && writable && !message.cancellation) ...[
            const SizedBox(height: 14),
            selectField(
              l.calendar,
              _calendar,
              widget.calendars.map((calendar) => calendar.name).toList(),
              _busy ? null : (index) => setState(() => _calendar = index),
            ),
          ],
          if (identities.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(l.invitationNoIdentity),
            ),
          if (!writable && (current != null || !message.cancellation))
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                current == null ? l.noWritableCalendar : l.readOnlyEvent,
              ),
            ),
          if (current == null && message.cancellation)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(l.invitationNotFound),
            ),
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(eventWriteError(l, error)),
            ),
          if (widget.onEdit != null || widget.onExport != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              children: [
                if (widget.onEdit case final edit?)
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () {
                            Navigator.pop(context);
                            edit();
                          },
                    child: Text(l.editEvent),
                  ),
                if (widget.onExport case final export?)
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () {
                            Navigator.pop(context);
                            export();
                          },
                    child: Text(l.exportEventFile),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.end,
            children: [
              Tooltip(
                message: 'Esc',
                child: TextButton(
                  onPressed: _busy ? null : () => Navigator.pop(context),
                  child: Text(l.close),
                ),
              ),
              if (message.cancellation && current != null) ...[
                OutlinedButton(
                  onPressed: available && writable
                      ? () => _apply(InvitationAction.keepCancelled)
                      : null,
                  child: Text(l.keepCancelled),
                ),
                FilledButton(
                  onPressed: available && writable
                      ? () => _apply(InvitationAction.remove)
                      : null,
                  child: Text(l.removeInvitation),
                ),
              ],
              if (!message.cancellation) ...[
                if (canUpdate)
                  OutlinedButton(
                    onPressed: available && writable
                        ? () => _apply(InvitationAction.update)
                        : null,
                    child: Text(l.applyInvitationUpdate),
                  ),
                OutlinedButton(
                  onPressed: available && (current == null || writable)
                      ? () => _apply(InvitationAction.decline)
                      : null,
                  child: Text(l.declineInvitation),
                ),
                OutlinedButton(
                  onPressed: available && writable
                      ? () => _apply(InvitationAction.tentative)
                      : null,
                  child: Text(l.tentativeInvitation),
                ),
                FilledButton(
                  onPressed: available && writable
                      ? () => _apply(InvitationAction.accept)
                      : null,
                  child: Text(l.acceptInvitation),
                ),
              ],
            ],
          ),
        ],
      ),
    );
    return PopScope(
      canPop: !_busy,
      child: widget.popover ? detail : editorPanel(detail, width: 680),
    );
  }

  List<Widget> _times(MeetingInvitation message, Dates dates) {
    final startProperty =
        message.event.property('DTSTART') ?? message.recurrenceId;
    if (startProperty == null) return [];
    try {
      final zone = message.zones;
      final start = zone.date(startProperty, widget.zone);
      final finish = message.event.property('DTEND');
      final duration = message.event.property('DURATION');
      final from = start.instant()!;
      final to = finish != null
          ? zone.date(finish, widget.zone).instant()!
          : duration != null
          ? IcalDuration.parse(duration.rawValue).end(start)
          : start.allDay
          ? from.add(const Duration(days: 1))
          : from;
      final l = dates.l10n;
      String range(DateTime a, DateTime b) {
        if (start.allDay) {
          final last = b.isAfter(a) ? shiftDays(dayOf(b), -1) : dayOf(a);
          return dayOf(a) == last
              ? dates.shortDate(a)
              : '${dates.shortDate(a)} – ${dates.shortDate(last)}';
        }
        final end = dayOf(a) == dayOf(b)
            ? dates.time(b)
            : '${dates.shortDate(b)} ${dates.time(b)}';
        return '${dates.shortDate(a)} ${dates.time(a)}${a == b ? '' : ' – $end'}';
      }

      final id =
          startProperty.parameter('TZID') ??
          (startProperty.rawValue.endsWith('Z') ? 'UTC' : null);
      return [
        if (!start.allDay && id != null)
          Text(
            '${l.meetingTimeZone} · ${range(start.wall, wallClock(tz.TZDateTime.from(to, start.zone)))} ($id)',
          ),
        Text(
          '${start.allDay ? l.allDay : l.meetingLocalTime} · ${start.allDay ? range(from, to) : range(tz.TZDateTime.from(from, widget.zone), tz.TZDateTime.from(to, widget.zone))}',
        ),
      ];
    } on FormatException {
      return [Text(dates.l10n.invalidCalendarFile)];
    }
  }
}

String _person(IcalProperty property) {
  final address = calendarAddress(property.rawValue) ?? property.rawValue;
  final name = property.parameter('CN');
  return name == null || name.isEmpty ? address : '$name <$address>';
}

String _partstat(AppLocalizations l, IcalProperty property) =>
    switch (property.parameter('PARTSTAT')?.toUpperCase()) {
      'ACCEPTED' => l.acceptedInvitation,
      'TENTATIVE' => l.tentativeInvitation,
      'DECLINED' => l.declinedInvitation,
      'DELEGATED' => l.delegatedInvitation,
      _ => l.pendingInvitation,
    };

enum ReplyOutcome { sent, composed, saved, uncertain }

class ReplyDialog extends StatefulWidget {
  const ReplyDialog({
    super.key,
    required this.recipient,
    required this.initial,
    required this.run,
    this.serverFailure,
  });

  final String recipient;
  final ReplyDelivery initial;
  final String? serverFailure;
  final Future<bool> Function(ReplyDelivery) run;

  @override
  State<ReplyDialog> createState() => _ReplyDialogState();
}

class _ReplyDialogState extends State<ReplyDialog> {
  late ReplyDelivery _delivery = widget.initial;
  bool _busy = false;
  bool _uncertain = false;
  bool _failed = false;

  Future<void> _run() async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final done = await trackWindowWork(context, widget.run(_delivery));
      if (mounted && done) {
        final outcome = switch (_delivery) {
          ReplyDelivery.smtp => ReplyOutcome.sent,
          ReplyDelivery.thunderbird => ReplyOutcome.composed,
          ReplyDelivery.file => ReplyOutcome.saved,
          ReplyDelivery.ask => null,
        };
        Navigator.pop(context, outcome);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _uncertain = error is SmtpFailure && error.uncertain;
        _failed = true;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = Dates(context).l10n;
    return PopScope(
      canPop: !_busy && !_uncertain,
      child: editorPanel(
        SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l.invitationReply,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 12),
              Text('${l.replyRecipient} · ${widget.recipient}'),
              if (widget.serverFailure case final status?)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(l.replyServerFailure(status)),
                ),
              const SizedBox(height: 14),
              selectField(
                l.replyMethod,
                _delivery.index,
                ReplyDelivery.values
                    .map((type) => deliveryName(l, type))
                    .toList(),
                _busy
                    ? null
                    : (index) => setState(
                        () => _delivery = ReplyDelivery.values[index],
                      ),
              ),
              if (_delivery == ReplyDelivery.thunderbird)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(l.replyAttachmentWarning),
                ),
              if (_failed)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(_uncertain ? l.replyUncertain : l.replyFailed),
                ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                children: [
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => Navigator.pop(
                            context,
                            _uncertain ? ReplyOutcome.uncertain : null,
                          ),
                    child: Text(l.close),
                  ),
                  FilledButton(
                    onPressed:
                        _busy ||
                            _delivery == ReplyDelivery.ask ||
                            _uncertain && _delivery == ReplyDelivery.smtp
                        ? null
                        : _run,
                    child: Text(deliveryName(l, _delivery)),
                  ),
                ],
              ),
            ],
          ),
        ),
        width: 550,
      ),
    );
  }
}
