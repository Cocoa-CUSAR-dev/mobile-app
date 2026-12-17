// lib/bloc/task/task_bloc.dart
import 'package:cocoa_supply/config/api_endpoints.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:cocoa_supply/bloc/task/task_event.dart';
import 'package:cocoa_supply/bloc/task/task_state.dart';
import 'package:cocoa_supply/services/task_service.dart';
import 'package:cocoa_supply/services/service_provider.dart';
import 'package:cocoa_supply/services/flow.dart';
import 'package:cocoa_supply/services/photo_store/photo_store.dart';
import 'package:uuid/uuid.dart';

/// A queued answer points at a photo that is no longer on this device.
class MissingLocalPhoto implements Exception {
  final String field;
  const MissingLocalPhoto(this.field);

  @override
  String toString() => 'ไม่พบรูปที่เลือกไว้ในเครื่อง กรุณาเลือกรูปใหม่';
}

class TaskBloc extends Bloc<TaskEvent, TaskState> {
  final TaskService _taskService;
  TaskService get taskService => _taskService;

  // Photos picked for answers, kept on the device until they are uploaded
  // (docs-and-plan#394). The form page saves a picked photo here and puts a
  // `local-photo:<id>` placeholder in the answer; this bloc uploads it just
  // before the answer is sent.
  final PhotoStore _photos;
  PhotoStore get photoStore => _photos;

  // An unreferenced photo younger than this may belong to a form that is
  // being saved right now, so pruning leaves it.
  static const _photoGrace = Duration(hours: 1);

  // คิวในเครื่อง (ผ่าน ServiceProvider -- secure storage หลัง APP-2)
  final ServiceProvider<Map<String, dynamic>> _queueService = ServiceProvider(
    storageKey: 'pending_task_queue',
    endpoint: ApiEndpoints.tasks,
    isRealApi: false,
  );

  static const _uuid = Uuid();

  bool _isMultipleSubmit(String taskId) => state.tasks.any(
    (task) => task.taskId == taskId && task.isMultipleSubmit,
  );

  /// มีอะไรของงานนี้ค้างอยู่ในคิวในเครื่องไหม -- ร่าง หรือแถวที่ส่งแล้วรอ sync
  ///
  /// ใช้ตัดสินข้อเสนอ "ใช้ข้อมูลเดิม" (US2-5) ก่อนยิง network ใดๆ: ร่างต้องชนะเสมอ
  /// และแถวที่รอ sync แปลว่างานนี้มีคำตอบแล้ว (single-submit = โหมดแก้ไข,
  /// multi-submit = ไม่ใช่แถวแรก) ทั้งสองกรณีไม่เสนอ -- คิวเป็นของ TaskBloc
  /// จึงถามผ่านที่นี่แทนการให้ bloc อื่นเปิดอ่าน storage เอง
  Future<bool> hasQueuedItemFor(String taskId) async {
    final queue = await _queueService.fetchData((json) => json);
    return queue.any((item) => item['task_id'] == taskId);
  }

  /// Uploads each local photo in [answer] and puts the returned fileId in
  /// its place, in [answer] itself -- so whatever was uploaded before a
  /// failure is kept as a fileId and not uploaded twice. Returns the store
  /// ids that were uploaded, to delete once [answer] is safely kept.
  Future<List<String>> _uploadLocalPhotos(String taskId, Map<String, dynamic> answer) async {
    final uploaded = <String>[];
    for (final field in answer.keys.toList()) {
      final id = localPhotoId(answer[field]);
      if (id == null) continue;
      final photo = await _photos.read(id);
      if (photo == null) throw MissingLocalPhoto(field);
      answer[field] = await _taskService.uploadPhoto(taskId, bytes: photo.bytes, filename: photo.name);
      uploaded.add(id);
    }
    return uploaded;
  }

  Future<void> _forgetPhotos(Iterable<String> ids) async {
    for (final id in ids) {
      try {
        await _photos.delete(id);
      } catch (_) {}
    }
  }

  /// Deletes kept photos no queued answer refers to any more -- a replaced
  /// draft's photo, a form left without saving. Never fails the caller.
  Future<void> _pruneLocalPhotos(List<Map<String, dynamic>> queue) async {
    try {
      final referenced = {for (final item in queue) ...localPhotoIdsIn(item['answer'])};
      final cutoff = DateTime.now().subtract(_photoGrace);
      final saved = await _photos.savedTimes();
      await _forgetPhotos([
        for (final entry in saved.entries)
          if (!referenced.contains(entry.key) && entry.value.isBefore(cutoff)) entry.key,
      ]);
    } catch (_) {}
  }

  TaskBloc({TaskService? taskService, PhotoStore? photoStore})
    : _taskService = taskService ?? TaskService(),
      _photos = photoStore ?? PhotoStore(),
      super(TaskState()) {
    // 1. Sync รายการงาน
    on<SyncTasksWithQueue>((event, emit) async {
      emit(state.copyWith(isLoading: true));
      try {
        final remoteTasks = await _taskService.getTasksByDate(
          event.selectedDate,
        );

        final List<Map<String, dynamic>> pendingQueue = await _queueService
            .fetchData((json) => json);

        final updatedTasks = remoteTasks.map((task) {
          final draft = pendingQueue.firstWhere(
            (item) => item['task_id'] == task.taskId,
            orElse: () => {},
          );
          // หากในเครื่องมี Draft/Pending แต่ใน Server ยังไม่เสร็จ ให้แสดงข้อมูลในเครื่อง
          if (draft.isNotEmpty &&
              (task.status == 'NOT_STARTED' || task.status == 'IN_PROGRESS')) {
            return task.copyWithPending(draft['answer']);
          }
          return task;
        }).toList();
        emit(state.copyWith(tasks: updatedTasks, isLoading: false));
      } catch (e) {
        print(e);
        emit(state.copyWith(isLoading: false));
      }
    });

    // 2. ดึงรายละเอียดคำตอบรายชิ้น
    on<GetTaskResponseDetails>((event, emit) async {
      emit(state.copyWith(isLoadingDetails: true, currentTaskResponse: null));
      try {
        // เช็กในคิวก่อน (ข้อมูลสดกว่า)
        final List<Map<String, dynamic>> pendingQueue = await _queueService
            .fetchData((json) => json);
        // The draft is the row being worked on, so it always wins. Other
        // queued rows are finished submissions waiting to sync: for a
        // single-submit task that row IS the answer being edited, but for a
        // multi-submit task it's a previous row, not this one.
        var draft = pendingQueue.firstWhere(
          (item) => item['task_id'] == event.taskId && item['is_draft'] == true,
          orElse: () => {},
        );
        if (draft.isEmpty && event.onlyFields == null) {
          draft = pendingQueue.firstWhere(
            (item) => item['task_id'] == event.taskId,
            orElse: () => {},
          );
        }

        if (draft.isNotEmpty) {
          emit(
            state.copyWith(
              currentTaskResponse: draft['answer'],
              isLoadingDetails: false,
            ),
          );
        } else {
          // ถ้าไม่มีในคิว ค่อยไปถาม API
          final response = await _taskService.getTaskResponse(event.taskId);
          final onlyFields = event.onlyFields;
          emit(
            state.copyWith(
              currentTaskResponse: response == null || onlyFields == null
                  ? response
                  : {
                      for (final key in onlyFields)
                        if (response[key] != null) key: response[key],
                    },
              isLoadingDetails: false,
            ),
          );
        }
      } catch (e) {
        emit(state.copyWith(isLoadingDetails: false));
      }
    });

    // 3. บันทึกงาน
    //
    // Every queue item gets its own queue_id. The queue used to be matched
    // on task_id alone, which is fine while a task has one answer, but a
    // multi-submit form (several grades for one harvest, several activities
    // on one plot) legitimately queues several rows for the same task
    // while offline -- those must all survive and all be sent.
    on<SubmitTaskAction>((event, emit) async {
      // A copy: uploading a photo swaps its placeholder for the fileId in
      // place, and that is what gets queued if the send then fails.
      final answer = Map<String, dynamic>.from(event.payload);
      var uploadedPhotos = <String>[];
      final queueItem = {
        'queue_id': _uuid.v4(),
        'task_id': event.taskId,
        'handler': event.handler,
        'answer': answer,
        'is_edit': event.isEdit,
        'is_draft': event.isDraft,
        'is_multiple_submit': _isMultipleSubmit(event.taskId),
        'status': event.isDraft
            ? 'DRAFT'
            : 'PENDING', // เก็บสถานะไว้เช็คตอน Trigger
        'timestamp': DateTime.now().toIso8601String(),
        // System log: the attempt this answer belongs to. Sent again with the
        // answer when it is resent, so the backend closes that attempt.
        if (UserFlow.current?.isOpen == true) 'flow_id': UserFlow.current!.id,
      };

      // A task has at most one draft -- the row being worked on right now.
      // Saving again replaces it (it used to append, and firstWhere then
      // kept showing the OLDEST copy), and submitting finalises it. Queued
      // PENDING rows are never touched here.
      Future<List<Map<String, dynamic>>> queueWithoutDraft() async {
        final queue = await _queueService.fetchData((json) => json);
        return queue
            .where(
              (item) =>
                  !(item['task_id'] == event.taskId && item['is_draft'] == true),
            )
            .toList();
      }

      void report(SubmitResult result) {
        final completer = event.result;
        if (completer != null && !completer.isCompleted) completer.complete(result);
      }

      // ถ้าเป็น draft เอาเข้่าคิวเพื่อรอแก้พอ ยังไม่ส่ง
      if (event.isDraft) {
        try {
          await _queueService.replaceLocal([
            ...await queueWithoutDraft(),
            queueItem,
          ]);
          report(const SubmitResult(SubmitOutcome.draftSaved));
        } catch (e) {
          report(const SubmitResult(SubmitOutcome.failed));
        }
        return;
      }

      // พยายามส่งขึ้น Server ทันที (Optimistic Update)
      //
      // The send and the queue bookkeeping are kept apart on purpose. They
      // used to share one try/catch, so if the send SUCCEEDED but the
      // follow-up queue write threw, the catch queued the row as PENDING and
      // it would later be sent a second time.
      var sent = false;
      String? serverError;
      var rejected = false;
      try {
        // Photos first: the answer carries their fileIds (docs-and-plan#394).
        uploadedPhotos = await _uploadLocalPhotos(event.taskId, answer);
        // ถ้าเป็นงานที่มีอยู่แล้ว และจะ edit
        if (event.isEdit) {
          await _taskService.updateTask(event.taskId, answer);
          // ถ้าเป็นงานยังไม่เคยมีจะ submit
        } else {
          await _taskService.submitTask(event.taskId, answer);
        }
        sent = true;
      } catch (e) {
        print("Submit failed: $e");
        // The picked photo is gone from the device: sending again can't
        // help, so it goes back to the farmer as a draft to pick it again.
        if (e is MissingLocalPhoto) {
          answer[e.field] = null;
          serverError = e.toString();
          rejected = true;
        }
        // ServiceProvider throws ServerRejection when the server answered
        // with an error; anything else is the network itself (or a body that
        // wasn't JSON, thrown as a String).
        if (e is ServerRejection) {
          serverError = e.message;
          rejected = e.isPermanent;
        } else if (e is String) {
          serverError = e;
        }
      }

      if (sent) {
        report(const SubmitResult(SubmitOutcome.sent));
        await _forgetPhotos(uploadedPhotos);
        // Clearing this task's draft is housekeeping -- the answer is already
        // saved, so a failure here must not turn into a resend.
        try {
          await _queueService.replaceLocal(await queueWithoutDraft());
        } catch (_) {}
        return;
      }

      // The server rejected the answer itself (docs-and-plan#223). Queueing
      // it as PENDING used to tell the farmer "saved, will sync later" while
      // TriggerPendingQueueSync resent it and it was rejected every time, so
      // the record never landed. It becomes this task's draft instead: the
      // farmer sees why it failed, and reopening the task brings their
      // answers back to fix and send again.
      if (rejected) {
        try {
          await _queueService.replaceLocal([
            ...await queueWithoutDraft(),
            {...queueItem, 'is_draft': true, 'status': 'DRAFT'},
          ]);
          // Uploaded before the rejection: the draft holds their fileIds.
          await _forgetPhotos(uploadedPhotos);
        } catch (_) {}
        report(SubmitResult(SubmitOutcome.rejected, serverError: serverError));
        return;
      }

      // เอายัดเข้า queue รอ -- appended, never replacing another row
      try {
        await _queueService.replaceLocal([
          ...await queueWithoutDraft(),
          queueItem,
        ]);
        await _forgetPhotos(uploadedPhotos);
        // Finished, but waiting for signal: not "lost" on the live page.
        UserFlow.current?.error('saved_offline');
        report(SubmitResult(SubmitOutcome.savedOffline, serverError: serverError));
      } catch (_) {
        report(SubmitResult(SubmitOutcome.failed, serverError: serverError));
      }
    });
    // 4. Trigger Pending Queue เข้า database
    on<TriggerPendingQueueSync>((event, emit) async {
      final List<Map<String, dynamic>> pendingQueue = await _queueService
          .fetchData((json) => json);
      // Everything not successfully sent stays: drafts, conflicts, AND rows
      // whose send failed. Failed rows used to be dropped by the
      // deleteAll() below, losing the farmer's only copy on a flaky network.
      final List<Map<String, dynamic>> remaining = [];
      // APP-5: items that turned out to already have a server-side answer
      // by the time this device tried to send them -- held back instead of
      // blindly overwritten (see TaskState.pendingConflicts).
      final List<Map<String, dynamic>> conflicts = [];
      // Local photos now uploaded: deleted once the queue is written.
      final List<String> uploadedPhotos = [];
      emit(state.copyWith(isLoading: true));
      for (final item in pendingQueue) {
        // Items queued before queue_id existed get one now.
        item['queue_id'] ??= _uuid.v4();
        try {
          final String taskId = item['task_id'];
          final Map<String, dynamic> payload = Map<String, dynamic>.from(item['answer'] as Map);
          item['answer'] = payload;
          final bool isDraft = item['is_draft'] == true;
          final bool isEdit = item['is_edit'] == true;

          if (isDraft) {
            remaining.add(item);
            continue; //เป็นดราฟ ข้ามไปก่อน
          }

          final String? flowId = item['flow_id'] as String?;
          if (isEdit) {
            uploadedPhotos.addAll(await _uploadLocalPhotos(taskId, payload));
            // ถ้าเป็น Draft ให้ใช้ Update API
            await UserFlow.sendingFor(flowId, () => _taskService.updateTask(taskId, payload));
          } else {
            // APP-5: this device queued a fresh submission (not an edit)
            // while offline. If the server now already has an answer for
            // this task, someone/something else submitted it in the
            // meantime -- submitting on top would silently clobber that,
            // so check first instead of firing blind.
            //
            // Not for multi-submit forms: an existing answer there is
            // expected (often this device's own previous row from this
            // very loop), and a new row is added beside it, not over it.
            final bool isMultipleSubmit =
                item['is_multiple_submit'] == true || _isMultipleSubmit(taskId);
            if (!isMultipleSubmit) {
              final existing = await _taskService.getTaskResponse(taskId);
              if (existing != null) {
                conflicts.add(item);
                remaining.add(item);
                continue;
              }
            }
            // Photos only now: a conflicting row above never uploads them.
            uploadedPhotos.addAll(await _uploadLocalPhotos(taskId, payload));
            await UserFlow.sendingFor(flowId, () => _taskService.submitTask(taskId, payload));
          }
        } catch (e) {
          print("Failed to sync task ${item['task_id']}: $e");
          // The photo is gone from the device: no retry can send it, so the
          // farmer gets the row back as a draft to pick a photo again.
          final missingPhoto = e is MissingLocalPhoto;
          // A row the server rejects (docs-and-plan#223) would be rejected
          // again on every sync, forever. Turn it into the task's draft so
          // the farmer can open it, fix it and send it -- unless the task
          // already has a draft, since a task keeps at most one.
          final hasDraft = pendingQueue.any(
            (other) => other['task_id'] == item['task_id'] && other['is_draft'] == true,
          );
          if ((missingPhoto || (e is ServerRejection && e.isPermanent)) && !hasDraft) {
            item['is_draft'] = true;
            item['status'] = 'DRAFT';
            // Cleared only in a draft, where the farmer picks the photo
            // again. A row that stays PENDING keeps its placeholder, so a
            // later sync fails the same way instead of sending the answer
            // without its photo.
            if (e is MissingLocalPhoto) (item['answer'] as Map)[e.field] = null;
          }
          remaining.add(item);
          continue;
        }
      }

      await _queueService.replaceLocal(remaining);
      await _forgetPhotos(uploadedPhotos);
      await _pruneLocalPhotos(remaining);
      emit(state.copyWith(pendingConflicts: conflicts));
      // เมื่อทำครบทุกตัว ให้ Sync ข้อมูลจาก Server อีกครั้งเพื่อให้ UI เป็นปัจจุบัน
      add(SyncTasksWithQueue(event.selectedDate));
    });
  }
}
