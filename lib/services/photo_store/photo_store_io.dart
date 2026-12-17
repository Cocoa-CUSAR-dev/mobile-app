// Phones (and desktop): each photo is two files in the app's own support
// folder, <id>.photo (the bytes) and <id>.name (the original file name).
// Nothing outside the app can see them, and uninstalling removes them.

import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'photo_store.dart';

PhotoStore createPhotoStore() => _FilePhotoStore();

class _FilePhotoStore implements PhotoStore {
  static const _uuid = Uuid();
  Directory? _dir;

  Future<Directory> _folder() async {
    final dir = _dir ??= Directory('${(await getApplicationSupportDirectory()).path}/task_photos');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  // Only ids this store made: a value from elsewhere must not reach a path.
  static bool _valid(String id) => RegExp(r'^[0-9a-f-]{36}$').hasMatch(id);

  @override
  Future<String> save(String name, Uint8List bytes) async {
    final dir = await _folder();
    final id = _uuid.v4();
    await File('${dir.path}/$id.photo').writeAsBytes(bytes, flush: true);
    await File('${dir.path}/$id.name').writeAsString(name, flush: true);
    return id;
  }

  @override
  Future<StoredPhoto?> read(String id) async {
    if (!_valid(id)) return null;
    final dir = await _folder();
    final photo = File('${dir.path}/$id.photo');
    if (!await photo.exists()) return null;
    final nameFile = File('${dir.path}/$id.name');
    return StoredPhoto(
      name: await nameFile.exists() ? await nameFile.readAsString() : 'photo',
      bytes: await photo.readAsBytes(),
      savedAt: await photo.lastModified(),
    );
  }

  @override
  Future<void> delete(String id) async {
    if (!_valid(id)) return;
    final dir = await _folder();
    for (final ext in ['photo', 'name']) {
      final file = File('${dir.path}/$id.$ext');
      if (await file.exists()) await file.delete();
    }
  }

  @override
  Future<Map<String, DateTime>> savedTimes() async {
    final dir = await _folder();
    final times = <String, DateTime>{};
    await for (final entry in dir.list()) {
      if (entry is File && entry.path.endsWith('.photo')) {
        final name = entry.uri.pathSegments.last;
        times[name.substring(0, name.length - '.photo'.length)] = await entry.lastModified();
      }
    }
    return times;
  }
}
