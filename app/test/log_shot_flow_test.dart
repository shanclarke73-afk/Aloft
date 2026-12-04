import 'dart:io';

import 'package:aloft/data/database.dart';
import 'package:aloft/data/encrypted_database.dart';
import 'package:aloft/data/medication_store.dart';
import 'package:aloft/dose/dose_math.dart';
import 'package:aloft/dose/injection_sites.dart';
import 'package:aloft/features/log/log_dose_screen.dart';
import 'package:aloft/security/app_lock.dart';
import 'package:aloft/settings/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'app_lock_test.dart' show FakeAuthenticator;
import 'medication_store_test.dart' show tirzepatideVial;

void main() {
  late Directory dir;
  late AloftDatabase db;
  late AppSettings settings;

  Future<void> open(WidgetTester tester) async {
    dir = Directory.systemTemp.createTempSync('aloft_flow');
    addTearDown(() => dir.deleteSync(recursive: true));
    await tester.runAsync(() async {
      db = openEncryptedDatabase(File('${dir.path}/aloft.db'), generateDatabaseKey());
      settings = await db.loadSettings(countryCode: 'US');
    });
  }

  List<Override> overrides() => [
    databaseProvider.overrideWithValue(db),
    initialSettingsProvider.overrideWithValue(settings),
    appLockProvider.overrideWithValue(
      AppLock(authenticator: FakeAuthenticator(), enabled: false, lockAfter: LockAfter.immediately),
    ),
  ];

  testWidgets('Log shot shows the conversion and math, warns on a very different dose, and saves', (tester) async {
    await open(tester);
    late MedicationDetail detail;
    await tester.runAsync(() async {
      await db.addMedication(tirzepatideVial);
      detail = (await db.watchMedications().first).single;
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides(),
        child: MaterialApp(
          home: LogDoseScreen(
            detail: detail,
            siteHistory: [(site: InjectionSite.abdomenLowerLeft, takenAt: DateTime(2026, 11, 13))],
          ),
        ),
      ),
    );

    // Pre-filled from the usual dose.
    expect(find.text('= 0.25 mL = 2.5 mg tirzepatide'), findsOneWidget);
    expect(find.text('+ 0.125 mg Cyanocobalamin (B12)'), findsOneWidget);
    expect(find.text('25 units ÷ 100 = 0.25 mL × 10 mg/mL'), findsOneWidget);
    expect(find.text('Same as your prescription'), findsOneWidget);
    expect(find.text('Abdomen, lower right'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('amount')), '50');
    await tester.pump();
    expect(find.text('= 0.5 mL = 5 mg tirzepatide'), findsOneWidget);
    expect(find.textContaining('different from your saved dose (25 units)'), findsOneWidget);

    // Switching to mg keeps the same dose.
    await tester.tap(find.text('mg'));
    await tester.pump();
    expect(find.text('= 50 units = 0.5 mL'), findsOneWidget);

    await tester.scrollUntilVisible(find.byKey(const Key('save')), 200, scrollable: find.byType(Scrollable).first);
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const Key('save')));
      await Future<void>.delayed(const Duration(milliseconds: 250));
    });
    late Dose saved;
    await tester.runAsync(() async => saved = await db.select(db.doses).getSingle());
    expect((saved.amountEntered, saved.unitEntered, saved.volumeMl, saved.drugMg), (5, DoseUnit.mg, 0.5, 5));
    expect(saved.injectionSite, InjectionSite.abdomenLowerRight);
    await tester.runAsync(db.close);
  });

  testWidgets('On a vial with no strength, switching units converts units and mL and clears for mg', (tester) async {
    await open(tester);
    late MedicationDetail detail;
    await tester.runAsync(() async {
      await db.addMedication(
        const NewMedication(
          name: 'Tirzepatide',
          activeIngredient: 'tirzepatide',
          isGlp1: true,
          form: MedicationForm.compoundedVial,
          scheduleType: ScheduleType.weekly,
          scheduleDays: [4],
          timeOfDayMinutes: 20 * 60,
          doseAmount: 64,
          doseUnit: DoseUnit.units,
        ),
      );
      detail = (await db.watchMedications().first).single;
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides(),
        child: MaterialApp(
          home: LogDoseScreen(detail: detail, siteHistory: const []),
        ),
      ),
    );
    String amount() => tester
        .widget<TextField>(find.descendant(of: find.byKey(const Key('amount')), matching: find.byType(TextField)))
        .controller!
        .text;
    void pick(DoseUnit unit) =>
        tester.widget<SegmentedButton<DoseUnit>>(find.byType(SegmentedButton<DoseUnit>)).onSelectionChanged!({unit});

    expect(amount(), '64');
    expect(find.textContaining('Add your vial\'s strength'), findsOneWidget);
    pick(DoseUnit.ml);
    await tester.pump();
    expect(amount(), '0.64');
    pick(DoseUnit.units);
    await tester.pump();
    expect(amount(), '64');
    // mg can't be worked out without the strength, so the old number doesn't stay under "mg".
    pick(DoseUnit.mg);
    await tester.pump();
    expect(amount(), '');
    await tester.runAsync(db.close);
  });

  testWidgets('Log shot starts from the saved dose, not from a last shot recorded another way', (tester) async {
    await open(tester);
    late MedicationDetail detail;
    await tester.runAsync(() async {
      await db.addMedication(tirzepatideVial);
      final d = (await db.watchMedications().first).single;
      // Like an imported shot: a different amount, written in mg.
      await db.logDose(
        medication: d.medication,
        supply: d.supply!,
        amount: 2,
        unit: DoseUnit.mg,
        takenAt: DateTime(2026, 11, 13, 20),
      );
      detail = (await db.watchMedications().first).single;
    });
    expect((detail.lastDose!.amountEntered, detail.lastDose!.unitEntered), (2, DoseUnit.mg));
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides(),
        child: MaterialApp(
          home: LogDoseScreen(detail: detail, siteHistory: const []),
        ),
      ),
    );
    expect(find.widgetWithText(TextField, '25'), findsOneWidget);
    expect(find.text('= 0.25 mL = 2.5 mg tirzepatide'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });
}
