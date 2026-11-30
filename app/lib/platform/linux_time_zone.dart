import 'dart:async';
import 'dart:io';

import 'package:timezone/timezone.dart' as tz;

Future<tz.Location> extendLinuxZone(tz.Location location) async {
  if (!Platform.isLinux || location == tz.UTC) return location;
  try {
    final result = await Process.run(
      'zdump',
      ['-i', '-c', '1900,2151', location.name],
      environment: {'LC_ALL': 'C'},
    ).timeout(const Duration(seconds: 2));
    return result.exitCode == 0
        ? parseZoneTransitions(location, result.stdout as String)
        : location;
  } on ProcessException {
    return location;
  } on FormatException {
    return location;
  } on TimeoutException {
    return location;
  }
}

tz.Location parseZoneTransitions(tz.Location fallback, String zdump) {
  final start = DateTime.utc(1900).millisecondsSinceEpoch;
  final transitions = <int>[
    for (final at in fallback.transitionAt)
      if (at < start) at,
  ];
  final indexes = fallback.transitionZone.take(transitions.length).toList();
  final zones = fallback.zones.toList();
  var seenBaseline = false;
  for (final line in zdump.split('\n')) {
    if (line.isEmpty || line.startsWith('TZ=')) continue;
    final fields = line.split('\t');
    if (fields.length < 3 || fields.length > 5) {
      throw const FormatException('Invalid zdump row');
    }
    final offset = RegExp(r'^([+-])(\d\d)(\d\d)?(\d\d)?$')
        .firstMatch(fields[2]);
    if (offset == null) throw const FormatException('Invalid UTC offset');
    int part(int index) => int.parse(offset[index] ?? '0');
    final delta =
        Duration(hours: part(2), minutes: part(3), seconds: part(4)) *
        (offset[1] == '-' ? -1 : 1);
    final abbreviation = fields.length >= 4 ? fields[3] : '';
    final zone = tz.TimeZone(
      delta,
      isDst: fields.length == 5 && fields[4] == '1',
      abbreviation: abbreviation.isEmpty ? fields[2] : abbreviation,
    );
    final index = zones.indexOf(zone);
    if (index < 0) zones.add(zone);
    final isBaseline = fields[0] == '-' && fields[1] == '-';
    if (!isBaseline && !seenBaseline) {
      throw const FormatException('Missing zdump baseline');
    }
    final at = isBaseline
        ? start
        : DateTime.parse('${fields[0]}T${fields[1]}Z')
              .subtract(delta)
              .millisecondsSinceEpoch;
    if (transitions.isNotEmpty && at <= transitions.last) {
      throw const FormatException('Unsorted zdump output');
    }
    seenBaseline = true;
    transitions.add(at);
    indexes.add(index < 0 ? zones.length - 1 : index);
  }
  return seenBaseline
      ? tz.Location(fallback.name, transitions, indexes, zones)
      : fallback;
}
