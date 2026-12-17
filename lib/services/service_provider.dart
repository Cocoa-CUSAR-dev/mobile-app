import 'dart:convert';
import 'package:cocoa_supply/config/api_endpoints.dart';
import 'package:cocoa_supply/services/flow.dart';
import 'package:cocoa_supply/services/replay.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

/// The server answered, and said no (a non-2xx status with its own reason).
///
/// Thrown by postData/putData instead of a bare String so callers can tell
/// "the server rejected this" from "the network failed" by the status code
/// -- see TaskBloc's SubmitTaskAction, which must not queue a rejected answer
/// for a resend that can never succeed (docs-and-plan#223). toString() is the
/// server's message, so code that shows `'$e'` reads exactly as before.
class ServerRejection implements Exception {
  final int statusCode;
  final String message;
  /// The whole JSON answer, for the few callers that need more than the text.
  final Map<String, dynamic>? body;
  const ServerRejection(this.statusCode, this.message, [this.body]);

  /// Sending the same answer again cannot help: the server judged the answer
  /// (or the farmer's right to send it) itself. 401 (session expired), 408
  /// (timeout) and 429 (rate limit) are about the moment, not the answer,
  /// so a later retry can still succeed.
  bool get isPermanent =>
      statusCode >= 400 && statusCode < 500 && statusCode != 401 && statusCode != 408 && statusCode != 429;

  @override
  String toString() => message;
}

class ServiceProvider<T> {
  final String storageKey;
  final String endpoint;
  final bool isRealApi;
  final bool useCookie;
  // The backend this endpoint's group is served from. Overridable at build
  // time via --dart-define=API_BASE_URL=... (e.g. the CI web build points
  // this at the deployed backend), or for one group with
  // API_BASE_URL_<GROUP> -- see lib/config/api_endpoints.dart.
  late final String baseUrl = apiBaseUrlFor(apiGroupOf(endpoint));
  final http.Client _client;

  // เดิมเก็บเป็น "คุกกี้" (อ่านจาก response header set-cookie แล้วส่งกลับเป็น
  // header Cookie: เอง) — วิธีนี้ใช้ไม่ได้บน web build เพราะเบราว์เซอร์ปิดกั้นไม่ให้
  // JS อ่าน set-cookie เลย (ทุกเบราว์เซอร์) และต่อให้อ่านได้ คุกกี้ก็ส่งข้าม origin
  // ไม่ได้อยู่ดี (GitHub Pages เรียก backend คนละโดเมน, ดู mobile-backend's
  // auth_middleware.go) เปลี่ยนมาเก็บ JWT ตรง ๆ จาก field "token" ใน response
  // body แล้วส่งเป็น header Authorization: Bearer แทน — เป็น header ธรรมดา
  // ไม่ติดปัญหา SameSite/third-party-cookie ใด ๆ
  static const String _tokenKey = 'auth_token';
  static const String _refreshKey = 'auth_refresh_token';

  /// The session token, for the system log's own sender.
  static Future<String?> currentToken() => _storage.read(key: _tokenKey);

  // One refresh at a time, whoever asks: the backend uses a refresh token up
  // the first time it is presented, so two screens that both get a 401 at the
  // same moment must share one refresh instead of each sending the token.
  static Future<bool>? _refreshInFlight;

  // APP-2: was plain SharedPreferences (unencrypted on-device storage) for
  // both the session cookie and every cached API response -- backed by the
  // platform keystore/keychain instead (Android EncryptedSharedPreferences,
  // iOS Keychain). One shared instance is fine: flutter_secure_storage
  // handles its own concurrent access internally, same as
  // SharedPreferences.getInstance() did.
  static const FlutterSecureStorage _storage = FlutterSecureStorage();

  ServiceProvider({
    required this.storageKey,
    required this.endpoint,
    this.isRealApi = false,
    this.useCookie = true,
    http.Client? client,
  }) : _client = client ?? http.Client();

  // --- PRIVATE HELPERS ---

  Future<void> _simulateNetworkDelay() async {
    await Future.delayed(const Duration(milliseconds: 500));
  }

  /// From the last isLoggedIn(): an admin handed this account a temporary
  /// password, which it must replace before going on.
  bool mustResetPassword = false;

  Future<bool> isLoggedIn() async {
    mustResetPassword = false;
    final uri = Uri.parse('${apiBaseUrlFor(ApiGroup.me)}${ApiEndpoints.me}');
    try {
      // เพิ่ม timeout เพื่อป้องกันกรณีเชื่อมต่อนานเกินไป
      final response = await _authorized(
        (headers) => _client.get(uri, headers: headers).timeout(const Duration(seconds: 10)),
        forceAuth: true,
      );
      if (response.statusCode == 401) {
        print('UNAUTHORIZED');
        await logout();
        return false;
      }else if(response.statusCode == 200){
        final data = jsonDecode(response.body);
        final List roles = data['roles'] ?? [];
        if (roles.isEmpty){
          logout();
          return false;
        }
        mustResetPassword = data['must_reset_password'] == true;
        // Session replay, when on: by user id only.
        identifyReplay(data['user_id']?.toString());
      }
      // อ่านใหม่: ถ้า token เพิ่งถูกต่ออายุตอนเช็ค ค่าที่อ่านไว้ก่อนหน้าเป็นของเก่า
      final String? current = await _storage.read(key: _tokenKey);
      return current != null && current.isNotEmpty;
    } catch (e) {
      print(e);
      return false;
    }

  }

  Future<Map<String, String>> _getHeaders({bool forceAuth = false}) async {
    final String? token = await _storage.read(key: _tokenKey);
    // System log: the backend records the end of the attempt itself
    // (flow_completed) when the save arrives with its id.
    final flowId = UserFlow.requestFlowId;
    return {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      'X-Client': 'mobile',
      if (flowId != null) 'X-Flow-Id': flowId,
      if (token != null && (useCookie || forceAuth)) 'Authorization': 'Bearer $token',
    };
  }

  // ตรวจแบบหยาบๆ ว่าหน้าตาเหมือน JWT จริงไหม (3 ส่วนคั่นด้วยจุด ไม่มีส่วนไหนว่าง)
  // ก่อนเก็บ -- endpoint ทั่วไป (ไม่ใช่ auth) ที่บังเอิญมี field ชื่อ "token" อยู่
  // ด้วยเหตุผลอื่น (เช่น pagination cursor, upload token) จะไม่ผ่านเช็คนี้ จึงไม่
  // ไปทับ session token จริงที่ใช้งานได้อยู่แบบเงียบๆ
  /// The user id inside a sign-in token, or null. Read only, not checked:
  /// the server checks the token, this only labels a recording.
  static String? _tokenSubject(String token) {
    try {
      final part = token.split('.')[1];
      final json = utf8.decode(base64Url.decode(base64Url.normalize(part)));
      final sub = (jsonDecode(json) as Map<String, dynamic>)['sub'];
      return sub is String ? sub : null;
    } catch (_) {
      return null;
    }
  }

  bool _looksLikeJwt(String value) {
    final parts = value.split('.');
    return parts.length == 3 && parts.every((p) => p.isNotEmpty);
  }

  // เก็บ session token จาก field "access_token" / "refresh_token" ใน response body
  // (backend ส่งมาเป็นคู่ ไม่ใช่ header set-cookie — ดูคอมเมนต์ที่ _tokenKey)
  // เรียกทุกครั้งหลัง request
  // ไม่ว่า useCookie จะเป็น true/false ก็ตาม (login/register ไม่ได้ "แนบ" token
  // ไปกับ request ขาออก แต่ยังต้องรับ token ที่ตอบกลับมา) — เผื่อ response
  // ไม่ใช่ JSON object (เช่น fetchData คืน list) จึงห่อด้วย try/catch
  //
  // คืนค่า body ที่ decode แล้วกลับไปด้วย (หรือ null ถ้า decode ไม่ได้) เพื่อให้
  // ผู้เรียกใช้ค่านี้ต่อได้เลยแทนที่จะต้อง jsonDecode(response.body) ซ้ำอีกรอบ
  Future<dynamic> _updateToken(http.Response response) async {
    dynamic decoded;
    try {
      decoded = jsonDecode(response.body);
    } catch (_) {
      // response ไม่ใช่ JSON — ไม่มี token ให้เก็บ, ไม่มีอะไรให้คืนกลับ
      return null;
    }
    if (decoded is Map && decoded['access_token'] is String) {
      final String token = decoded['access_token'] as String;
      if (token.isNotEmpty && _looksLikeJwt(token)) {
        await _storage.write(key: _tokenKey, value: token);
        // Session replay: a new sign-in (login, sign-up, refresh) names the
        // recording by user id -- the token's subject -- straight away.
        identifyReplay(_tokenSubject(token));
        // refresh token มาพร้อม access token เสมอ -- เก็บเฉพาะตอนที่ access token
        // ผ่านเช็ค เพื่อไม่ให้ field ชื่อเดียวกันจาก endpoint อื่นมาทับ
        final Object? refresh = decoded['refresh_token'];
        if (refresh is String && refresh.isNotEmpty) {
          await _storage.write(key: _refreshKey, value: refresh);
        }
      }
    }
    return decoded;
  }

  /// ข้อความ error จาก response ที่ไม่สำเร็จ: backend ตอบ {"detail": "..."}
  /// (ถ้า request ผิดรูปแบบ detail เป็น list -- ไม่มีข้อความเดียวให้โชว์)
  String? _errorOf(dynamic decoded) {
    if (decoded is! Map) return null;
    for (final key in const ['detail', 'error', 'message']) {
      final Object? value = decoded[key];
      if (value is String && value.isNotEmpty) return value;
    }
    return null;
  }

  /// ส่ง request ที่ต้องแนบ token ถ้าได้ 401 ก็ลองขอ token ใหม่ด้วย refresh token
  /// แล้วส่งซ้ำอีกครั้งเดียว (access token หมดอายุทุกชั่วโมง) -- request ที่ไม่แนบ
  /// token (login, register) ไม่ผ่านทางนี้
  Future<http.Response> _authorized(
    Future<http.Response> Function(Map<String, String> headers) send, {
    bool forceAuth = false,
  }) async {
    var response = await send(await _getHeaders(forceAuth: forceAuth));
    if (response.statusCode == 401 &&
        (useCookie || forceAuth) &&
        await _refreshSession()) {
      response = await send(await _getHeaders(forceAuth: forceAuth));
    }
    return response;
  }

  Future<bool> _refreshSession() {
    return _refreshInFlight ??= _requestNewTokens().whenComplete(() {
      _refreshInFlight = null;
    });
  }

  Future<bool> _requestNewTokens() async {
    final String? refresh = await _storage.read(key: _refreshKey);
    if (refresh == null || refresh.isEmpty) return false;
    try {
      final uri = Uri.parse(
        '${apiBaseUrlFor(ApiGroup.auth)}${ApiEndpoints.authRefresh}',
      );
      final response = await _client
          .post(
            uri,
            headers: {'Content-Type': 'application/json', 'Accept': 'application/json'},
            body: jsonEncode({'refresh_token': refresh}),
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) return false;
      await _updateToken(response);
      return true;
    } catch (_) {
      return false;
    }
  }

  String _generateCacheKey(Map<String, dynamic>? queryParams) {
    if (queryParams == null || queryParams.isEmpty) {
      return storageKey;
    }
    
    // แปลง Map เป็น String เช่น {date: 2024-05-20, type: urgent} 
    // กลายเป็น storageKey_date=2024-05-20_type=urgent
    final sortedParams = Map.fromEntries(
        queryParams.entries.toList()..sort((e1, e2) => e1.key.compareTo(e2.key)));
    
    final queryString = sortedParams.entries
        .map((e) => '${e.key}=${e.value}')
        .join('_');
        
    return '${storageKey}_$queryString';
  }

  // 2. ปรับปรุงการบันทึก (รับ key เพิ่ม)
  Future<void> _saveToLocal(dynamic data, String effectiveKey) async {
    await _storage.write(key: effectiveKey, value: jsonEncode(data));
  }

  // 3. ปรับปรุงการดึงจาก Local (รับ key เพิ่ม)
  Future<List<T>> _fetchFromLocal(
    T Function(Map<String, dynamic>) creator,
    String effectiveKey,
  ) async {
    final String? dataString = await _storage.read(key: effectiveKey);
    if (dataString != null) {
      final List<dynamic> jsonData = jsonDecode(dataString);
      return jsonData.map((e) => creator(e as Map<String, dynamic>)).toList();
    }
    return [];
  }

  // --- PUBLIC METHODS ---

  /// [persist] false skips keeping the answer in secure storage for offline
  /// use: for public lists that are cheap to ask again but slow to encrypt
  /// and write on a weak phone (the address lists, see fetchConstants).
  Future<List<T>> fetchData(
    T Function(Map<String, dynamic>) creator, {
    Map<String, dynamic>? queryParams,
    bool persist = true,
  }) async {
    // สร้าง Key สำหรับ Cache โดยอิงตาม Query Params
    final effectiveKey = _generateCacheKey(queryParams);

    if (isRealApi) {
      final uri = Uri.parse('$baseUrl$endpoint').replace(queryParameters: queryParams);
      try {
        final response = await _authorized(
          (headers) => _client.get(uri, headers: headers).timeout(const Duration(seconds: 10)),
        );

        final decoded = await _updateToken(response);

        if (response.statusCode == 200) {
          final List<dynamic> jsonData = decoded as List<dynamic>;
          // บันทึกโดยใช้ effectiveKey
          if (persist) await _saveToLocal(jsonData, effectiveKey);
          return jsonData
              .map((e) => creator(e as Map<String, dynamic>))
              .toList();
        } else {
          // กรณี Server Error (เช่น 500) ให้ดึงจาก Cache ที่ตรงกับ Query นี้
          return await _fetchFromLocal(creator, effectiveKey);
        }
      } catch (e) {
        print('Network Error: $e. Falling back to cache with key: $effectiveKey');
        return await _fetchFromLocal(creator, effectiveKey);
      }
    } else {
      await _simulateNetworkDelay();
      return await _fetchFromLocal(creator, effectiveKey);
    }
  }

  /// Post Data (POST) - เปลี่ยนจาก void เป็น Future<dynamic> เพื่อคืนค่าที่ Server ส่งมา
  ///
  /// [pathSuffix] ต่อท้าย endpoint (เช่น `$taskId/responses` ใต้ /tasks)
  Future<dynamic> postData(Map<String, dynamic> payload, {String? pathSuffix}) async {
    if (isRealApi) {
      final uri = Uri.parse('$baseUrl$endpoint${pathSuffix == null ? '' : '/$pathSuffix'}');
      try {
        final response = await _authorized(
          (headers) => _client.post(uri, headers: headers, body: jsonEncode(payload)),
        );

        // อัปเดต token จาก Response -- คืนค่า body ที่ decode แล้วกลับมาด้วย
        // เลย ไม่ต้อง jsonDecode(response.body) ซ้ำอีกรอบ (ของเดิม decode 2
        // รอบทั้งที่คอมเมนต์ข้างล่างบอกว่าตั้งใจจะ decode แค่ครั้งเดียว)
        final dynamic responseData = await _updateToken(response);

        // 2. _updateToken decode ไม่ได้ (เช่น Server ล่มแล้วพ่น HTML ออกมา) จะได้
        // null กลับมา -- เดิมเช็คจาก FormatException ตอน jsonDecode ตรงนี้เอง
        // ตอนนี้ decode ไปแล้วใน _updateToken จึงต้องเช็คจากผลลัพธ์แทน (ของจริง
        // ที่ decode ได้เป็น null literal มีโอกาสเกิดน้อยมากและไม่ใช่ response
        // shape ที่ backend endpointไหนใช้).
        if (responseData == null && response.body.trim() != 'null') {
          throw "เซิร์ฟเวอร์ตอบกลับผิดพลาด (Invalid JSON)";
        }

        if (response.statusCode >= 200 && response.statusCode < 300) {
          // ใช้ช่วง 200-299 ครอบคลุมทั้ง OK (200), Created (201), No Content (204)
          print('POST Success: $responseData');
          return responseData;
        } else {
          // 3. ดึง Error Message อย่างปลอดภัย (ป้องกันกรณี responseData ไม่ใช่ Map หรือไม่มี key error)
          final String errorMessage = _errorOf(responseData) ?? 'Post Error';

          throw ServerRejection(
            response.statusCode,
            errorMessage,
            responseData is Map<String, dynamic> ? responseData : null,
          );
        }
      } catch (e) {
        // 4. จัดการ Error อื่นๆ เช่น No Internet หรือ Timeout
        rethrow;
      }
    } else {
      // Mock Logic: บันทึกลง Local และคืนค่า payload กลับไป
      await _simulateNetworkDelay();
      final String? existingString = await _storage.read(key: storageKey);
      List<dynamic> existingData = existingString != null
          ? jsonDecode(existingString)
          : [];
      existingData.add(payload);
      await _storage.write(key: storageKey, value: jsonEncode(existingData));
      return payload;
    }
  }

  /// Upload one file as multipart/form-data to `endpoint/pathSuffix`, e.g.
  /// /farms/{farmId}/image. Takes bytes rather than a path because the web
  /// build (LIFF) has no file path to read from.
  Future<dynamic> uploadFile(
    String pathSuffix, {
    required String field,
    required List<int> bytes,
    required String filename,
  }) async {
    final uri = Uri.parse('$baseUrl$endpoint/$pathSuffix');
    final response = await _authorized((headers) async {
      // A MultipartRequest can only be sent once, so a retry builds a new one.
      final request = http.MultipartRequest('POST', uri);
      request.headers['Accept'] = 'application/json';
      final String? authorization = headers['Authorization'];
      if (authorization != null) request.headers['Authorization'] = authorization;
      request.files.add(http.MultipartFile.fromBytes(field, bytes, filename: filename));
      final streamed = await _client.send(request).timeout(const Duration(seconds: 60));
      return http.Response.fromStream(streamed);
    });
    final decoded = await _updateToken(response);

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return decoded;
    }
    // A ServerRejection like the other calls, so callers can tell "the server
    // refused this file" (permanent) from "no signal" (docs-and-plan#394).
    // The backend's 422 puts the reason under fields.<field>; prefer it over
    // the generic "Invalid input".
    final Object? fields = decoded is Map ? decoded['fields'] : null;
    final Object? fieldError = fields is Map ? fields[field] : null;
    throw ServerRejection(
      response.statusCode,
      fieldError is String && fieldError.isNotEmpty
          ? fieldError
          : _errorOf(decoded) ?? 'Upload Error (${response.statusCode})',
      decoded is Map<String, dynamic> ? decoded : null,
    );
  }

  /// Fetch a single object (GET) with local cache fallback, for endpoints
  /// keyed by more than a bare id (e.g. /tasks/:taskId/form). Mirrors
  /// fetchData's cache-then-serve behaviour, but for one JSON object
  /// instead of a list — needed so the offline-first requirement holds
  /// for endpoints like this one too.
  Future<Map<String, dynamic>> fetchOneCached(String pathSuffix) async {
    final effectiveKey = '${storageKey}_$pathSuffix';

    if (isRealApi) {
      final uri = Uri.parse('$baseUrl$endpoint/$pathSuffix');
      try {
        final response = await _authorized(
          (headers) => _client.get(uri, headers: headers).timeout(const Duration(seconds: 35)),
        );
        final decoded = await _updateToken(response);

        if (response.statusCode == 200) {
          final data = decoded as Map<String, dynamic>;
          await _saveToLocal(data, effectiveKey);
          return data;
        } else {
          final cached = await _fetchOneFromLocal(effectiveKey);
          if (cached != null) return cached;
          throw _errorOf(decoded) ?? 'Fetch error';
        }
      } catch (e) {
        final cached = await _fetchOneFromLocal(effectiveKey);
        if (cached != null) return cached;
        rethrow;
      }
    } else {
      await _simulateNetworkDelay();
      return await _fetchOneFromLocal(effectiveKey) ?? {};
    }
  }

  Future<Map<String, dynamic>?> _fetchOneFromLocal(String effectiveKey) async {
    final String? dataString = await _storage.read(key: effectiveKey);
    if (dataString != null) {
      return jsonDecode(dataString) as Map<String, dynamic>;
    }
    return null;
  }

  /// Fetch Single Data (GET) at the endpoint's own path, e.g. /auth/me --
  /// unlike fetchOne(id), nothing is appended after `endpoint`, so this
  /// never produces a trailing-slash URL for endpoints with no id segment.
  Future<Map<String, dynamic>> fetchSelf() async {
    if (isRealApi) {
      final uri = Uri.parse('$baseUrl$endpoint');
      try {
        // RootScaffold leaves _isLoading true until this future settles,
        // and while it is true the whole screen is a bare spinner -- no
        // nav bar, no retry. A connection that stalls without erroring
        // (weak signal out on a farm) would hang the app until force
        // quit, so this has to fail rather than wait. Same 10s as
        // isLoggedIn() and fetchAll().
        final response = await _authorized(
          (headers) => _client.get(uri, headers: headers).timeout(const Duration(seconds: 10)),
        );
        final decoded = await _updateToken(response);

        if (response.statusCode == 200) {
          // _updateToken returns null when the body is not JSON at all, so
          // a bare cast would throw an opaque TypeError here -- and
          // RootScaffold's catch swallows it, leaving the same silently
          // empty profile page this endpoint was just fixed to stop
          // producing. Fail with something readable instead.
          if (decoded is! Map<String, dynamic>) {
            throw "รูปแบบข้อมูลโปรไฟล์ไม่ถูกต้อง";
          }
          return decoded;
        } else {
          throw _errorOf(decoded) ?? "Fetch Self Error";
        }
      } catch (e) {
        rethrow;
      }
    } else {
      await _simulateNetworkDelay();
      return {};
    }
  }

  /// Fetch Single Data (GET) - สำหรับ /tasks/:taskId
  Future<Map<String, dynamic>> fetchOne(String id) async {
    if (isRealApi) {
      final uri = Uri.parse('$baseUrl$endpoint/$id');
      try {
        final response = await _authorized((headers) => _client.get(uri, headers: headers));
        final decoded = await _updateToken(response);

        if (response.statusCode == 200) {
          print(response.body);
          return decoded as Map<String, dynamic>;
        } else {
          throw _errorOf(decoded) ?? "Fetch One Error";
        }
      } catch (e) {
        rethrow;
      }
    } else {
      await _simulateNetworkDelay();
      return {}; // Mock ตามความเหมาะสม
    }
  }

  /// GET one object that may legitimately not exist -- returns null for any
  /// non-200 (204 "nothing to offer", 404, 5xx) instead of throwing the way
  /// fetchOne does. Same headers and token handling as every other call
  /// here. Deliberately NOT cached: it is for answers that only make sense
  /// fresh from the server (autofill), where a stale offline copy would be
  /// worse than none. Network failure / timeout still throws, so the caller
  /// decides what offline means for it.
  Future<Map<String, dynamic>?> fetchOneOptional(
    String pathSuffix, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (!isRealApi) return null;
    final uri = Uri.parse('$baseUrl$endpoint/$pathSuffix');
    final response = await _authorized(
      (headers) => _client.get(uri, headers: headers).timeout(timeout),
    );
    final decoded = await _updateToken(response);
    if (response.statusCode == 200 && decoded is Map<String, dynamic>) {
      return decoded;
    }
    return null;
  }

  /// GET a list under `endpoint/pathSuffix` (e.g. /tasks/:taskId/responses).
  /// Not cached: it is for lists that must be current, like which answer to edit.
  Future<List<Map<String, dynamic>>> fetchListAt(String pathSuffix) async {
    if (!isRealApi) return [];
    final uri = Uri.parse('$baseUrl$endpoint/$pathSuffix');
    final response = await _authorized(
      (headers) => _client.get(uri, headers: headers).timeout(const Duration(seconds: 10)),
    );
    final decoded = await _updateToken(response);
    if (response.statusCode == 200 && decoded is List) {
      return decoded.whereType<Map<String, dynamic>>().toList();
    }
    throw ServerRejection(response.statusCode, _errorOf(decoded) ?? 'Fetch list error');
  }

  /// Update Data (PUT) -- [pathSuffix] ต่อท้าย endpoint ถ้ามี (เช่น
  /// `$taskId/responses/$responseId` ใต้ /tasks) ไม่งั้นยิงที่ endpoint ตรงๆ
  Future<dynamic> putData(Map<String, dynamic> payload, {String? pathSuffix}) async {
    if (isRealApi) {
      final uri = Uri.parse('$baseUrl$endpoint${pathSuffix == null ? '' : '/$pathSuffix'}');
      try {
        final response = await _authorized(
          (headers) => _client.put(uri, headers: headers, body: jsonEncode(payload)),
        );
        final decoded = await _updateToken(response);

        if (response.statusCode == 200) {
          return decoded;
        } else {
          throw ServerRejection(
            response.statusCode,
            _errorOf(decoded) ?? "Update Error",
          );
        }
      } catch (e) {
        rethrow;
      }
    } else {
      await _simulateNetworkDelay();
      return payload;
    }
  }

  /// Change some fields (PATCH): only the fields in [payload] change.
  Future<dynamic> patchData(Map<String, dynamic> payload) async {
    if (!isRealApi) {
      await _simulateNetworkDelay();
      return payload;
    }
    final uri = Uri.parse('$baseUrl$endpoint');
    final response = await _authorized(
      (headers) => _client.patch(uri, headers: headers, body: jsonEncode(payload)),
    );
    final decoded = await _updateToken(response);
    if (response.statusCode == 200) return decoded;
    throw ServerRejection(response.statusCode, _errorOf(decoded) ?? 'Update Error');
  }

  /// Overwrite the local list under [storageKey] in one write -- for the
  /// offline queue, which removes individual items by rebuilding the list.
  Future<void> replaceLocal(List<Map<String, dynamic>> items) async {
    await _storage.write(key: storageKey, value: jsonEncode(items));
  }

  Future<void> deleteAll() async {
    await _storage.delete(key: storageKey);
  }

  Future<void> clearAll() async {
    await _storage.deleteAll();
  }

  /// ออกจากระบบ: ลืม token ในเครื่องทันที แล้วบอก backend ให้เพิกถอน refresh token
  /// (ทำให้ดีที่สุด -- ถ้าออฟไลน์ก็ออกจากระบบในเครื่องอยู่ดี)
  Future<void> logout() async {
    final String? refresh = await _storage.read(key: _refreshKey);
    await _storage.delete(key: _tokenKey);
    await _storage.delete(key: _refreshKey);
    if (refresh == null || refresh.isEmpty) return;
    try {
      final uri = Uri.parse('${apiBaseUrlFor(ApiGroup.auth)}${ApiEndpoints.authLogout}');
      await _client
          .post(
            uri,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'refresh_token': refresh}),
          )
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      // ออฟไลน์หรือ backend ไม่ตอบ: ออกจากระบบในเครื่องแล้ว refresh token จะหมดอายุเอง
    }
  }
}
