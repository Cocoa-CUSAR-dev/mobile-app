// docs-and-plan#394: a task answer with a photo is kept on the phone when
// there is no signal, like every other answer, and the photo is uploaded
// when the queue is sent.
//
// The form page keeps a picked photo in the PhotoStore and puts a
// `local-photo:<id>` placeholder in the answer; TaskBloc uploads the photo
// (POST /tasks/:id/photos) and swaps the placeholder for its fileId just
// before sending. The queue itself is flutter_secure_storage, as in
// task_bloc_test.dart.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cocoa_supply/bloc/task/task_bloc.dart';
import 'package:cocoa_supply/bloc/task/task_event.dart';
import 'package:cocoa_supply/services/photo_store/photo_store.dart';
import 'package:cocoa_supply/services/task_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/test_helpers.dart';

const _secureStorage = FlutterSecureStorage();
final _jpeg = Uint8List.fromList([0xff, 0xd8, 0xff, 0, 1, 2]);

Future<List<dynamic>> _queue() async {
  final stored = await _secureStorage.read(key: 'pending_task_queue');
  return stored == null ? [] : jsonDecode(stored) as List;
}

/// A backend that records every request. [photo] answers the upload,
/// [answer] answers the responses POST/PUT; GETs answer "nothing there".
http.Client _backend(
  List<http.BaseRequest> seen, {
  FutureOr<http.Response> Function()? photo,
  FutureOr<http.Response> Function()? answer,
}) =>
    MockClient((request) async {
      seen.add(request);
      if (request.url.path.endsWith('/photos')) {
        return photo != null ? await photo() : jsonResponse({'file_id': 'f-1', 'image_url': 'https://r2/x'}, 201);
      }
      if (request.method == 'GET') {
        return request.url.path.endsWith('/tasks') ? jsonResponse([], 200) : jsonResponse({}, 404);
      }
      return answer != null ? await answer() : jsonResponse({}, 201);
    });

Future<SubmitResult> _submit(TaskBloc bloc, Map<String, dynamic> answer, {bool isDraft = false}) {
  final result = Completer<SubmitResult>();
  bloc.add(SubmitTaskAction('t1', 'farm_activity', answer, isDraft: isDraft, result: result));
  return result.future.timeout(const Duration(seconds: 5));
}

Map<String, dynamic> _sentAnswer(List<http.BaseRequest> seen) {
  final post = seen.whereType<http.Request>().lastWhere((r) => r.url.path.endsWith('/responses'));
  return (jsonDecode(post.body) as Map)['answer'] as Map<String, dynamic>;
}

Future<void> _sync(TaskBloc bloc) async {
  bloc.add(TriggerPendingQueueSync(DateTime(2026, 12, 17)));
  await Future<void>.delayed(const Duration(milliseconds: 2500));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MemoryPhotoStore photos;
  late String photoRef;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    photos = MemoryPhotoStore();
    photoRef = localPhotoRef(await photos.save('leaf.jpg', _jpeg));
  });

  test('with signal: the photo is uploaded first, the answer carries its fileId, the local copy goes', () async {
    final seen = <http.BaseRequest>[];
    final bloc = TaskBloc(taskService: TaskService(client: _backend(seen)), photoStore: photos);

    final result = await _submit(bloc, {'description': 'ใส่ปุ๋ย', 'upload': photoRef});

    expect(result.outcome, SubmitOutcome.sent);
    final paths = seen.map((r) => '${r.method} ${r.url.path}').toList();
    expect(paths.indexWhere((p) => p.endsWith('/tasks/t1/photos')),
        lessThan(paths.indexWhere((p) => p.endsWith('/tasks/t1/responses'))));
    expect(_sentAnswer(seen), {'description': 'ใส่ปุ๋ย', 'upload': 'f-1'});
    expect(photos.photos, isEmpty);
  });

  test('no signal: kept on the phone with its photo, then sent when the signal is back', () async {
    final offline = TaskBloc(
      taskService: TaskService(client: MockClient((_) async => throw http.ClientException('offline'))),
      photoStore: photos,
    );

    final result = await _submit(offline, {'upload': photoRef});

    expect(result.outcome, SubmitOutcome.savedOffline);
    final queued = await _queue();
    expect(queued.single['status'], 'PENDING');
    expect(queued.single['answer'], {'upload': photoRef});
    expect(photos.photos, hasLength(1)); // still on the phone

    // Back online.
    final seen = <http.BaseRequest>[];
    final online = TaskBloc(taskService: TaskService(client: _backend(seen)), photoStore: photos);
    await _sync(online);

    expect(seen.where((r) => r.url.path.endsWith('/photos')), hasLength(1));
    expect(_sentAnswer(seen), {'upload': 'f-1'});
    expect(await _queue(), isEmpty);
    expect(photos.photos, isEmpty);
  });

  test('a sync that uploads the photo but then loses the signal keeps the fileId, not a second upload', () async {
    FlutterSecureStorage.setMockInitialValues({
      'pending_task_queue': jsonEncode([
        {'task_id': 't1', 'answer': {'upload': photoRef}, 'is_draft': false, 'is_edit': false, 'status': 'PENDING'},
      ]),
    });
    final seen = <http.BaseRequest>[];
    final bloc = TaskBloc(
      taskService: TaskService(
        client: _backend(seen, answer: () => throw http.ClientException('signal lost')),
      ),
      photoStore: photos,
    );

    await _sync(bloc);

    final queued = await _queue();
    expect(queued.single['status'], 'PENDING');
    expect(queued.single['answer'], {'upload': 'f-1'});
    expect(photos.photos, isEmpty); // uploaded, so the local copy isn't needed
  });

  test('the server refuses the photo: rejected with its reason, kept as a draft with the photo', () async {
    final seen = <http.BaseRequest>[];
    final bloc = TaskBloc(
      taskService: TaskService(
        client: _backend(seen, photo: () => jsonResponse({
              'detail': 'Invalid input',
              'fields': {'image': 'รองรับเฉพาะไฟล์ JPG, PNG หรือ WEBP'},
            }, 422)),
      ),
      photoStore: photos,
    );

    final result = await _submit(bloc, {'upload': photoRef});

    expect(result.outcome, SubmitOutcome.rejected);
    expect(result.serverError, 'รองรับเฉพาะไฟล์ JPG, PNG หรือ WEBP');
    expect(seen.where((r) => r.url.path.endsWith('/responses')), isEmpty);
    final queued = await _queue();
    expect(queued.single['status'], 'DRAFT');
    expect(queued.single['answer'], {'upload': photoRef});
    expect(photos.photos, hasLength(1));
  });

  test('a queued photo that is gone from the phone: the row comes back as a draft to pick it again', () async {
    FlutterSecureStorage.setMockInitialValues({
      'pending_task_queue': jsonEncode([
        {
          'task_id': 't1',
          'answer': {'description': 'x', 'upload': localPhotoRef('missing')},
          'is_draft': false,
          'is_edit': false,
          'status': 'PENDING',
        },
      ]),
    });
    final seen = <http.BaseRequest>[];
    final bloc = TaskBloc(taskService: TaskService(client: _backend(seen)), photoStore: photos);

    await _sync(bloc);

    expect(seen.where((r) => r.url.path.endsWith('/responses')), isEmpty);
    final queued = await _queue();
    expect(queued.single['status'], 'DRAFT');
    expect(queued.single['answer'], {'description': 'x', 'upload': null});
  });

  test('a draft keeps the photo placeholder and the photo, and nothing is uploaded', () async {
    final seen = <http.BaseRequest>[];
    final bloc = TaskBloc(taskService: TaskService(client: _backend(seen)), photoStore: photos);

    final result = await _submit(bloc, {'upload': photoRef}, isDraft: true);

    expect(result.outcome, SubmitOutcome.draftSaved);
    expect((await _queue()).single['answer'], {'upload': photoRef});
    expect(seen, isEmpty);
    expect(photos.photos, hasLength(1));
  });

  test('a sync deletes old photos nothing refers to, keeps the rest', () async {
    final stale = await photos.save('old.jpg', _jpeg);
    final fresh = await photos.save('new.jpg', _jpeg);
    final old = DateTime.now().subtract(const Duration(days: 2));
    photos.photos[stale] = StoredPhoto(name: 'old.jpg', bytes: _jpeg, savedAt: old);
    final draftPhoto = localPhotoId(photoRef)!;
    photos.photos[draftPhoto] = StoredPhoto(name: 'leaf.jpg', bytes: _jpeg, savedAt: old);
    FlutterSecureStorage.setMockInitialValues({
      'pending_task_queue': jsonEncode([
        {'task_id': 't1', 'answer': {'upload': photoRef}, 'is_draft': true, 'status': 'DRAFT'},
      ]),
    });
    final bloc = TaskBloc(taskService: TaskService(client: _backend([])), photoStore: photos);

    await _sync(bloc);

    expect(photos.photos.keys, unorderedEquals([draftPhoto, fresh]));
  });

  test('a photo gone from the phone while the task already has a draft: not sent without it', () async {
    FlutterSecureStorage.setMockInitialValues({
      'pending_task_queue': jsonEncode([
        {'task_id': 't1', 'answer': {'description': 'draft'}, 'is_draft': true, 'status': 'DRAFT'},
        {
          'task_id': 't1',
          'answer': {'description': 'x', 'upload': localPhotoRef('missing')},
          'is_draft': false,
          'is_edit': false,
          'is_multiple_submit': true,
          'status': 'PENDING',
        },
      ]),
    });
    final seen = <http.BaseRequest>[];
    final bloc = TaskBloc(taskService: TaskService(client: _backend(seen)), photoStore: photos);

    await _sync(bloc);
    await _sync(bloc);

    expect(seen.where((r) => r.url.path.endsWith('/responses')), isEmpty);
    final queued = await _queue();
    expect(queued, hasLength(2));
    expect(queued.last['status'], 'PENDING');
    expect(queued.last['answer'], {'description': 'x', 'upload': localPhotoRef('missing')});
  });

  test('an upload answered without a file id is refused, not retried as "no signal"', () async {
    final seen = <http.BaseRequest>[];
    final bloc = TaskBloc(
      taskService: TaskService(client: _backend(seen, photo: () => jsonResponse({}, 201))),
      photoStore: photos,
    );

    final result = await _submit(bloc, {'upload': photoRef});

    expect(result.outcome, SubmitOutcome.rejected);
    expect((await _queue()).single['status'], 'DRAFT');
  });

  test('a web photo id carries its save time; a bare uuid does not', () {
    final at = DateTime.fromMillisecondsSinceEpoch(1797000000000);
    expect(webPhotoSavedAt(webPhotoId(at, '1b4e28ba-2fa1-11d2-883f-0016d3cca427')), at);
    expect(webPhotoSavedAt('12345678-2fa1-11d2-883f-0016d3cca427'), isNull);
    expect(webPhotoSavedAt('mem-0'), isNull);
  });
}
