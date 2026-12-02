import 'dart:async';
import 'dart:io';

import 'package:easycalendar/mcp/server.dart';

void main() {
  runZoned(
    EasyCalendarMcp.new,
    zoneSpecification: ZoneSpecification(
      print: (_, _, _, line) => stderr.writeln(line),
    ),
  );
}
