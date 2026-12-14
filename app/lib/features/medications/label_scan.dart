import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database.dart';
import '../../data/label_photo_store.dart';
import '../../photos/photo_picker.dart';
import '../../scan/label_parser.dart';
import '../../scan/label_reader.dart';
import '../../settings/settings.dart';
import '../../theme/aloft_theme.dart';
import '../../util/device.dart';
import '../../widgets/system_bar_spacer.dart';
import '../progress/photo_image.dart';

/// Label photos just taken, and what was read from them. The photos are temporary copies that
/// belong to Aloft until they're saved with the vial.
typedef ScannedLabel = ({List<File> photos, LabelScan scan});

/// Asks "camera or library", reads the label in the photos on the phone, and returns both.
/// Null if the person backed out. Shows its own message when the photos can't be used.
Future<ScannedLabel?> scanVialLabel(BuildContext context, WidgetRef ref) async {
  final choice = await showModalBottomSheet<bool>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Scan your label',
                style: TextStyle(fontFamily: displayFont, fontSize: 20, fontWeight: FontWeight.w800),
              ),
            ),
          ),
          ListTile(
            key: const Key('scan-camera'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            leading: const Icon(Icons.photo_camera_outlined),
            title: const Text('Take a photo', style: TextStyle(fontWeight: FontWeight.w700)),
            subtitle: const Text('The vial, or the pharmacy label on the bag'),
            onTap: () => Navigator.pop(sheet, true),
          ),
          ListTile(
            key: const Key('scan-library'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            leading: const Icon(Icons.photo_library_outlined),
            title: const Text('Choose from your library', style: TextStyle(fontWeight: FontWeight.w700)),
            subtitle: const Text('Pick several if the label wraps around the vial'),
            onTap: () => Navigator.pop(sheet, false),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
            child: Text(
              'Read on your $deviceWord. Photos are kept with this vial inside Aloft, never in your camera roll.',
              style: TextStyle(fontSize: 13, color: Theme.of(sheet).colorScheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    ),
  );
  if (choice == null || !context.mounted) return null;
  final picker = ref.read(photoPickerProvider);
  final messenger = ScaffoldMessenger.of(context);
  final List<PickedPhoto> picked;
  try {
    picked = choice ? [?await picker.fromCamera()] : await picker.fromLibrary();
  } on CameraUnavailable {
    messenger.showSnackBar(SnackBar(content: Text("Aloft can't use the camera on this $deviceWord right now.")));
    return null;
  } catch (_) {
    messenger.showSnackBar(const SnackBar(content: Text("Those photos couldn't be opened.")));
    return null;
  }
  if (picked.isEmpty || !context.mounted) return null;
  final photos = [for (final p in picked) p.file];

  // Reading takes a second or two; keep the screen still meanwhile.
  final navigator = Navigator.of(context, rootNavigator: true);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(
          children: [
            SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 3)),
            SizedBox(width: 16),
            Expanded(child: Text('Reading your label…')),
          ],
        ),
      ),
    ),
  );
  LabelScan scan;
  try {
    scan = await scanLabels(ref.read(labelReaderProvider), photos);
  } on LabelUnreadable {
    scan = const LabelScan();
  } finally {
    navigator.pop();
  }
  if (scan.isEmpty) {
    messenger.showSnackBar(
      const SnackBar(
        content: Text("Aloft couldn't read this label. The photo is kept with the vial; please type the details in."),
      ),
    );
  }
  return (photos: photos, scan: scan);
}

/// "Filled in from your label: strength, vial size and lot. Check each one against your
/// label before saving." Null when nothing was filled in.
String? filledInLine(List<String> filled) {
  if (filled.isEmpty) return null;
  final list = filled.length == 1
      ? filled.single
      : '${filled.sublist(0, filled.length - 1).join(', ')} and ${filled.last}';
  return 'Filled in from your label: $list. Check each one against your label before saving.';
}

/// Removes temporary photo copies that weren't saved. The person's own library is never touched.
Future<void> discardScanPhotos(List<File> photos) async {
  for (final file in photos) {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}

/// A row of label photo thumbnails, with a button to add more.
class LabelPhotoStrip extends StatelessWidget {
  const LabelPhotoStrip({super.key, required this.photos, required this.onAdd, this.onRemove});
  final List<File> photos;
  final VoidCallback onAdd;
  final void Function(File photo)? onRemove;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 96,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (final photo in photos)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Stack(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: SizedBox(width: 72, height: 96, child: PhotoImage(photo, cacheWidth: 216)),
                  ),
                  if (onRemove != null)
                    Positioned(
                      top: 0,
                      right: 0,
                      child: IconButton(
                        tooltip: 'Remove photo',
                        visualDensity: VisualDensity.compact,
                        style: IconButton.styleFrom(backgroundColor: Colors.black54, foregroundColor: Colors.white),
                        iconSize: 16,
                        icon: const Icon(Icons.close),
                        onPressed: () => onRemove!(photo),
                      ),
                    ),
                ],
              ),
            ),
          SizedBox(
            width: 72,
            child: OutlinedButton(
              key: const Key('scan-more'),
              style: OutlinedButton.styleFrom(
                padding: EdgeInsets.zero,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: onAdd,
              child: const Icon(Icons.add_a_photo_outlined),
            ),
          ),
        ],
      ),
    );
  }
}

/// The label photos kept with one vial (SPEC 6.3): to look at later, for example for a recall.
class LabelPhotosScreen extends ConsumerWidget {
  const LabelPhotosScreen({super.key, required this.supply, required this.title});
  final Supply supply;
  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final db = ref.read(databaseProvider);
    final folder = ref.read(photoFolderProvider);
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          title,
          style: const TextStyle(fontFamily: displayFont, fontSize: 20, fontWeight: FontWeight.w800),
        ),
      ),
      bottomNavigationBar: const SystemBarSpacer(),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('add-label-photo'),
        icon: const Icon(Icons.add_a_photo_outlined),
        label: const Text('Add photo'),
        onPressed: () async {
          final picker = ref.read(photoPickerProvider);
          final messenger = ScaffoldMessenger.of(context);
          try {
            final photo = await picker.fromCamera();
            if (photo == null) return;
            await db.addLabelPhotos(folder, supply.id, [photo.file]);
            await discardScanPhotos([photo.file]);
          } on CameraUnavailable {
            messenger.showSnackBar(
              SnackBar(content: Text("Aloft can't use the camera on this $deviceWord right now.")),
            );
          }
        },
      ),
      body: StreamBuilder(
        stream: db.watchLabelPhotos(supply.id),
        builder: (context, snapshot) {
          final photos = snapshot.data ?? const <LabelPhoto>[];
          if (snapshot.hasData && photos.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  'No label photos for this vial yet.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              ),
            );
          }
          return GridView.count(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
            crossAxisCount: 2,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: 3 / 4,
            children: [
              for (final photo in photos)
                PhotoTile(
                  labelPhotoFile(folder, photo),
                  onTap: () =>
                      Navigator.of(context)
                          .push(MaterialPageRoute<void>(builder: (_) => _LabelPhotoView(photo: photo))),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _LabelPhotoView extends ConsumerWidget {
  const _LabelPhotoView({required this.photo});
  final LabelPhoto photo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final folder = ref.read(photoFolderProvider);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Delete photo',
            icon: const Icon(Icons.delete_outline),
            onPressed: () async {
              final confirmed = await showDialog<bool>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const Text('Delete this label photo?'),
                  content: const Text("It's removed from Aloft. This can't be undone."),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
                    TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
                  ],
                ),
              );
              if (confirmed != true) return;
              await ref.read(databaseProvider).deleteLabelPhoto(folder, photo);
              if (context.mounted) Navigator.pop(context);
            },
          ),
        ],
      ),
      body: InteractiveViewer(
        maxScale: 5,
        child: Center(child: PhotoImage(labelPhotoFile(folder, photo), fit: BoxFit.contain)),
      ),
    );
  }
}
