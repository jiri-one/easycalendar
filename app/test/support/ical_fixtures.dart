String vcalendar(List<String> lines, {String newline = '\r\n'}) => [
  'BEGIN:VCALENDAR',
  'VERSION:2.0',
  'PRODID:-//EasyCalendar//Test//EN',
  ...lines,
  'END:VCALENDAR',
  '',
].join(newline);

List<String> vevent(String uid, List<String> lines) => [
  'BEGIN:VEVENT',
  'UID:$uid',
  'DTSTAMP:20260101T120000Z',
  ...lines,
  'END:VEVENT',
];
