// Photos picked for a task answer, kept on the phone until they are sent
// (docs-and-plan#394).
//
// A task answer's photo question holds the id of a photo the backend
// already has (POST /tasks/:id/photos). Uploading needs signal, so a picked
// photo is first saved here and the answer holds a placeholder,
// `local-photo:<id>`, instead. TaskBloc swaps the placeholder for the
// uploaded photo's fileId just before the answer is sent -- right away when
// there is signal, or later from the offline queue -- and deletes the local
// copy once it is uploaded. A draft keeps the placeholder, so reopening it
// brings the photo back.
//
// The photos live outside the queue on purpose: the queue is in
// flutter_secure_storage (keystore/keychain), which is meant for small
// values, not files of a few MB.

import 'dart:typed_data';

import 'photo_store_stub.dart'
    if (dart.library.io) 'photo_store_io.dart'
    if (dart.library.js_interop) 'photo_store_web.dart';

const String localPhotoPrefix = 'local-photo:';

/// The answer value for a photo saved in this store.
String localPhotoRef(String id) => '$localPhotoPrefix$id';

/// The store id in an answer value, or null if it isn't a local photo.
String? localPhotoId(Object? value) =>
    value is String && value.startsWith(localPhotoPrefix)
        ? value.substring(localPhotoPrefix.length)
        : null;

/// Every local photo an answer refers to.
Set<String> localPhotoIdsIn(Object? answer) => {
      if (answer is Map)
        for (final value in answer.values)
          if (localPhotoId(value) case final id?) id,
    };

/// A web store id: the save time in milliseconds, then a uuid.
String webPhotoId(DateTime savedAt, String uuid) => '${savedAt.millisecondsSinceEpoch}-$uuid';

/// The save time a web store id starts with, or null for an id without one.
/// A bare uuid's first group is 8 characters, the time is 13 digits.
DateTime? webPhotoSavedAt(String id) {
  final dash = id.indexOf('-');
  final millis = dash >= 12 ? int.tryParse(id.substring(0, dash)) : null;
  return millis == null ? null : DateTime.fromMillisecondsSinceEpoch(millis);
}

class StoredPhoto {
  final String name;
  final Uint8List bytes;
  final DateTime savedAt;

  const StoredPhoto({required this.name, required this.bytes, required this.savedAt});
}

abstract class PhotoStore {
  /// The store for this platform: files in the app's own folder on a phone,
  /// IndexedDB in the web build.
  factory PhotoStore() => createPhotoStore();

  /// Keeps the photo and returns its id.
  Future<String> save(String name, Uint8List bytes);

  /// The photo, or null if it is gone.
  Future<StoredPhoto?> read(String id);

  Future<void> delete(String id);

  /// When each kept photo was saved, by id.
  Future<Map<String, DateTime>> savedTimes();
}

/// Keeps photos in memory: for tests, and the fallback where neither a file
/// system nor IndexedDB is available.
class MemoryPhotoStore implements PhotoStore {
  final Map<String, StoredPhoto> photos = {};
  int _next = 0;

  @override
  Future<String> save(String name, Uint8List bytes) async {
    final id = 'mem-${_next++}';
    photos[id] = StoredPhoto(name: name, bytes: bytes, savedAt: DateTime.now());
    return id;
  }

  @override
  Future<StoredPhoto?> read(String id) async => photos[id];

  @override
  Future<void> delete(String id) async => photos.remove(id);

  @override
  Future<Map<String, DateTime>> savedTimes() async =>
      {for (final e in photos.entries) e.key: e.value.savedAt};
}
