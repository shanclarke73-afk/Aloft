import 'dart:io';

import 'package:aloft/backup/backup_file.dart';
import 'package:aloft/data/database.dart';
import 'package:aloft/data/encrypted_database.dart';
import 'package:aloft/data/label_photo_store.dart';
import 'package:aloft/data/medication_store.dart';
import 'package:aloft/dose/dose_math.dart';
import 'package:aloft/features/medications/medication_setup_screen.dart';
import 'package:aloft/features/medications/my_medications_screen.dart';
import 'package:aloft/photos/photo_picker.dart';
import 'package:aloft/scan/label_parser.dart';
import 'package:aloft/scan/label_reader.dart';
import 'package:aloft/settings/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'photos_test.dart' show FakePicker;

/// Made-up label text, laid out like a real pharmacy label read sideways and upright.
const _label = '''
Sample Rx Pharmacy
Inject 0.5 ml (50 units) subcutaneously once weekly.
Tirzepatide 5 mg/0.5ml / Pyridoxine HCL 1mg/0.5ml Sterile Solution for
Injection - 3 mL
NDC: 00000000000 | Lot: 12345678
Beyond Use Date: 2027-01-10
''';

class FakeReader implements LabelReader {
  FakeReader(this.texts, {this.fails = false});
  final List<String> texts;
  final bool fails;

  @override
  Future<List<String>> read(File photo) async => fails ? throw const LabelUnreadable() : texts;
}

void main() {
  test('the way up that reads the most is used, and photos are merged', () async {
    final photos = [File('a.jpg'), File('b.jpg')];
    final scan = await scanLabels(FakeReader(['@@ garbage', _label, 'TIRZ']), photos, now: DateTime(2026, 12, 14));
    expect(scan.drug, 'tirzepatide');
    expect((scan.strengthMg, scan.strengthPerMl, scan.volumeMl), (5, 0.5, 3));
    expect(scan.lot, '12345678');

    final merged = mergeScans([
      const LabelScan(drug: 'tirzepatide', strengthMg: 5, strengthPerMl: 0.5),
      LabelScan(lot: 'X1', useBy: DateTime(2027, 1, 10), strengthMg: 99),
    ]);
    expect((merged.strengthMg, merged.strengthPerMl, merged.lot), (5, 0.5, 'X1'));
  });

  test('a phone that reads nothing reports it', () async {
    expect(() => scanLabels(FakeReader(const [], fails: true), [File('a.jpg')]), throwsA(isA<LabelUnreadable>()));
  });

  testWidgets('scanning a label fills in the vial and keeps the photo with it', (tester) async {
    final dir = Directory.systemTemp.createTempSync('aloft_scan');
    addTearDown(() => dir.deleteSync(recursive: true));
    final folder = Directory('${dir.path}/photos');
    final shot = File('${dir.path}/shot.jpg')..writeAsBytesSync([1, 2, 3]);
    late AloftDatabase db;
    await tester.runAsync(() async {
      db = openEncryptedDatabase(File('${dir.path}/aloft.db'), generateDatabaseKey());
      await db.loadSettings(countryCode: 'US');
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          photoPickerProvider.overrideWithValue(FakePicker(camera: PickedPhoto(shot))),
          photoFolderProvider.overrideWithValue(folder),
          labelReaderProvider.overrideWithValue(FakeReader([_label])),
        ],
        child: const MaterialApp(home: MedicationSetupScreen(form: MedicationForm.compoundedVial)),
      ),
    );
    await tester.tap(find.byKey(const Key('scan-label')));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const Key('scan-camera')));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();

    // What was read is shown first, and nothing is filled in until the person says so.
    expect(find.text('Here’s what Aloft read'), findsOneWidget);
    expect(find.text('5 mg per 0.5 mL'), findsOneWidget);
    expect(find.text('Sample RX Pharmacy'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('scan-text')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('scan-text')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Lot: 12345678', findRichText: true), findsOneWidget);
    await tester.tap(find.byKey(const Key('scan-fill')));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Filled in from your label: medication, strength, vial size, other ingredients, dose, pharmacy, lot '
        'and use-by date. Check each one against your label before saving.',
      ),
      findsOneWidget,
    );
    expect(find.text('= 10 mg per mL'), findsOneWidget);

    final save = find.byKey(const Key('save'));
    await tester.scrollUntilVisible(save, 300, scrollable: find.byType(Scrollable).first);
    await tester.runAsync(() async {
      await tester.tap(save);
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    late MedicationDetail saved;
    late List<LabelPhoto> photos;
    await tester.runAsync(() async {
      saved = (await db.watchMedications().first).single;
      photos = await db.watchLabelPhotos(saved.supply!.id).first;
    });
    expect(saved.medication.activeIngredient, 'tirzepatide');
    final s = saved.supply!;
    expect((s.concentrationMgPerMl, s.volumeMl, s.lotNumber, s.pharmacy), (10, 3, '12345678', 'Sample RX Pharmacy'));
    expect(s.beyondUseDate, DateTime(2027, 1, 10));
    expect(s.additives, [const Additive(name: 'Pyridoxine (B6)', amountPerMl: 2)]);
    expect((saved.usualDose!.prescribedDose, saved.usualDose!.unit), (50, DoseUnit.units));
    expect(photos, hasLength(1));
    expect(labelPhotoFile(folder, photos.single).readAsBytesSync(), [1, 2, 3]);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  });

  testWidgets("choosing Don't use fills in nothing but keeps the photo", (tester) async {
    final dir = Directory.systemTemp.createTempSync('aloft_scan');
    addTearDown(() => dir.deleteSync(recursive: true));
    final shot = File('${dir.path}/shot.jpg')..writeAsBytesSync([1, 2, 3]);
    late AloftDatabase db;
    await tester.runAsync(() async {
      db = openEncryptedDatabase(File('${dir.path}/aloft.db'), generateDatabaseKey());
      await db.loadSettings(countryCode: 'US');
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          photoPickerProvider.overrideWithValue(FakePicker(camera: PickedPhoto(shot))),
          photoFolderProvider.overrideWithValue(Directory('${dir.path}/photos')),
          labelReaderProvider.overrideWithValue(FakeReader([_label])),
        ],
        child: const MaterialApp(home: MedicationSetupScreen(form: MedicationForm.compoundedVial)),
      ),
    );
    await tester.tap(find.byKey(const Key('scan-label')));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const Key('scan-camera')));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('scan-dont-use')));
    await tester.pumpAndSettle();

    expect(find.textContaining('Nothing was filled in from this photo'), findsOneWidget);
    expect(find.text('= 10 mg per mL'), findsNothing);
    expect(find.byKey(const Key('scan-more')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  });

  testWidgets('a new vial whose label gives another dose offers to update it', (tester) async {
    final dir = Directory.systemTemp.createTempSync('aloft_scan');
    addTearDown(() => dir.deleteSync(recursive: true));
    final shot = File('${dir.path}/shot.jpg')..writeAsBytesSync([1, 2, 3]);
    late AloftDatabase db;
    await tester.runAsync(() async {
      db = openEncryptedDatabase(File('${dir.path}/aloft.db'), generateDatabaseKey());
      await db.loadSettings(countryCode: 'US');
      await db.addMedication(
        const NewMedication(
          name: 'Tirzepatide',
          activeIngredient: 'tirzepatide',
          isGlp1: true,
          form: MedicationForm.compoundedVial,
          scheduleType: ScheduleType.weekly,
          scheduleDays: [4],
          timeOfDayMinutes: 20 * 60,
          concentrationMgPerMl: 10,
          volumeMl: 3,
          doseAmount: 40,
          doseUnit: DoseUnit.units,
        ),
      );
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          photoPickerProvider.overrideWithValue(FakePicker(camera: PickedPhoto(shot))),
          photoFolderProvider.overrideWithValue(Directory('${dir.path}/photos')),
          labelReaderProvider.overrideWithValue(FakeReader([_label])),
        ],
        child: const MaterialApp(home: MyMedicationsScreen()),
      ),
    );
    for (var i = 0; i < 10 && find.byKey(const Key('startNew')).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    await tester.tap(find.byKey(const Key('startNew')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('scan-label')));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const Key('scan-camera')));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('scan-fill')));
    await tester.pumpAndSettle();

    expect(find.textContaining('Your saved dose is 40 units. Saving updates it to 50 units'), findsOneWidget);
    final save = find.byKey(const Key('saveNew'));
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    await tester.tap(save);
    for (var i = 0; i < 40 && find.byKey(const Key('saveNew')).evaluate().isNotEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const Key('saveNew')), findsNothing, reason: 'the sheet closed');
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('50 units'), findsWidgets);
    expect(find.textContaining('40 units'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.runAsync(db.close);
  });

  test('label photos go into backups and come back', () async {
    final dir = Directory.systemTemp.createTempSync('aloft_scan_backup');
    addTearDown(() => dir.deleteSync(recursive: true));
    final folder = Directory('${dir.path}/photos');
    final db = openEncryptedDatabase(File('${dir.path}/a.db'), generateDatabaseKey());
    await db.loadSettings(countryCode: 'US');
    final m = await db.addMedication(
      const NewMedication(
        name: 'Tirzepatide',
        activeIngredient: 'tirzepatide',
        isGlp1: true,
        form: MedicationForm.compoundedVial,
        scheduleType: ScheduleType.weekly,
        concentrationMgPerMl: 10,
      ),
    );
    final supply = (await db.activeSupplyOf(m.id))!;
    final source = File('${dir.path}/label.jpg')..writeAsBytesSync([7, 7]);
    await db.addLabelPhotos(folder, supply.id, [source]);

    final file = File('${dir.path}/backup.aloft');
    final summary = await db.writeBackup(to: file, photoFolder: folder);
    expect(summary.count('label_photos'), 1);
    expect(summary.photoFiles, 1);
    await db.close();

    final other = openEncryptedDatabase(File('${dir.path}/b.db'), generateDatabaseKey());
    await other.loadSettings(countryCode: 'US');
    final otherFolder = Directory('${dir.path}/photos2');
    final opened = await openBackup(file, currentSchemaVersion: other.schemaVersion);
    await other.restoreBackup(opened, photoFolder: otherFolder, replace: true);
    final restored = await other.watchLabelPhotos(supply.id).first;
    expect(restored, hasLength(1));
    expect(labelPhotoFile(otherFolder, restored.single).readAsBytesSync(), [7, 7]);
    await other.close();
  });
}
