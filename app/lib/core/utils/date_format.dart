/// Date/time formatting for the wire format the API speaks: `YYYY-MM-DD` for
/// calendar dates and `HH:MM` for times (seconds are not accepted).
library;

String formatDate(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

String formatClock(DateTime time) =>
    '${time.hour.toString().padLeft(2, '0')}'
    ':${time.minute.toString().padLeft(2, '0')}';

/// `YYYY-MM-DD` → a local [DateTime] at midnight, or `null` when the input is
/// missing or malformed. Never throws: dates arrive from query strings.
DateTime? parseDateOnly(String? value) {
  if (value == null) return null;
  final parts = value.split('-');
  if (parts.length != 3) return null;
  final year = int.tryParse(parts[0]);
  final month = int.tryParse(parts[1]);
  final day = int.tryParse(parts[2]);
  if (year == null || month == null || day == null) return null;
  return DateTime(year, month, day);
}

/// Stripped weekday/month names for display-only strings (no `intl`).
const _dayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// The Today header title: `Today`, `Yesterday`, or `Fri, Dec 18` — the bar
/// says which day you are looking at (the old bar always read "Today" even
/// after the week strip picked another day).
String dayTitle(DateTime date, {DateTime? now}) {
  final t = now ?? DateTime.now();
  final today = DateTime(t.year, t.month, t.day);
  final day = DateTime(date.year, date.month, date.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  return '${_dayNames[day.weekday - 1]}, ${formatMonthDay(day)}';
}

/// Strips a `HH:MM:SS` timestamp down to the `HH:MM` the API accepts.
String toHourMinute(String time) =>
    time.length > 5 ? time.substring(0, 5) : time;

/// Display-only month/day ('Dec 18') — the composer's day hint and draft
/// banner. Kept out of the API helpers' contract above; `intl` stays unused
/// so the wire formatters stay dependency-free.
const _monthNames = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

String? formatMonthDay(DateTime? date) =>
    date == null ? null : '${_monthNames[date.month - 1]} ${date.day}';
