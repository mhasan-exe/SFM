import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// A shared "pick a date, see its whole week" control used by the
/// Timetable, Fixtures, and Leaves admin pages. A single date alone
/// doesn't give a useful view of a schedule — you need to see the week
/// it falls in, with the option to page forward/back a week at a time or
/// jump straight to any date via the calendar icon.
///
/// The week always runs Monday..Sunday (or Monday..Saturday when
/// [weekLength] is 6, matching the school's 6-day week used on the
/// Timetable page) — Monday-start to match `kAllDayNames`/`dayNameForDate`
/// everywhere else in the app.
class WeekNavigatorBar extends StatelessWidget {
  final DateTime selectedDate;
  final ValueChanged<DateTime> onDateChanged;
  final int weekLength;

  /// Optional "Show original" toggle, used only by the Timetable page (to
  /// reveal the permanent teacher underneath an exception's effective
  /// one). Leave [onShowOriginalChanged] null to hide the toggle entirely
  /// — that's what the Fixtures and Leaves pages do, since "original"
  /// doesn't mean anything for those.
  final bool showOriginal;
  final ValueChanged<bool>? onShowOriginalChanged;

  const WeekNavigatorBar({
    super.key,
    required this.selectedDate,
    required this.onDateChanged,
    this.weekLength = 7,
    this.showOriginal = false,
    this.onShowOriginalChanged,
  });

  /// The Monday that starts the week containing [date].
  static DateTime mondayOf(DateTime date) {
    final day = DateTime(date.year, date.month, date.day);
    return day.subtract(Duration(days: day.weekday - 1));
  }

  /// Every calendar date in the week containing [date], starting Monday.
  static List<DateTime> datesInWeek(DateTime date, {int length = 7}) {
    final monday = mondayOf(date);
    return List.generate(length, (i) => monday.add(Duration(days: i)));
  }

  @override
  Widget build(BuildContext context) {
    final monday = mondayOf(selectedDate);
    final end = monday.add(Duration(days: weekLength - 1));
    final monthDayFmt = DateFormat('MMM d');
    final dayOnlyFmt = DateFormat('d');
    final sameMonth = monday.month == end.month;
    final label = sameMonth
        ? '${monthDayFmt.format(monday)} – ${dayOnlyFmt.format(end)}'
        : '${monthDayFmt.format(monday)} – ${monthDayFmt.format(end)}';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Previous week',
            icon: const Icon(Icons.chevron_left),
            onPressed: () => onDateChanged(selectedDate.subtract(const Duration(days: 7))),
          ),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () async {
                final picked = await showDatePicker(
                  context: context,
                  initialDate: selectedDate,
                  firstDate: DateTime.now().subtract(const Duration(days: 730)),
                  lastDate: DateTime.now().add(const Duration(days: 730)),
                );
                if (picked != null) onDateChanged(picked);
              },
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.calendar_today, size: 15),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'Week of $label',
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          ),
          IconButton(
            tooltip: 'Next week',
            icon: const Icon(Icons.chevron_right),
            onPressed: () => onDateChanged(selectedDate.add(const Duration(days: 7))),
          ),
          if (!_isThisWeek())
            TextButton(
              onPressed: () => onDateChanged(DateTime.now()),
              child: const Text('Today'),
            ),
          if (onShowOriginalChanged != null) ...[
            const SizedBox(width: 4),
            const Text('Show original', style: TextStyle(fontSize: 12, color: Colors.white70)),
            Switch(value: showOriginal, onChanged: onShowOriginalChanged),
          ],
        ],
      ),
    );
  }

  bool _isThisWeek() {
    final now = DateTime.now();
    return mondayOf(now) == mondayOf(selectedDate);
  }
}
