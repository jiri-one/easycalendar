import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/server.dart';
import 'package:dart_mcp/stdio.dart';
import 'package:path/path.dart' as path;

import '../core/icalendar.dart';
import '../data/serial_queue.dart';
import '../platform/calendar_control.dart';
import 'calendar_tools.dart';
import 'errors.dart';

final class EasyCalendarMcp extends MCPServer with ToolsSupport {
  EasyCalendarMcp()
    : super.fromStreamChannel(
        stdioChannel(input: stdin, output: stdout),
        implementation: Implementation(name: 'easycalendar', version: '0.1.0'),
        instructions: 'Use calendar_list to discover calendar hrefs. Use event_get or event_list to obtain resource hrefs, recurrence IDs and ETags. Use medication_plan_get to read medication plans. Changes return a changeId for change_undo.',
      ) {
    for (final tool in _tools) {
      registerTool(
        tool,
        (request) => _queue.run(() async {
          try {
            final directory = _directory();
            final result = await CalendarTools(
              directory,
            ).call(tool.name, _integerArguments(request.arguments ?? const {}));
            return CallToolResult(
              content: [TextContent(text: jsonEncode(result))],
              structuredContent: protocolVersion >= ProtocolVersion.v2025_06_18
                  ? result
                  : null,
            );
          } catch (error) {
            final result = describeError(error).toJson();
            return CallToolResult(
              content: [TextContent(text: jsonEncode(result))],
              structuredContent: protocolVersion >= ProtocolVersion.v2025_06_18
                  ? result
                  : null,
              isError: true,
            );
          }
        }),
      );
    }
  }

  final _queue = SerialQueue();

  String _directory() {
    final xdg = Platform.environment['XDG_DATA_HOME'];
    if (xdg != null && path.isAbsolute(xdg)) {
      return path.join(xdg, calendarAppId);
    }
    final home = Platform.environment['HOME'];
    if (home == null || !path.isAbsolute(home)) {
      throw const ToolFailure(
        'storage',
        'Set HOME or XDG_DATA_HOME to an absolute path.',
      );
    }
    return path.join(home, '.local', 'share', calendarAppId);
  }
}

Map<String, Object?> _integerArguments(Map<String, Object?> input) {
  Object? normalize(Object? value) => switch (value) {
    double() when value == value.toInt() => value.toInt(),
    Map<String, Object?>() => _integerArguments(value),
    List<Object?>() => value.map(normalize).toList(),
    _ => value,
  };
  return input.map((key, value) => MapEntry(key, normalize(value)));
}

Tool _tool(
  String name,
  String description,
  Map<String, Schema> properties, {
  List<String> required = const [],
  bool readOnly = false,
  bool destructive = false,
}) => Tool(
  name: name,
  description: description,
  inputSchema: Schema.object(
    properties: properties,
    required: required,
    additionalProperties: false,
  ),
  annotations: ToolAnnotations(
    readOnlyHint: readOnly,
    destructiveHint: destructive,
  ),
);

Schema _choices(List<String> values, {String? description}) =>
    UntitledSingleSelectEnumSchema(values: values, description: description);

Schema _nullable(Schema value) => Schema.combined(anyOf: [value, Schema.nil()]);

final _calendar = Schema.string(
  description: 'Calendar href from calendar_list.',
  maxLength: 4096,
);
final _href = Schema.string(
  description: 'Resource href returned by an event tool.',
  maxLength: 4096,
);
final _etag = Schema.string(
  description: 'Exact ETag from the event tool, including quotes.',
  maxLength: 1024,
);
final _recurrenceId = Schema.string(
  description: 'Exact recurrenceId returned by an event tool.',
  maxLength: 40,
);
final _path = Schema.string(
  description: 'Absolute local path ending in .ics.',
  maxLength: 4096,
);
final _name = Schema.string(minLength: 1, maxLength: 200);
final _day = Schema.string(
  description: 'Date in YYYY-MM-DD format.',
  minLength: 10,
  maxLength: 10,
);
final _scope = _choices([
  'only',
  'following',
  'all',
], description: 'This occurrence, this and following, or the entire series.');
final _eventKey = <String, Schema>{
  'href': _href,
  'recurrenceId': _recurrenceId,
  'etag': _etag,
};
final _limit = Schema.int(minimum: 1, maximum: 200);
final _changeId = Schema.string(
  description: 'The changeId returned by a write or changes_list.',
  maxLength: 40,
);
final _planId = Schema.string(
  description: 'Medication plan ID from medication_plan_get or an event tool.',
  minLength: 1,
  maxLength: 200,
);
final _planMoment = Schema.string(
  description: 'Local YYYY-MM-DDTHH:mm[:ss] in the plan time zone, or an exact UTC time ending in Z.',
  maxLength: 30,
);
final _planRevision = Schema.int(
  description: 'The current revision returned by medication_plan_get.',
  minimum: 1,
);
final _planClock = Schema.string(
  description: 'Time in HH:mm format.',
  maxLength: 5,
);
final _medicationPlan = Schema.object(
  additionalProperties: false,
  required: ['calendar', 'name', 'start', 'packs'],
  properties: {
    'calendar': _calendar,
    'name': Schema.string(maxLength: 200),
    'unit': Schema.string(
      description: 'Custom unit as written. Choose unit or unitPreset.',
      maxLength: 60,
    ),
    'unitPreset': _choices([
      'tbl',
      'tablet',
      'capsule',
      'vial',
      'ampoule',
      'sachet',
      'drop',
      'millilitre',
    ]),
    'start': Schema.string(
      description: 'First dose in the plan time zone, YYYY-MM-DDTHH:mm.',
      maxLength: 19,
    ),
    'timeZone': Schema.string(
      description: 'IANA time zone. Defaults to the desktop zone on create and stays fixed on change.',
      maxLength: 80,
    ),
    'person': Schema.string(maxLength: 200),
    'doctor': Schema.string(maxLength: 200),
    'phone': Schema.string(maxLength: 100),
    'packs': Schema.list(
      description: 'Dosing entries in order. A physical pack starts with a regular entry and includes all following entries marked continuesPreviousPack. For one box of 100 tablets, split the units into 50 at 2 per dose, then 50 at 1 per dose with continuesPreviousPack true.',
      maxItems: 32,
      items: Schema.object(
        required: ['units', 'unitsPerDose', 'times'],
        additionalProperties: false,
        properties: {
          'units': Schema.num(
            description: 'Units used with this entry’s dosing, with up to two decimals. The entries for one physical pack add up to the pack size.',
          ),
          'unitsPerDose': Schema.num(
            description: 'Units per dose, with up to two decimals.',
          ),
          'continuesPreviousPack': Schema.bool(
            description: 'Use the same physical pack as the previous entry. This schedule starts when the previous entry’s units are used up. Defaults to false and must be false on the first entry.',
          ),
          'times': Schema.list(items: _planClock, maxItems: 24),
          'weekdays': Schema.list(
            description: 'ISO weekdays from 1 (Monday) to 7 (Sunday). Supply one time for a weekday pack. Omit for daily doses.',
            items: Schema.int(minimum: 1, maximum: 7),
            maxItems: 7,
          ),
          'notes': Schema.string(maxLength: 1000),
        },
      ),
    ),
    'skips': Schema.list(items: _day, maxItems: 366),
    'doseReminder': Schema.bool(
      description: 'Reminder at each dose. Defaults to true.',
    ),
    'eveningReminder': Schema.object(
      description: 'Remind the evening before the first dose of each day in each dosing entry, independently of doseReminder. Omitted means off, also when changing a plan, so start from saveInput. The time is in the plan time zone and defaults to 21:30.',
      additionalProperties: false,
      properties: {
        'enabled': Schema.bool(
          description: 'Defaults to true when this object is supplied.',
        ),
        'time': _planClock,
      },
    ),
    'callReminder': Schema.object(
      additionalProperties: false,
      properties: {
        'enabled': Schema.bool(description: 'Defaults to true.'),
        'workingDays': Schema.int(
          description:
              'Czech working days before supply ends. Defaults to five.',
        ),
        'time': _planClock,
      },
    ),
  },
);
final _eventFields = <String, Schema>{
  'calendar': _calendar,
  'title': Schema.string(minLength: 1, maxLength: 1000),
  'location': Schema.string(maxLength: 2000),
  'notes': Schema.string(maxLength: 20000),
  'start': Schema.string(
    description: 'YYYY-MM-DD or local YYYY-MM-DDTHH:mm[:ss].',
    maxLength: 19,
  ),
  'end': Schema.string(
    description: 'Same format as start. All-day end dates are exclusive.',
    maxLength: 19,
  ),
  'type': _choices(['event', 'birthday']),
  'birthYear': _nullable(Schema.int(minimum: 1, maximum: 9999)),
  'age': Schema.int(
    minimum: 1,
    maximum: 9998,
    description: 'Age on the event start date. Alternative to birthYear.',
  ),
  'repeat': Schema.object(
    properties: {
      'preset': _choices([
        'none',
        'daily',
        'weekdays',
        'weekly',
        'monthly',
        'yearly',
      ]),
      'count': Schema.int(minimum: 1, maximum: 100000),
      'until': _day,
    },
    required: ['preset'],
    additionalProperties: false,
  ),
  'reminders': Schema.list(
    description: 'Display reminders. Pass [] to clear these. Other alarms are preserved.',
    maxItems: 40,
    items: Schema.object(
      minProperties: 1,
      additionalProperties: false,
      properties: {
        'minutesBefore': Schema.int(minimum: 0, maximum: 1007989920),
        'secondsBefore': Schema.int(minimum: -86399, maximum: 60479395200),
        'daysBefore': Schema.int(minimum: 0, maximum: 99999),
        'at': Schema.string(
          description: 'HH:mm for an all-day reminder. Omit daysBefore for the same day.',
          maxLength: 5,
        ),
      },
    ),
  ),
};

final _dateWindow = <String, Schema>{
  'calendar': _calendar,
  'from': _day,
  'until': _day,
  'includeHidden': Schema.bool(
    description: 'Include hidden calendars. Defaults to true.',
  ),
  'limit': _limit,
  'offset': Schema.int(minimum: 0, maximum: 50000),
};
final _ics = Schema.string(
  description: 'Inline iCalendar text.',
  maxLength: maxCalendarBytes,
);

final _tools = [
  _tool(
    'calendar_list',
    'List CalDAV calendars and their visibility and permissions.',
    {},
    readOnly: true,
  ),
  _tool(
    'calendar_create',
    'Create an empty CalDAV calendar.',
    {'name': _name},
    required: ['name'],
  ),
  _tool(
    'calendar_update',
    'Rename a calendar, set its color, or clear its color.',
    {
      'calendar': _calendar,
      'name': _name,
      'color': _nullable(
        Schema.string(
          description: 'Hex color, with optional alpha. Use null to clear.',
          maxLength: 9,
        ),
      ),
    },
    required: ['calendar'],
  ),
  _tool(
    'calendar_set_visibility',
    'Show or hide a calendar in the desktop app.',
    {'calendar': _calendar, 'visible': Schema.bool()},
    required: ['calendar', 'visible'],
  ),
  _tool(
    'event_list',
    'List occurrences in a local date range of up to 366 days. The until date is exclusive. Timed starts are in UTC with eventTimeZone. takenAt identifies recorded doses.',
    _dateWindow,
    required: ['from', 'until'],
    readOnly: true,
  ),
  _tool(
    'event_search',
    'Search titles, locations and notes using the desktop calendar’s search rules. Timed starts are in UTC with eventTimeZone. takenAt identifies recorded doses.',
    {'query': Schema.string(minLength: 1, maxLength: 500), ..._dateWindow},
    required: ['query', 'from', 'until'],
    readOnly: true,
  ),
  _tool(
    'event_get',
    'Get a calendar event or a selected occurrence. Request raw for its iCalendar resource. Timed starts are in UTC with eventTimeZone. takenAt identifies recorded doses.',
    {'href': _href, 'recurrenceId': _recurrenceId, 'raw': Schema.bool()},
    required: ['href'],
    readOnly: true,
  ),
  _tool(
    'event_create',
    'Create an event. Missing reminders use the app defaults. Birthdays default to yearly repetition.',
    {
      ..._eventFields,
      'timeZone': Schema.string(
        description: 'IANA time zone for timed events. Defaults to the desktop time zone.',
        maxLength: 80,
      ),
    },
    required: ['calendar', 'title', 'start'],
  ),
  _tool(
    'event_update',
    'Edit the supplied fields using an ETag and recurrence scope. For a medication dose supply start alone and use only for a recurring dose or all for a single dose. Use medication_dose_taken to record a dose or to clear its record before moving it to a later day. Use medication_plan_save to change the plan. Dates and times use the event’s time zone. CalDAV may notify meeting participants.',
    {
      ..._eventKey,
      'scope': _scope,
      'changes': Schema.object(
        properties: _eventFields,
        minProperties: 1,
        additionalProperties: false,
      ),
      'drop_detached': Schema.bool(
        description: 'Allow removal of detached occurrences if the new rule would orphan them.',
      ),
    },
    required: ['href', 'etag', 'scope', 'changes'],
    destructive: true,
  ),
  _tool(
    'event_delete',
    'Delete an event, this occurrence, or this and following using the exact ETag. For medication use only to remove a recurring dose or all to remove a single dose or the call reminder. Use medication_plan_end for the plan. With scheduling enabled, the server can send cancellations to participants.',
    {..._eventKey, 'scope': _scope},
    required: ['href', 'etag', 'scope'],
    destructive: true,
  ),
  _tool(
    'medication_dose_taken',
    'Record one medication dose today or earlier in the plan’s time zone, or clear a record on any day. For “I took the evening dose”, find the matching dose with event_list or event_search and pass its href, etag and recurrenceId (required for a recurring dose, omitted for a single dose), with taken=true. Results give start in UTC and eventTimeZone for the dose’s time zone. takenAt identifies an already recorded dose. The title gets a check mark and the reminder is removed. Use taken=false to clear the record or change_undo to restore the previous occurrence.',
    {..._eventKey, 'taken': Schema.bool()},
    required: ['href', 'etag', 'taken'],
    destructive: true,
  ),
  _tool(
    'medication_plan_get',
    'Read a medication plan by planId or any member href. Returns saveInput, the remaining doses and call, stock, and doseRecords. The optional at moment defaults to now. doseRecords gives the current records of doses due up to at, with taken counts per physical pack and up to ten past doses without records. In a plan with dose changes within a pack, summary.packs has one item per entry and gives its physical pack number. The desktop opens the events as one plan.',
    {'planId': _planId, 'href': _href, 'at': _planMoment},
    readOnly: true,
  ),
  _tool(
    'medication_plan_save',
    'Create a medication plan or recompute it from effectiveAt (defaults to now). Use plan.eveningReminder to remind the evening before the first dose of the day, independently of the reminder at dose time. Use dryRun to preview without writes. To change a plan, pass planId and expectedRevision from saveInput. If a write is uncertain, repeat the same request with the returned planId and effectiveAt. change_undo restores every resource changed by the call. The desktop opens the events as one plan.',
    {
      'plan': _medicationPlan,
      'planId': _planId,
      'expectedRevision': _planRevision,
      'effectiveAt': _planMoment,
      'remainingUnits': Schema.num(
        description: 'Optional units counted in the active physical pack at effectiveAt. It is the whole box as the saved plan defines it, across all its dosing entries, including entries this call marks continuesPreviousPack. Units fill the entries from the last back. Omit it when nothing was counted.',
      ),
      'dryRun': Schema.bool(),
    },
    required: ['plan'],
    destructive: true,
  ),
  _tool(
    'medication_plan_end',
    'End a plan from effectiveAt (defaults to now), keeping earlier doses, or set deleteWhole to remove every plan resource, including the dose records. Pass the expectedRevision. If a write is uncertain, repeat the same request with the returned planId and effectiveAt. change_undo restores the changed resources and their dose records. The desktop opens surviving events as one plan.',
    {
      'planId': _planId,
      'expectedRevision': _planRevision,
      'effectiveAt': _planMoment,
      'deleteWhole': Schema.bool(),
    },
    required: ['planId', 'expectedRevision'],
    destructive: true,
  ),
  _tool(
    'invitation_respond',
    'Reply to a meeting invitation or apply a cancellation. Accepts a calendar event, an .ics file or inline iCalendar text. Reply delivery follows EasyCalendar settings. A delivered reply cannot be unsent.',
    {
      ..._eventKey,
      'path': _path,
      'ics': _ics,
      'save_to': _path,
      'calendar': _calendar,
      'identity': Schema.string(
        description: 'Invited email address when multiple identities match.',
        maxLength: 254,
      ),
      'invitationIndex': Schema.int(minimum: 0, maximum: 10000),
      'response': _choices([
        'accept',
        'tentative',
        'decline',
        'keep_cancelled',
        'remove',
      ]),
    },
    required: ['response'],
    destructive: true,
  ),
  _tool(
    'calendar_import',
    'Import iCalendar text or an .ics file into a calendar. Existing UIDs are skipped by default. Medication plan events are always skipped; change plans with the medication_plan tools.',
    {
      'calendar': _calendar,
      'path': _path,
      'ics': _ics,
      'on_conflict': _choices(['skip', 'update', 'keep_both']),
      'drop_participants': Schema.bool(
        description: 'Remove attendees and organizer from imported events.',
      ),
    },
    required: ['calendar'],
    destructive: true,
  ),
  _tool(
    'calendar_export',
    'Export a calendar as iCalendar text or to a new .ics file.',
    {'calendar': _calendar, 'path': _path},
    required: ['calendar'],
  ),
  _tool(
    'sync_now',
    'Sync with CalDAV and request a sync in a running EasyCalendar window.',
    {},
  ),
  _tool('changes_list', 'List recent MCP changes and their undo status.', {
    'limit': _limit,
  }, readOnly: true),
  _tool(
    'change_undo',
    'Undo one journal entry, including every resource in the original tool call. Reports a conflict if resources changed. A created calendar can be removed only while empty and with a server-supported conditional delete. A delivered invitation reply stays with the organizer. Restoring a scheduled event can send a new scheduling message.',
    {'changeId': _changeId},
    required: ['changeId'],
    destructive: true,
  ),
];
