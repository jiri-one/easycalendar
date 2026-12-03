import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show DatabaseException;

import '../core/calendar.dart';
import '../core/event_edit.dart';
import '../core/icalendar.dart';
import '../data/caldav.dart';
import '../data/event_writer.dart';
import '../platform/calendar_control.dart';
import '../platform/linux_passwords.dart';

class ToolFailure implements Exception {
  const ToolFailure(this.code, this.message, [this.details = const {}]);

  final String code;
  final String message;
  final Map<String, Object?> details;

  Map<String, Object?> toJson() => {
    'code': code,
    'message': message,
    ...details,
  };
}

bool definitelyRejected(Object error) =>
    error is ResourceConflict ||
    error is ToolFailure && error.code == 'conflict' ||
    error is DavFailure &&
        error.status != null &&
        error.status! >= 400 &&
        error.status! < 500 &&
        error.status != 408;

bool canCompensate(Object error) {
  final cause = error is CalendarImportStopped ? error.cause : error;
  return cause != null &&
      (definitelyRejected(cause) ||
          cause is UnsupportedEventEdit ||
          cause is UnusableResourceEtag ||
          cause is EventMissing ||
          cause is FormatException ||
          cause is CalendarInputLimit ||
          cause is ToolFailure && cause.code == 'invalid_input');
}

ToolFailure describeError(Object error) => switch (error) {
  ToolFailure() => error,
  KeyringUnavailable() => const ToolFailure(
    'keyring',
    'The EasyCalendar keyring item could not be read. Check the user session and unlock the keyring.',
  ),
  DesktopControlFailure.starting => const ToolFailure(
    'desktop_unavailable',
    'EasyCalendar is starting. Retry the visibility change shortly.',
  ),
  DesktopControlFailure.unavailable => const ToolFailure(
    'desktop_unavailable',
    'Could not change visibility through EasyCalendar or lock its database.',
  ),
  MedicationWritePending() => const ToolFailure(
    'medication_write_pending',
    'Finish the pending plan save in the desktop calendar first.',
  ),
  MedicationRepairRequired(:final partial) => ToolFailure(
    'conflict',
    'The plan changed during a retry. Read the current plan before saving again.',
    medicationWriteDetails(partial),
  ),
  ResourceConflict() => const ToolFailure(
    'conflict',
    'The calendar changed. Read the current version before retrying.',
  ),
  EventMissing() => const ToolFailure(
    'not_found',
    'The event or occurrence does not exist.',
  ),
  DetachedOccurrences() => ToolFailure(
    'detached_occurrences',
    'This edit would discard detached occurrences. Read them and set drop_detached to true to proceed.',
    {
      'detached': [
        for (final serialized in error.occurrences)
          if (_detachedDate(serialized) case final id?)
            {'date': id.rawValue, 'timeZone': ?id.parameter('TZID')},
      ],
    },
  ),
  UnusableResourceEtag() => const ToolFailure(
    'unsupported_precondition',
    'The server did not supply a strong ETag for a conditional write.',
  ),
  UnsupportedEventEdit() => const ToolFailure(
    'unsupported_edit',
    'This operation cannot be applied with the selected scope or calendar.',
  ),
  CalendarInputLimit() => const ToolFailure(
    'input_limit',
    'Calendar data exceeded a size limit.',
  ),
  PartialCalendarWrite() => ToolFailure(
    'partial_write',
    'The result of the write could not be fully verified. Check the journal and sync before retrying.',
    medicationWriteDetails(error),
  ),
  CalendarImportStopped() => ToolFailure(
    'partial_import',
    'Import stopped after applying some items.',
    {'completed': error.completed},
  ),
  DavFailure(status: 401 || 403) => const ToolFailure(
    'authentication',
    'CalDAV rejected the account or its permissions.',
  ),
  DavFailure(problem: DavProblem.unverified) => const ToolFailure(
    'partial_write',
    'The CalDAV write could not be verified. Check the journal and sync before retrying.',
  ),
  DavFailure() => ToolFailure(
    'caldav_error',
    'The CalDAV server could not complete the request.',
    {if (error.status != null) 'status': error.status},
  ),
  TimeoutException() ||
  http.ClientException() ||
  SocketException() => const ToolFailure(
    'network',
    'Calendar network request failed or timed out.',
  ),
  FormatException() => const ToolFailure(
    'invalid_input',
    'Invalid calendar data or arguments.',
  ),
  FileSystemException() => const ToolFailure(
    'filesystem',
    'Could not open or write the requested file or calendar storage.',
  ),
  // SQLITE_BUSY and SQLITE_LOCKED: the desktop holds its cache during a sync.
  final DatabaseException database
      when const {5, 6}.contains(database.getResultCode()) =>
    const ToolFailure(
      'busy',
      'The calendar app is writing its data. Try again in a few seconds.',
    ),
  _ => const ToolFailure(
    'internal',
    'EasyCalendar could not complete the operation.',
  ),
};

Map<String, Object?> medicationWriteDetails(PartialCalendarWrite error) => {
  if (error.planId != null) ...{
    'planId': error.planId,
    'present': error.present.map((href) => href.toString()).toList(),
    'unconfirmed': error.unconfirmed.map((href) => href.toString()).toList(),
  },
};

IcalProperty? _detachedDate(String event) =>
    IcalDocument.parse('BEGIN:VCALENDAR\r\n${event}END:VCALENDAR\r\n')
        .calendars
        .singleOrNull
        ?.components('VEVENT')
        .singleOrNull
        ?.property('RECURRENCE-ID');
