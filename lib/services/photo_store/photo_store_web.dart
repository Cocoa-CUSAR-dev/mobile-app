// Web build: there is no file system, so photos go to IndexedDB (database
// "cocoa_task_photos", object store "photos", keyed by id). localStorage
// would be far too small for a few photos.

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:uuid/uuid.dart';
import 'package:web/web.dart' as web;

import 'photo_store.dart';

PhotoStore createPhotoStore() => _IndexedDbPhotoStore();

class _IndexedDbPhotoStore implements PhotoStore {
  static const _uuid = Uuid();
  static const _dbName = 'cocoa_task_photos';
  static const _storeName = 'photos';
  Future<web.IDBDatabase>? _db;

  Future<web.IDBDatabase> _open() => _db ??= () {
        final done = Completer<web.IDBDatabase>();
        final request = web.window.indexedDB.open(_dbName, 1);
        request.onupgradeneeded = ((web.Event _) {
          (request.result as web.IDBDatabase).createObjectStore(_storeName);
        }).toJS;
        request.onsuccess = ((web.Event _) {
          done.complete(request.result as web.IDBDatabase);
        }).toJS;
        request.onerror = ((web.Event _) {
          done.completeError(StateError('IndexedDB open failed: ${request.error?.message}'));
        }).toJS;
        return done.future;
      }();

  Future<JSAny?> _run(String mode, web.IDBRequest Function(web.IDBObjectStore) op) async {
    final db = await _open();
    final store = db.transaction(_storeName.toJS, mode).objectStore(_storeName);
    final request = op(store);
    final done = Completer<JSAny?>();
    request.onsuccess = ((web.Event _) => done.complete(request.result)).toJS;
    request.onerror = ((web.Event _) {
      done.completeError(StateError('IndexedDB request failed: ${request.error?.message}'));
    }).toJS;
    return done.future;
  }

  @override
  Future<String> save(String name, Uint8List bytes) async {
    final now = DateTime.now();
    // The save time leads the id, so savedTimes() needs only the keys and
    // never reads photos of a few MB each.
    final id = webPhotoId(now, _uuid.v4());
    final value = {
      'name': name,
      'savedAt': now.millisecondsSinceEpoch,
    }.jsify() as JSObject;
    value.setProperty('bytes'.toJS, bytes.toJS);
    await _run('readwrite', (store) => store.put(value, id.toJS));
    return id;
  }

  @override
  Future<StoredPhoto?> read(String id) async {
    final result = await _run('readonly', (store) => store.get(id.toJS));
    if (result == null || result.isUndefinedOrNull) return null;
    final value = result as JSObject;
    final bytes = (value.getProperty('bytes'.toJS) as JSUint8Array).toDart;
    return StoredPhoto(
      name: (value.getProperty('name'.toJS) as JSString?)?.toDart ?? 'photo',
      bytes: bytes,
      savedAt: DateTime.fromMillisecondsSinceEpoch(
        (value.getProperty('savedAt'.toJS) as JSNumber).toDartInt,
      ),
    );
  }

  @override
  Future<void> delete(String id) async {
    await _run('readwrite', (store) => store.delete(id.toJS));
  }

  @override
  Future<Map<String, DateTime>> savedTimes() async {
    final keys = (await _run('readonly', (store) => store.getAllKeys()) as JSArray<JSAny?>).toDart;
    final times = <String, DateTime>{};
    for (final key in keys) {
      final id = (key as JSString).toDart;
      final savedAt = webPhotoSavedAt(id) ?? (await read(id))?.savedAt;
      if (savedAt != null) times[id] = savedAt;
    }
    return times;
  }
}
