// Address picker (province -> district -> subdistrict) load cost.
//
// The backend answers at real-world scale here: 77 provinces, 12 districts
// each (924, Thailand has 928) and 8 subdistricts per district (7,392,
// Thailand has ~7,400), with the same fields mobile-backend/backend-hub send.
// A request without the parent filter gets the whole country, as the real
// endpoint does.
//
// Each test prints what it measured (requests and bytes) so the numbers can
// be compared before and after a change, and asserts that only the lists
// narrowed to the picked province or district are asked for. Before this
// test, opening the address page sent ~2 MB (every district and subdistrict
// in the country) before anything was picked.

import 'dart:convert';

import 'package:cocoa_supply/services/dynamic_api_service.dart';
import 'package:cocoa_supply/widgets/pages/processing_station_register_page.dart';
import 'package:cocoa_supply/widgets/pages/register_role_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../widgets/pages/page_test_helpers.dart';

const _provinces = 77;
const _districtsPerProvince = 12;
const _subdistrictsPerDistrict = 8;

String _p(int i) => '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}';
String _d(int p, int i) => '00000000-0000-4000-9000-${(p * 100 + i).toString().padLeft(12, '0')}';
String _s(int p, int d, int i) =>
    '00000000-0000-4000-a000-${(p * 10000 + d * 100 + i).toString().padLeft(12, '0')}';

final List<Map<String, String>> _allProvinces = [
  for (var p = 0; p < _provinces; p++)
    {
      'province_id': _p(p),
      'province_name_th': 'จังหวัดทดสอบที่ $p',
      'province_name_en': 'Test Province $p',
      'description': '',
    },
];

final List<Map<String, String>> _allDistricts = [
  for (var p = 0; p < _provinces; p++)
    for (var d = 0; d < _districtsPerProvince; d++)
      {
        'district_id': _d(p, d),
        'district_name_th': 'อำเภอทดสอบที่ $p-$d',
        'district_name_en': 'Test District $p-$d',
        'province_id': _p(p),
        'description': '',
      },
];

final List<Map<String, String>> _allSubdistricts = [
  for (var p = 0; p < _provinces; p++)
    for (var d = 0; d < _districtsPerProvince; d++)
      for (var s = 0; s < _subdistrictsPerDistrict; s++)
        {
          'subdistrict_id': _s(p, d, s),
          'subdistrict_name_th': 'ตำบลทดสอบที่ $p-$d-$s',
          'subdistrict_name_en': 'Test Subdistrict $p-$d-$s',
          'district_id': _d(p, d),
          'description': '',
        },
];

/// A backend answering /api/v1/ref/constants/{key} like the real one, and
/// counting what it was asked for.
class _Backend {
  final List<String> requests = [];
  int bytes = 0;

  /// The list whose next request answers 500.
  String? failNext;

  late final http.Client client = MockClient((request) async {
    final key = request.url.pathSegments.last;
    if (key == failNext) {
      failNext = null;
      return http.Response('{}', 500);
    }
    final q = request.url.queryParameters;
    final List<Map<String, String>> rows = switch (key) {
      'province' => _allProvinces,
      'district' => q['province_id'] == null
          ? _allDistricts
          : _allDistricts.where((r) => r['province_id'] == q['province_id']).toList(),
      'subdistrict' => q['district_id'] == null
          ? _allSubdistricts
          : _allSubdistricts.where((r) => r['district_id'] == q['district_id']).toList(),
      'location' => [
          {'subdistrict_id': q['subdistrict_id'] ?? '', 'zip_code': '86000'},
        ],
      _ => const [],
    };
    final body = utf8.encode(jsonEncode(rows));
    if (request.url.path.contains('/ref/constants/')) {
      requests.add(request.url.query.isEmpty ? key : '$key?${request.url.query}');
      bytes += body.length;
    }
    return http.Response.bytes(body, 200,
        headers: {'content-type': 'application/json; charset=utf-8'});
  });

  int count(String key) => requests.where((r) => r == key || r.startsWith('$key?')).length;
  int unfiltered(String key) => requests.where((r) => r == key).length;

  String report() => '${requests.length} requests, ${(bytes / 1024).toStringAsFixed(1)} KB: $requests';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DynamicApiService.clearConstantsCache();
  });

  /// Opens the search dialog under [label] and picks [choice] by typing it.
  /// [notListed], when given, is a choice from another province or district:
  /// a list narrowed to the picked parent must not offer it.
  Future<void> pick(WidgetTester tester, String label, String choice, {String? notListed}) async {
    final field = find.ancestor(
      of: find.text(label, findRichText: true),
      matching: find.byType(Column),
    ).first;
    final icon = find.descendant(of: field, matching: find.byIcon(Icons.search));
    await tester.ensureVisible(icon);
    await tester.tap(icon);
    await tester.pumpAndSettle();
    final search = find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField));
    final tiles = find.descendant(of: find.byType(AlertDialog), matching: find.byType(ListTile));
    if (notListed != null) {
      await tester.enterText(search, notListed);
      await tester.pump();
      expect(tiles, findsNothing, reason: '$label offers "$notListed" from another area');
    }
    await tester.enterText(search, choice);
    await tester.pump();
    expect(tiles, findsOneWidget, reason: '$label should offer "$choice"');
    await tester.tap(tiles);
    await tester.pumpAndSettle();
  }

  void tallScreen(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
  }

  testWidgets('role form: opening the address page with nothing picked yet', (tester) async {
    tallScreen(tester);
    final backend = _Backend();
    await tester.pumpWidget(wrapPage(
      const RegisterRolePage(prefill: {
        'first_name': 'สมชาย',
        'last_name': 'โกโก้ดี',
        'nickname': 'สม',
        'birth_date': '1972-03-12',
        'phone_number': '0812345678',
      }),
      client: backend.client,
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ผู้รวบรวม (Hub)'));
    await tester.pump();
    await tester.tap(find.text('ถัดไป'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('ถัดไป'));
    await tester.tap(find.text('ถัดไป')); // about you -> address
    await tester.pumpAndSettle();

    // ignore: avoid_print
    print('[perf] role form, address page opened: ${backend.report()}');
    expect(find.text('จังหวัด *', findRichText: true), findsOneWidget);
    // Nothing picked yet: no district or subdistrict list to ask for.
    expect(backend.requests, ['province']);

    await pick(tester, 'จังหวัด *', 'จังหวัดทดสอบที่ 76');
    await pick(tester, 'อำเภอ *', 'อำเภอทดสอบที่ 76-4', notListed: 'อำเภอทดสอบที่ 75-4');
    await pick(tester, 'ตำบล *', 'ตำบลทดสอบที่ 76-4-5', notListed: 'ตำบลทดสอบที่ 76-3-5');
    // ignore: avoid_print
    print('[perf] role form, all three picked: ${backend.report()}');
    expect(backend.unfiltered('district'), 0);
    expect(backend.unfiltered('subdistrict'), 0);
    expect(backend.count('district'), 1);
    expect(backend.count('subdistrict'), 1);
    expect(backend.bytes, lessThan(40 * 1024));
  });

  testWidgets('station form: a district list that failed to load is asked for again',
      (tester) async {
    final backend = _Backend()..failNext = 'district';
    await tester.pumpWidget(wrapPage(const ProcessingStationRegisterPage(), client: backend.client));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, 'ศูนย์แปรรูปทดสอบ');
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.text('ต่อไป'));
      await tester.pumpAndSettle();
    }
    await pick(tester, 'จังหวัด *', 'จังหวัดทดสอบที่ 76');
    await tester.tap(find.text('ต่อไป')); // district step: the request fails
    await tester.pumpAndSettle();
    await tester.tap(find.text('ย้อนกลับ'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ต่อไป'));
    await tester.pumpAndSettle();

    await pick(tester, 'อำเภอ *', 'อำเภอทดสอบที่ 76-4');
  });

  testWidgets('station form: walking province -> district -> subdistrict', (tester) async {
    final backend = _Backend();
    await tester.pumpWidget(wrapPage(const ProcessingStationRegisterPage(), client: backend.client));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextFormField).first, 'ศูนย์แปรรูปทดสอบ');
    for (var i = 0; i < 3; i++) {
      // name -> found date -> address detail -> province
      await tester.tap(find.text('ต่อไป'));
      await tester.pumpAndSettle();
    }
    // ignore: avoid_print
    print('[perf] station form, province step: ${backend.report()}');
    expect(find.text('ขั้นตอนที่ 4 จาก 13'), findsOneWidget);
    expect(backend.requests, ['province']);

    await pick(tester, 'จังหวัด *', 'จังหวัดทดสอบที่ 76');
    await tester.tap(find.text('ต่อไป'));
    await tester.pumpAndSettle();
    await pick(tester, 'อำเภอ *', 'อำเภอทดสอบที่ 76-4', notListed: 'อำเภอทดสอบที่ 75-4');
    await tester.tap(find.text('ต่อไป'));
    await tester.pumpAndSettle();
    await pick(tester, 'ตำบล *', 'ตำบลทดสอบที่ 76-4-5', notListed: 'ตำบลทดสอบที่ 76-3-5');
    // ignore: avoid_print
    print('[perf] station form, all three picked: ${backend.report()}');
    expect(backend.unfiltered('district'), 0);
    expect(backend.unfiltered('subdistrict'), 0);
    expect(backend.requests, [
      'province',
      'district?province_id=${_p(76)}',
      'subdistrict?district_id=${_d(76, 4)}',
    ]);
  });
}
