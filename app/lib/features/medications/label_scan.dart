import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database.dart';
import '../../dose/dose_math.dart';
import '../../data/label_photo_store.dart';
import '../../photos/photo_picker.dart';
import '../../scan/label_parser.dart';
import '../../scan/label_reader.dart';
import '../../settings/settings.dart';
import '../../theme/aloft_theme.dart';
import '../../util/device.dart';
import '../../widgets/form_widgets.dart';
import '../../widgets/system_bar_spacer.dart';
import '../progress/photo_image.dart';

/// Label photos just taken, and what was read from them. The photos are temporary copies that
/// belong to Aloft until they're saved with the vial.
/// [used] is false when the person looked at what was read and chose not to use it; [scan] is
/// then empty.
typedef ScannedLabel = ({List<File> photos, LabelScan scan, List<String> texts, bool used});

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
  var texts = const <String>[];
  String? problem;
  try {
    final reading = await readLabels(ref.read(labelReaderProvider), photos);
    scan = reading.scan;
    texts = reading.texts;
    if (reading.problems.isNotEmpty) problem = reading.problems.join('\n');
  } on LabelUnreadable catch (e) {
    scan = const LabelScan();
    problem = e.reason;
  } finally {
    navigator.pop();
  }
  if (!context.mounted) return (photos: photos, scan: const LabelScan(), texts: texts, used: false);
  // The person sees what was read before anything is filled in.
  final used =
      await showDialog<bool>(
        context: context,
        builder: (_) => ScanReviewDialog(scan: scan, texts: texts, problem: problem),
      ) ??
      false;
  return (photos: photos, scan: used ? scan : const LabelScan(), texts: texts, used: used);
}

/// "Here's what Aloft read": each detail found, and the text the phone read, with Fill in and
/// Don't use. With nothing found it says so and only offers OK.
class ScanReviewDialog extends StatefulWidget {
  const ScanReviewDialog({super.key, required this.scan, required this.texts, this.problem});
  final LabelScan scan;
  final List<String> texts;

  /// What the phone said went wrong reading a photo, if anything.
  final String? problem;

  @override
  State<ScanReviewDialog> createState() => _ScanReviewDialogState();
}

class _ScanReviewDialogState extends State<ScanReviewDialog> {
  bool _showText = false;

  @override
  Widget build(BuildContext context) {
    final rows = scanRows(widget.scan, MaterialLocalizations.of(context));
    final text = widget.texts.join('\n\n———\n\n');
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return AlertDialog(
      title: Text(rows.isEmpty ? 'No vial details found' : 'Here’s what Aloft read'),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (rows.isEmpty)
              Text(
                widget.texts.isEmpty
                    ? "Aloft couldn't find any text in this photo. Try again in good light with the label "
                          'filling the frame, or type the details in.'
                    : "Aloft read some text but couldn't find the vial details in it. Try a closer photo, or "
                          'type the details in.',
              ),
            if (widget.problem case final problem? when rows.isEmpty) ...[
              const SizedBox(height: 12),
              Text('What the phone reported:', style: TextStyle(fontSize: 13, color: muted)),
              SelectableText(problem, key: const Key('scan-problem'), style: const TextStyle(fontSize: 13)),
              TextButton.icon(
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
                icon: const Icon(Icons.copy, size: 18),
                label: const Text('Copy'),
                onPressed: () => Clipboard.setData(ClipboardData(text: problem)),
              ),
            ] else ...[
              for (final (label, value) in rows)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label, style: TextStyle(fontSize: 13, color: muted)),
                      Text(value, style: const TextStyle(fontWeight: FontWeight.w700)),
                    ],
                  ),
                ),
              Text(
                'Only empty fields are filled in. Check each one against your label before saving.',
                style: TextStyle(fontSize: 13, color: muted),
              ),
            ],
            if (widget.texts.isNotEmpty) ...[
              const SizedBox(height: 8),
              TextButton.icon(
                key: const Key('scan-text'),
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
                icon: Icon(_showText ? Icons.expand_less : Icons.text_snippet_outlined),
                label: Text(_showText ? 'Hide the text Aloft read' : 'See the text Aloft read'),
                onPressed: () => setState(() => _showText = !_showText),
              ),
              if (_showText) ...[
                SelectableText(text, style: const TextStyle(fontSize: 13)),
                TextButton.icon(
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                  icon: const Icon(Icons.copy, size: 18),
                  label: const Text('Copy text'),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: text));
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied')));
                  },
                ),
              ],
            ],
          ],
        ),
      ),
      actions: rows.isEmpty
          ? [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('OK'))]
          : [
              TextButton(
                key: const Key('scan-dont-use'),
                onPressed: () => Navigator.pop(context, false),
                child: const Text("Don't use"),
              ),
              FilledButton(
                key: const Key('scan-fill'),
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Fill in'),
              ),
            ],
    );
  }
}

/// Each detail found, as (label, value) in plain words: ("Strength", "5 mg per 0.5 mL").
List<(String, String)> scanRows(LabelScan scan, MaterialLocalizations dates) {
  String n(double v) => formatNumber(v, 3);
  String drugName(String ingredient) => switch (ingredient) {
    'nad' => 'NAD+',
    'b12' => 'B12',
    'b6' => 'B6',
    'lcarnitine' => 'L-carnitine',
    _ => '${ingredient[0].toUpperCase()}${ingredient.substring(1)}',
  };
  return [
    if (scan.drug case final drug?) ('Medication', drugName(drug)),
    if (scan.strengthMg case final mg?)
      ('Strength', (scan.strengthPerMl ?? 1) == 1 ? '${n(mg)} mg/mL' : '${n(mg)} mg per ${n(scan.strengthPerMl!)} mL'),
    if (scan.volumeMl case final ml?) ('Vial size', '${n(ml)} mL'),
    for (final a in scan.additives) ('Also in the vial', '${a.name} ${formatNumber(a.amountPerMl, 4)} ${a.unit}/mL'),
    if ((scan.doseAmount, scan.doseUnit) case (final amount?, final unit?)) ('Dose', describeAmount(amount, unit)),
    if (scan.pharmacy case final pharmacy?) ('Pharmacy', pharmacy),
    if (scan.lot case final lot?) ('Lot', lot),
    if (scan.useBy case final date?) ('Use by', dates.formatMediumDate(date)),
  ];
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

/// What the last scans did, shown under the label photos: what was filled in, or why nothing
/// was, with a way to see the text the phone read.
class ScanResult {
  ScanResult();
  final List<String> filled = [];
  final List<String> found = [];
  bool scanned = false;

  void add(ScannedLabel scanned, List<String> filledNow) {
    this.scanned = true;
    filled.addAll(filledNow.where((f) => !filled.contains(f)));
    found.addAll(scanned.scan.foundNames.where((f) => !found.contains(f)));
  }
}

class ScanResultBox extends StatelessWidget {
  const ScanResultBox(this.result, {super.key});
  final ScanResult result;

  @override
  Widget build(BuildContext context) {
    if (!result.scanned) return const SizedBox.shrink();
    final String line;
    if (filledInLine(result.filled) case final filled?) {
      line = filled;
    } else if (result.found.isNotEmpty) {
      line =
          'Aloft read the ${_list(result.found)} from your label, but those were already filled in, so nothing '
          'changed. Check them against your label.';
    } else {
      line = 'Nothing was filled in from this photo. It is kept with the vial; please type the details in.';
    }
    return Padding(padding: const EdgeInsets.only(top: 12), child: InfoBox(line, warning: true));
  }

  static String _list(List<String> items) =>
      items.length == 1 ? items.single : '${items.sublist(0, items.length - 1).join(', ')} and ${items.last}';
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
