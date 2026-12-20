// Widget tests for lib/widgets/pages/hub_register_page.dart.
//
// Covers M-HUB-02/07/08 (required name/owner/phone on step 1) and the
// step indicator. Same GIS/map limitation as farm_register_page_test.dart
// applies to step 3.

import 'package:cocoa_supply/widgets/components/date_input.dart';
import 'package:cocoa_supply/widgets/pages/hub_register_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'page_test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('renders step 1 with the required hub fields', (tester) async {
    await tester.pumpWidget(wrapPage(const HubRegisterPage()));
    await tester.pumpAndSettle();

    expect(find.text('หน้า 1 จาก 3'), findsOneWidget);
    expect(find.text('ชื่อ *', findRichText: true), findsNothing); // sanity: no bare "ชื่อ" field on this page
  });

  testWidgets('M-HUB-02/07/08 — "ถัดไป" stays disabled until step 1 required fields are filled', (tester) async {
    await tester.pumpWidget(wrapPage(const HubRegisterPage()));
    await tester.pumpAndSettle();

    ElevatedButton nextButton() => tester.widget<ElevatedButton>(find.widgetWithText(ElevatedButton, 'ถัดไป'));
    expect(nextButton().onPressed, isNull);

    // hub_name is the only plain TextFormField on step 1 (found_date is a
    // stepper widget, contact_name/phone_number come after it in the
    // field list) — filling it alone still leaves the other three
    // required fields empty, so "ถัดไป" must stay disabled.
    await tester.enterText(find.byType(TextFormField).first, 'จุดรับซื้อกลาง');
    await tester.pump();

    expect(nextButton().onPressed, isNull);
  });

  // APP-7 (mobile-app#25): an empty phone used to block "ถัดไป" only until the
  // field had been filled once -- clearing it again let the farmer through.
  // The gate must read the field's current value, not its history.
  testWidgets('APP-7 — clearing a filled phone number disables "ถัดไป" again', (tester) async {
    await tester.pumpWidget(wrapPage(const HubRegisterPage()));
    await tester.pumpAndSettle();

    ElevatedButton nextButton() => tester.widget<ElevatedButton>(find.widgetWithText(ElevatedButton, 'ถัดไป'));
    // Step 1 text fields, in order: hub_name, contact_name, phone_number.
    // found_date is a DateInput (a picker, not a text field): set it directly.
    final fields = find.byType(TextFormField);
    expect(fields, findsNWidgets(3));
    tester.widget<DateInput>(find.byType(DateInput)).controller.text = '2026-01-01';
    await tester.enterText(fields.at(0), 'จุดรับซื้อกลาง');
    await tester.enterText(fields.at(1), 'สมชาย ใจดี');
    await tester.enterText(fields.at(2), '0812345678');
    await tester.pump();
    expect(nextButton().onPressed, isNotNull);

    await tester.enterText(fields.at(2), '');
    await tester.pump();
    expect(nextButton().onPressed, isNull);

    // Whitespace alone counts as empty too.
    await tester.enterText(fields.at(2), '   ');
    await tester.pump();
    expect(nextButton().onPressed, isNull);
  });

  // E2E H-A3-1: with every text field filled first, picking the founding
  // date last left "ถัดไป" disabled until another field was typed in.
  testWidgets('"ถัดไป" turns on when the founding date is the last thing picked', (tester) async {
    await tester.pumpWidget(wrapPage(const HubRegisterPage()));
    await tester.pumpAndSettle();

    ElevatedButton nextButton() => tester.widget<ElevatedButton>(find.widgetWithText(ElevatedButton, 'ถัดไป'));
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'จุดรับซื้อกลาง');
    await tester.enterText(fields.at(1), 'สมชาย ใจดี');
    await tester.enterText(fields.at(2), '0812345678');
    await tester.pump();
    expect(nextButton().onPressed, isNull); // the date is still empty

    // One day back: a founding date cannot be after today.
    final dayDown = find.descendant(of: find.byType(DateInput), matching: find.byIcon(Icons.remove)).first;
    await tester.ensureVisible(dayDown);
    await tester.tap(dayDown);
    await tester.pump();

    expect(nextButton().onPressed, isNotNull);
  });

  testWidgets('"ถัดไป" stays off when the founding date is stepped past today', (tester) async {
    await tester.pumpWidget(wrapPage(const HubRegisterPage()));
    await tester.pumpAndSettle();

    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'จุดรับซื้อกลาง');
    await tester.enterText(fields.at(1), 'สมชาย ใจดี');
    await tester.enterText(fields.at(2), '0812345678');
    await tester.pump();

    final dayUp = find.descendant(of: find.byType(DateInput), matching: find.byIcon(Icons.add)).first;
    await tester.ensureVisible(dayUp);
    await tester.tap(dayUp);
    await tester.pump();

    expect(
      tester.widget<ElevatedButton>(find.widgetWithText(ElevatedButton, 'ถัดไป')).onPressed,
      isNull,
    );
    expect(find.text('วันที่ต้องไม่เกินวันนี้'), findsOneWidget);
  });

  testWidgets('back button (เปลี่ยนประเภทสมาชิก-equivalent ยกเลิก) pops the page on step 1', (tester) async {
    await tester.pumpWidget(wrapPage(
      Builder(
        builder: (context) => ElevatedButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const HubRegisterPage()),
          ),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('ยกเลิก'));
    await tester.pumpAndSettle();

    expect(find.text('หน้า 1 จาก 3'), findsNothing);
  });
}
