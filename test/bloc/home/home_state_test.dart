// selectedDayOf: the day the home list reloads after a task is submitted
// (docs-and-plan#351). It used to reload today, so a farmer who opened a
// task from another day lost their place.

import 'package:cocoa_supply/bloc/home/home_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final today = DateTime(2026, 11, 30);
  final tuesday = DateTime(2026, 12, 1);

  test('keeps the day the list is showing', () {
    final loaded = HomeLoaded(dailyTasks: const [], currentTabIndex: 0, selectedDate: tuesday);
    expect(selectedDayOf(loaded, today: today), tuesday);
  });

  test('keeps the day while that day is still loading', () {
    final loading = HomeLoading(currentTabIndex: 0, selectedDate: tuesday);
    expect(selectedDayOf(loading, today: today), tuesday);
  });

  test('falls back to today before any day was picked', () {
    expect(selectedDayOf(const HomeInitial(), today: today), today);
  });
}
