// lib/services/task_service.dart

import 'package:cocoa_supply/models/task_item_model.dart';
import 'package:cocoa_supply/config/api_endpoints.dart';
import 'package:cocoa_supply/services/service_provider.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

class TaskService {
  static const String _storageKey = 'tasks_data';
  static const String _endpoint = ApiEndpoints.tasks;

  TaskService({http.Client? client})
    : _provider = ServiceProvider<TaskItem>(
        storageKey: _storageKey,
        endpoint: _endpoint,
        isRealApi: true,
        client: client,
      );

  final ServiceProvider<TaskItem> _provider;

  /// ดึงข้อมูลงานทั้งหมดตามวันที่ระบุ
  Future<List<TaskItem>> getTasksByDate(DateTime date) async {
    String formattedDate = DateFormat('yyyy-MM-dd').format(date);
    return _provider.fetchData(
      TaskItem.fromJson,
      queryParams: {'date': formattedDate},
    );
  }

  /// ดึงข้อมูลคำตอบที่เคยส่งไปแล้ว (Response) ตาม taskId
  /// เพื่อนำมา Initialize ในหน้าฟอร์ม
  Future<Map<String, dynamic>?> getTaskResponse(String taskId) async {
    try {
      // เรียกเส้น GET /tasks/:taskId ใน Go ซึ่งจะคืนค่า answer ก้อนใหญ่กลับมา
      final response = await _provider.fetchOne(taskId);
      return response; 
    } catch (e) {
      print("No previous response found for task: $taskId");
      return null;
    }
  }

  /// อัปโหลดรูปของคำถามแบบรูป (IMAGE) ก่อนส่งคำตอบ (docs-and-plan#391)
  /// POST /tasks/:taskId/photos (multipart field "image") คืน fileId
  /// ซึ่งเป็นค่าที่ใส่ในคำตอบของคำถามนั้น
  Future<String> uploadPhoto(String taskId, {required List<int> bytes, required String filename}) async {
    final decoded = await _provider.uploadFile('$taskId/photos', field: 'image', bytes: bytes, filename: filename);
    final Object? fileId = decoded is Map ? (decoded['file_id'] ?? decoded['fileId']) : null;
    // The server took the file but named no id. Not "no signal": retrying
    // would upload the same photo again on every sync, so the answer goes
    // back to the farmer instead (docs-and-plan#394).
    if (fileId == null) {
      throw ServerRejection(422, 'อัปโหลดรูปไม่สำเร็จ', decoded is Map<String, dynamic> ? decoded : null);
    }
    return fileId.toString();
  }

  /// ส่งงานใหม่ (POST /tasks/:taskId/responses) -- task id อยู่ใน URL, body มีแค่ answer
  Future<void> submitTask(String taskId, Map<String, dynamic> answer) async {
    await _provider.postData({'answer': answer}, pathSuffix: '$taskId/responses');
  }

  /// แก้ไขคำตอบล่าสุดของงานนี้ (PUT /tasks/:taskId/responses/:responseId)
  ///
  /// backend แก้ทีละคำตอบตาม id ส่วนแอปแก้ "คำตอบล่าสุด" จึงต้องถามก่อนว่าคำตอบ
  /// ล่าสุดของงานนี้คืออันไหน (GET /tasks/:taskId/responses เรียงใหม่สุดก่อน)
  Future<void> updateTask(String taskId, Map<String, dynamic> answer) async {
    final responses = await _provider.fetchListAt('$taskId/responses');
    final Object? responseId = responses.isEmpty ? null : responses.first['response_id'];
    if (responseId == null) {
      throw ServerRejection(404, 'ไม่พบคำตอบเดิมของงานนี้ให้แก้ไข');
    }
    await _provider.putData({'answer': answer}, pathSuffix: '$taskId/responses/$responseId');
  }
}