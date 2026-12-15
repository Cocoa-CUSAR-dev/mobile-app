import 'package:cocoa_supply/models/profile_model.dart';
import 'package:cocoa_supply/services/dynamic_api_service.dart';
import 'package:cocoa_supply/config/api_endpoints.dart';
import 'package:cocoa_supply/services/event_log.dart';
import 'package:cocoa_supply/services/replay.dart';
import 'package:cocoa_supply/services/service_provider.dart';
import 'package:http/http.dart' as http;

class AuthService {
  AuthService({http.Client? client})
    : _provider = ServiceProvider<Profile>(
        storageKey: 'user_profile_data',
        endpoint: ApiEndpoints.me,
        isRealApi: true,
        client: client,
      ),
      _places = ServiceProvider<Map<String, dynamic>>(
        storageKey: 'constants_location',
        endpoint: ApiEndpoints.constants('location'),
        isRealApi: true,
        client: client,
      ),
      _account = ServiceProvider<Map<String, dynamic>>(
        storageKey: 'me_account',
        endpoint: ApiEndpoints.meAccount,
        isRealApi: true,
        client: client,
      );

  // ใช้ ServiceProvider พื้นฐานเหมือนเดิม
  final ServiceProvider<Profile> _provider;
  final ServiceProvider<Map<String, dynamic>> _places;
  final ServiceProvider<Map<String, dynamic>> _account;

  /// Save my email; blank removes it. The username stays as it is.
  Future<void> updateEmail(String email) async {
    final trimmed = email.trim();
    await _account.patchData({'email': trimmed.isEmpty ? null : trimmed});
  }

  /// ฟังก์ชันสำหรับดึงข้อมูลโปรไฟล์ทั้งหมด (ใช้ในหน้า Profile)
  Future<Profile?> getProfile() async {
    try {
      final Map<String, dynamic> result = await _provider.fetchSelf();
      print(result);
      return await _withPlaceNames(Profile.fromJson(result));
    } catch (e) {
      print('Error in getProfile: $e');
      rethrow;
    }
  }

  /// GET /me gives the subdistrict's id only (mobile-backend's /auth/me also
  /// sent the names), so the names come from the location list. If that
  /// lookup fails the profile still shows, without them.
  Future<Profile> _withPlaceNames(Profile profile) async {
    final id = profile.subdistrictId;
    if (id == null || id.isEmpty || profile.subdistrictName != null) return profile;
    try {
      final rows = await _places.fetchData((json) => json, queryParams: {'subdistrict_id': id});
      if (rows.isEmpty) return profile;
      final place = rows.first;
      return profile.withPlaceNames(
        subdistrictName: place['subdistrict_name']?.toString(),
        districtName: place['district_name']?.toString(),
        provinceName: place['province_name']?.toString(),
      );
    } catch (_) {
      return profile;
    }
  }

  /// แถม: ฟังก์ชันสำหรับ Clear Cache ตอน Logout
  Future<void> logout() async {
    // DynamicApiService caches province/district/subdistrict in a static
    // map that would otherwise survive into the next account's session.
    DynamicApiService.clearConstantsCache();
    // Forget the sign-in on this phone and cancel it on the server. This was
    // never called, so "logging out" kept the old token: the next person on
    // a shared phone acted (and was logged) as the previous one.
    // System log: send what this person did while still signed in as them
    // (a few seconds at most; offline, it goes later without a name).
    try {
      await EventLog.instance.flushNow().timeout(const Duration(seconds: 3));
    } catch (_) {}
    await _provider.logout();
    await resetReplay();
  }
}
