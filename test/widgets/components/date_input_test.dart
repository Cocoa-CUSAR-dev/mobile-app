// Widget tests for lib/widgets/components/date_input.dart.
//
// Covers M-ELEM-02 — the +/- day/month/year buttons adjust the date, and
// the controller is kept in yyyy-MM-dd form while the UI shows the
// Buddhist-era year.

import 'package:cocoa_supply/widgets/components/date_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  group('DateInput (M-ELEM-02)', () {
    testWidgets('shows the Buddhist-era year for a 2026-01-11 initial value', (tester) async {
      final controller = TextEditingController(text: '2026-01-11');
      await tester.pumpWidget(wrap(DateInput(label: 'วันที่', controller: controller)));

      expect(find.text('2569'), findsOneWidget);
      expect(find.text('ม.ค.'), findsOneWidget);
    });

    testWidgets('tapping the day + button advances the controller by one day', (tester) async {
      final controller = TextEditingController(text: '2026-01-11');
      await tester.pumpWidget(wrap(DateInput(label: 'วันที่', controller: controller)));

      await tester.tap(find.byIcon(Icons.add).first);
      await tester.pump();

      expect(controller.text, '2026-01-12');
    });

    testWidgets('tells the page after the date is written (onChanged)', (tester) async {
      final controller = TextEditingController(text: '2026-01-11');
      final seen = <String>[];
      await tester.pumpWidget(wrap(DateInput(
        label: 'วันที่',
        controller: controller,
        onChanged: () => seen.add(controller.text),
      )));

      await tester.tap(find.byIcon(Icons.add).first);
      await tester.pump();

      expect(seen, ['2026-01-12']);
    });

    testWidgets('day rolls over into the next month correctly', (tester) async {
      final controller = TextEditingController(text: '2026-01-31');
      await tester.pumpWidget(wrap(DateInput(label: 'วันที่', controller: controller)));

      await tester.tap(find.byIcon(Icons.add).first);
      await tester.pump();

      expect(controller.text, '2026-02-01');
    });

    testWidgets('tapping the month - button moves back a month', (tester) async {
      final controller = TextEditingController(text: '2026-02-15');
      await tester.pumpWidget(wrap(DateInput(label: 'วันที่', controller: controller)));

      // month picker is the middle column: add[0], month add, ... remove icons
      // order in the tree is day(+,-), month(+,-), year(+,-)
      await tester.tap(find.byIcon(Icons.remove).at(1));
      await tester.pump();

      expect(controller.text, '2026-01-15');
      expect(find.text('ม.ค.'), findsOneWidget);
    });

    testWidgets('typing directly into the year field updates the controller (พ.ศ. -> ค.ศ.)', (tester) async {
      final controller = TextEditingController(text: '2026-01-11');
      await tester.pumpWidget(wrap(DateInput(label: 'วันที่', controller: controller)));

      final yearField = find.widgetWithText(TextField, '2569');
      await tester.enterText(yearField, '2570');
      await tester.pump();

      expect(controller.text, '2027-01-11');
    });

    group('a date that has to be in the past (allowFuture: false)', () {
      String isoDay(DateTime d) =>
          '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      final today = DateTime.now();
      final todayText = isoDay(DateTime(today.year, today.month, today.day));

      testWidgets('stepping past today empties the controller and says why', (tester) async {
        final controller = TextEditingController(text: todayText);
        await tester.pumpWidget(wrap(DateInput(label: 'วันเกิด', controller: controller, allowFuture: false)));

        await tester.tap(find.byIcon(Icons.add).first); // tomorrow
        await tester.pump();

        expect(controller.text, isEmpty);
        expect(find.text('วันที่ต้องไม่เกินวันนี้'), findsOneWidget);
      });

      testWidgets('stepping back to today fills the controller and clears the message', (tester) async {
        final controller = TextEditingController(text: todayText);
        await tester.pumpWidget(wrap(DateInput(label: 'วันเกิด', controller: controller, allowFuture: false)));

        await tester.tap(find.byIcon(Icons.add).first);
        await tester.pump();
        await tester.tap(find.byIcon(Icons.remove).first);
        await tester.pump();

        expect(controller.text, todayText);
        expect(find.text('วันที่ต้องไม่เกินวันนี้'), findsNothing);
      });

      testWidgets('typing a future Buddhist-era year is refused', (tester) async {
        final controller = TextEditingController(text: todayText);
        await tester.pumpWidget(wrap(DateInput(label: 'วันเกิด', controller: controller, allowFuture: false)));

        final yearField = find.widgetWithText(TextField, '${today.year + 543}');
        await tester.enterText(yearField, '${today.year + 543 + 1}');
        await tester.pump();

        expect(controller.text, isEmpty);
        expect(find.text('วันที่ต้องไม่เกินวันนี้'), findsOneWidget);
      });

      testWidgets('the default still accepts a future date', (tester) async {
        final controller = TextEditingController(text: todayText);
        await tester.pumpWidget(wrap(DateInput(label: 'วันที่', controller: controller)));

        await tester.tap(find.byIcon(Icons.add).first);
        await tester.pump();

        expect(controller.text, isNotEmpty);
        expect(find.text('วันที่ต้องไม่เกินวันนี้'), findsNothing);
      });
    });
  });
}
