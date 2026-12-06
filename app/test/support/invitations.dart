import 'dart:io';

import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/core/invitation.dart';

String sampleIcs(String name) {
  final path = 'test/fixtures/invitations/$name.ics';
  final file = File(path).existsSync() ? File(path) : File('../$path');
  return decodeIcalendar(file.readAsBytesSync());
}

MeetingInvitation sample(String name) =>
    fileInvitations(IcalDocument.parse(sampleIcs(name))).single;

const identities = {'attendee@example.invalid'};
final now = DateTime.utc(2026, 11, 30, 14);
