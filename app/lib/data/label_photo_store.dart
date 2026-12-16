import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import 'database.dart';

File labelPhotoFile(Directory folder, LabelPhoto photo) => File(p.join(folder.path, photo.fileName));

extension LabelPhotoStore on AloftDatabase {
  /// Copies each of [sources] into the private photos [folder] and keeps it with the vial.
  /// The sources are left alone.
  Future<void> addLabelPhotos(Directory folder, String supplyId, List<File> sources, {DateTime? now}) async {
    if (sources.isEmpty) return;
    await folder.create(recursive: true);
    final when = now ?? DateTime.now();
    for (final source in sources) {
      final id = newId();
      final extension = p.extension(source.path).toLowerCase();
      final fileName = '$id${RegExp(r'^\.[a-z0-9]{1,5}$').hasMatch(extension) ? extension : '.jpg'}';
      final copy = await source.copy(p.join(folder.path, fileName));
      try {
        await into(labelPhotos)
            .insert(LabelPhotosCompanion.insert(id: Value(id), supplyId: supplyId, takenAt: when, fileName: fileName));
      } catch (_) {
        // Don't leave a photo on the phone that the app has no record of.
        if (await copy.exists()) await copy.delete();
        rethrow;
      }
    }
  }

  /// The vial in use for [medicationId], to keep label photos with right after setup.
  Future<Supply?> activeSupplyOf(String medicationId) =>
      (select(supplies)
            ..where((s) => s.medicationId.equals(medicationId) & s.status.equalsValue(SupplyStatus.active))
            ..orderBy([(s) => OrderingTerm.desc(s.createdAt)])
            ..limit(1))
          .getSingleOrNull();

  /// Oldest first, in the order they were added.
  Stream<List<LabelPhoto>> watchLabelPhotos(String supplyId) =>
      (select(labelPhotos)
            ..where((x) => x.supplyId.equals(supplyId))
            ..orderBy([(x) => OrderingTerm.asc(x.takenAt), (x) => OrderingTerm.asc(x.createdAt)]))
          .watch();

  /// Removes the record and the file. This can't be undone.
  Future<void> deleteLabelPhoto(Directory folder, LabelPhoto photo) async {
    await (delete(labelPhotos)..where((x) => x.id.equals(photo.id))).go();
    final file = labelPhotoFile(folder, photo);
    if (await file.exists()) await file.delete();
  }
}
