import 'package:aloft/dose/dose_math.dart';
import 'package:aloft/scan/label_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 12, 14);
  LabelScan read(String text) => parseLabel(text, now: now);

  test('a typical compounded semaglutide label with B12', () {
    final scan = read('''
Hallandale Compounding Pharmacy, 123 Main St, FL 33009
Rx# 1048821   Dr. A. Smith
SEMAGLUTIDE / CYANOCOBALAMIN 2.5MG/0.5MG/ML
2 mL multi-dose vial
Inject 20 units (0.2 mL) subcutaneously once weekly
LOT: 25K0412   BUD: 01/15/2027
Keep refrigerated
''');
    expect(scan.drug, 'semaglutide');
    expect(scan.strengthMg, 2.5);
    expect(scan.strengthPerMl, 1);
    expect(scan.volumeMl, 2);
    expect(scan.additives, [const Additive(name: 'Cyanocobalamin (B12)', amountPerMl: 0.5)]);
    expect(scan.doseAmount, 20);
    expect(scan.doseUnit, DoseUnit.units);
    expect(scan.lot, '25K0412');
    expect(scan.useBy, DateTime(2027, 1, 15));
    expect(scan.pharmacy, 'Hallandale Compounding Pharmacy');
  });

  test('tirzepatide written per the whole vial', () {
    final scan = read('TIRZEPATIDE 20MG/2ML INJECTION\nLot# T7781-A\nDiscard after 3/1/27');
    expect(scan.drug, 'tirzepatide');
    expect(scan.strengthMg, 20);
    expect(scan.strengthPerMl, 2);
    expect(scan.volumeMl, 2);
    expect(scan.lot, 'T7781-A');
    expect(scan.useBy, DateTime(2027, 3, 1));
  });

  test('strength and add-on on separate lines, with mcg', () {
    final scan = read('''
Tirzepatide 10 mg/mL
Pyridoxine 25 mg/mL
Qty: 3 mL
Inject 0.25 mL weekly
EXP 06/2027
''');
    expect(scan.drug, 'tirzepatide');
    expect(scan.strengthMg, 10);
    expect(scan.volumeMl, 3);
    expect(scan.additives, [const Additive(name: 'Pyridoxine (B6)', amountPerMl: 25)]);
    expect(scan.doseAmount, 0.25);
    expect(scan.doseUnit, DoseUnit.ml);
    expect(scan.useBy, DateTime(2027, 6, 30));
  });

  test('a B12 add-on in mcg', () {
    final scan = read('Semaglutide 5 mg/mL with Cyanocobalamin 1,000 mcg/mL  2.5 mL vial');
    expect(scan.strengthMg, 5);
    expect(scan.volumeMl, 2.5);
    expect(scan.additives, [const Additive(name: 'Cyanocobalamin (B12)', amountPerMl: 1000, unit: 'mcg')]);
  });

  test('common OCR misreadings', () {
    final scan = read('SEMAGLUTIDE 2,5 MGIML\n1O ML VIAL\nL0T 88231\nBUD 2027-02-28');
    expect(scan.drug, 'semaglutide');
    expect(scan.strengthMg, 2.5);
    expect(scan.volumeMl, 10);
    expect(scan.lot, '88231');
    expect(scan.useBy, DateTime(2027, 2, 28));
  });

  test('a BUD wins over an expiry, and month names are read', () {
    final scan = read('EXP: Dec 2027\nBeyond use date: Feb 3, 2027\nNAD+ 100 mg/mL 10 mL');
    expect(scan.useBy, DateTime(2027, 2, 3));
    expect(scan.drug, 'nad');
    expect(scan.strengthMg, 100);
    expect(scan.volumeMl, 10);
  });

  // Laid out like a real pharmacy bag label and vial (all names and numbers made up).
  test('a pharmacy bag label with strength per half mL', () {
    final scan = read('''
Sample Rx Pharmacy
555-010-0000
100 Example Rd Ste B - Austin, TX 73301 - www.example.com
Rx# 1234567 [0]  Date Filled: 2026-11-02  QTY: 3 mL  DOB: 1980-01-01
DOE, JANE
1 TEST ST - SPRINGFIELD
NP Test, Sam  RPH:
Inject 0.5 ml (50 units) subcutaneously once weekly for 4 weeks.
Discard 28 days after first puncture.
Tirzepatide 5 mg/0.5ml / Pyridoxine HCL 1mg/0.5ml Sterile Solution for
Injection - 3 mL
NDC: 00000000000 | Lot: 12345678
No refills
Beyond Use Date: 2027-01-10
This medication was specially compounded in our pharmacy for you
''');
    expect(scan.drug, 'tirzepatide');
    expect(scan.strengthMg, 5);
    expect(scan.strengthPerMl, 0.5);
    expect(scan.volumeMl, 3);
    expect(scan.additives, [const Additive(name: 'Pyridoxine (B6)', amountPerMl: 2)]);
    expect(scan.doseAmount, 50);
    expect(scan.doseUnit, DoseUnit.units);
    expect(scan.lot, '12345678');
    expect(scan.useBy, DateTime(2027, 1, 10));
    expect(scan.pharmacy, 'Sample RX Pharmacy');
  });

  test('the vial itself, cut off at the edges', () {
    final scan = read('''
Tirzepatide 5 mg/0.5 ml /
Pyridoxine HCl 1 mg/0.5 m
erile Solution - 3 ml Multi-Dose Vi
00000-0000-00
RX ONLY
FOR SUB-Q USE ONLY.
''');
    expect(scan.drug, 'tirzepatide');
    expect(scan.strengthMg, 5);
    expect(scan.strengthPerMl, 0.5);
    expect(scan.volumeMl, 3);
    expect(scan.pharmacy, isNull);
  });

  test('nothing useful gives an empty scan', () {
    final scan = read('Keep out of reach of children\nShake well');
    expect(scan.isEmpty, isTrue);
    expect(scan.foundNames, isEmpty);
  });

  test('impossible dates are ignored', () {
    expect(read('BUD 13/45/2027').useBy, isNull);
    expect(read('BUD 02/30/2027').useBy, isNull);
  });

  test('a dose line is not taken for the vial size', () {
    final scan = read('Semaglutide 2.5 mg/mL\nInject 0.5 mL weekly');
    expect(scan.volumeMl, isNull);
    expect(scan.doseAmount, 0.5);
  });

  test('foundNames lists what was filled in', () {
    final scan = read('Tirzepatide 10mg/mL 2mL vial LOT ABC12');
    expect(scan.foundNames, ['medication', 'strength', 'vial size', 'lot']);
  });
}
