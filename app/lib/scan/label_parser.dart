import '../dose/dose_math.dart';

/// What a vial label or prescription said, as far as Aloft could read it (SPEC 6.3). Every field
/// is optional: the setup form shows what was found and the person checks it before saving.
class LabelScan {
  const LabelScan({
    this.drug,
    this.strengthMg,
    this.strengthPerMl,
    this.volumeMl,
    this.additives = const [],
    this.lot,
    this.useBy,
    this.pharmacy,
    this.doseAmount,
    this.doseUnit,
  });

  /// Lower-case ingredient as in the catalog (semaglutide, tirzepatide, liraglutide, nad, b12,
  /// lcarnitine, glutathione), or b6, glycine or niacinamide. Null when no known name was found.
  final String? drug;

  /// The strength as printed: [strengthMg] mg in [strengthPerMl] mL ("5 mg/2 mL" stays 5 and 2).
  final double? strengthMg;
  final double? strengthPerMl;
  final double? volumeMl;
  final List<Additive> additives;
  final String? lot;
  final DateTime? useBy;
  final String? pharmacy;

  /// From directions such as "Inject 25 units weekly". Never worked out by Aloft.
  final double? doseAmount;
  final DoseUnit? doseUnit;

  bool get isEmpty =>
      drug == null &&
      strengthMg == null &&
      volumeMl == null &&
      additives.isEmpty &&
      lot == null &&
      useBy == null &&
      pharmacy == null &&
      doseAmount == null;

  /// Plain names of what was found, for "Filled in from your label: …".
  List<String> get foundNames => [
    if (drug != null) 'medication',
    if (strengthMg != null) 'strength',
    if (volumeMl != null) 'vial size',
    if (additives.isNotEmpty) 'other ingredients',
    if (doseAmount != null) 'dose',
    if (pharmacy != null) 'pharmacy',
    if (lot != null) 'lot',
    if (useBy != null) 'use-by date',
  ];
}

/// Names a label may use for each ingredient, including common misreadings.
const _drugNames = <String, List<String>>{
  'semaglutide': ['SEMAGLUTIDE', 'SEMAGLUTIOE', 'SEMAGULTIDE', 'SEMAGLUTDE', 'SEMAGIUTIDE', 'SEMA GLUTIDE'],
  'tirzepatide': ['TIRZEPATIDE', 'TIRZEPATlDE', 'TIRZAPATIDE', 'TIRZEPATIOE', 'TIRZEPAT1DE'],
  'liraglutide': ['LIRAGLUTIDE'],
  'nad': ['NAD+', 'NAD +', 'NICOTINAMIDE ADENINE DINUCLEOTIDE', 'NADH'],
  'b12': ['CYANOCOBALAMIN', 'CYANOCOBALAMINE', 'METHYLCOBALAMIN', 'HYDROXOCOBALAMIN', 'VITAMIN B12', 'B12', 'B-12'],
  'lcarnitine': ['L-CARNITINE', 'LCARNITINE', 'L CARNITINE', 'LEVOCARNITINE'],
  'glutathione': ['GLUTATHIONE'],
  // Add-ons only: found so their strengths aren't taken for the main drug's.
  'b6': ['PYRIDOXINE', 'VITAMIN B6', 'B6', 'B-6'],
  'glycine': ['GLYCINE'],
  'niacinamide': ['NIACINAMIDE'],
};

/// Added ingredients and the name the setup form uses for them.
const _additiveNames = <String, List<String>>{
  'Cyanocobalamin (B12)': ['CYANOCOBALAMIN', 'CYANOCOBALAMINE', 'VITAMIN B12', 'B12', 'B-12'],
  'Methylcobalamin (B12)': ['METHYLCOBALAMIN'],
  'Glycine': ['GLYCINE'],
  'L-carnitine': ['L-CARNITINE', 'LCARNITINE', 'L CARNITINE', 'LEVOCARNITINE'],
  'Pyridoxine (B6)': ['PYRIDOXINE', 'VITAMIN B6', 'B6', 'B-6'],
  'Niacinamide': ['NIACINAMIDE'],
  'NAD+': ['NAD+'],
};

/// The GLP-1s, which are the main drug whenever one is on the label.
const _mainDrugs = {'semaglutide', 'tirzepatide', 'liraglutide'};

const _num = r'(\d+(?:\.\d+)?)';

/// Reads text recognised from one or more label photos. [now] decides the century of two-digit
/// years and lets tests pin the date.
LabelScan parseLabel(String recognised, {DateTime? now}) {
  final text = _clean(recognised);
  final lines = text.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
  final flat = lines.join('\n');

  // 1. Which names are on the label, and where.
  final mentions = <_Mention>[];
  for (final entry in _drugNames.entries) {
    for (final name in entry.value) {
      for (final m in _word(name).allMatches(flat)) {
        mentions.add(_Mention(entry.key, m.start, m.end));
      }
    }
  }
  mentions.sort((a, b) => a.start.compareTo(b.start));
  final main = mentions.where((m) => _mainDrugs.contains(m.ingredient)).firstOrNull ?? mentions.firstOrNull;

  // 2. Strengths: "2.5 MG/ML", "5MG/2ML", "1000 MCG PER ML", and "2.5MG/0.5MG/ML" for two at once.
  final strengths = <_Strength>[];
  final multi = RegExp('$_num\\s*(MG|MCG)((?:\\s*/\\s*$_num\\s*(?:MG|MCG))+)\\s*(?:/|PER)\\s*(?:$_num\\s*)?ML\\b');
  final taken = <(int, int)>[];
  for (final m in multi.allMatches(flat)) {
    final amounts = [
      (double.parse(m.group(1)!), m.group(2)!),
      for (final a in RegExp('$_num\\s*(MG|MCG)').allMatches(m.group(3)!)) (double.parse(a.group(1)!), a.group(2)!),
    ];
    final per = m.group(m.groupCount) == null ? 1.0 : double.parse(m.group(m.groupCount)!);
    final names = _namesBefore(mentions, m.start, flat, count: amounts.length);
    for (final (i, (amount, unit)) in amounts.indexed) {
      strengths.add(_Strength(i < names.length ? names[i] : null, amount, unit, per, m.start + i));
    }
    taken.add((m.start, m.end));
  }
  final single = RegExp('$_num\\s*(MG|MCG)\\s*(?:/|PER|IN)\\s*(?:$_num\\s*)?ML\\b');
  for (final m in single.allMatches(flat)) {
    if (taken.any((t) => m.start >= t.$1 && m.start < t.$2)) continue;
    final per = m.group(3) == null ? 1.0 : double.parse(m.group(3)!);
    if (per <= 0) continue;
    final names = _namesBefore(mentions, m.start, flat, count: 1);
    strengths.add(_Strength(names.firstOrNull, double.parse(m.group(1)!), m.group(2)!, per, m.start));
    taken.add((m.start, m.end));
  }

  // The main drug's strength: the one named for it, else the first in mg that isn't an add-on's.
  var mainStrength = main == null
      ? null
      : strengths.where((s) => s.ingredient == main.ingredient && s.unit == 'MG').firstOrNull;
  mainStrength ??= strengths.where((s) => s.ingredient == null && s.unit == 'MG').firstOrNull;
  if (main == null) mainStrength ??= strengths.where((s) => s.unit == 'MG').firstOrNull;

  // 3. Added ingredients: strengths named for something other than the main drug.
  final additives = <Additive>[];
  for (final s in strengths) {
    if (identical(s, mainStrength) || s.ingredient == null || s.ingredient == main?.ingredient) continue;
    final name = _additiveLabel(flat, s.position);
    if (name == null || additives.any((a) => a.name == name)) continue;
    additives.add(Additive(name: name, amountPerMl: _round(s.amount / s.per), unit: s.unit == 'MCG' ? 'mcg' : 'mg'));
  }

  // 4. Vial size: "2 ML VIAL", "QTY: 2 ML", "TOTAL VOLUME 2ML", else a lone "2 ML" that isn't a
  // strength or a dose. A strength written per the whole vial ("5 MG/2 ML") says it too.
  double? volume;
  for (final pattern in [
    RegExp('$_num\\s*ML\\s*(?:MULTI[- ]?DOSE\\s*|MDV\\s*|SINGLE[- ]?DOSE\\s*)?VIAL'),
    RegExp('(?:QTY|QUANTITY|VOLUME|TOTAL|VIAL SIZE|SIZE|DISP|DISPENSE)\\s*:?\\s*(?:#\\s*)?$_num\\s*ML\\b'),
  ]) {
    final m = pattern.firstMatch(flat);
    if (m != null) {
      volume = double.parse(m.group(1)!);
      break;
    }
  }
  // "20 MG/2 ML" is often the whole vial; "5 MG/0.5 ML" is only a way of writing 10 mg/mL.
  if (volume == null && mainStrength != null && mainStrength.per > 1) volume = mainStrength.per;
  if (volume == null) {
    for (final m in RegExp('(?<![/\\d.])$_num\\s*ML\\b').allMatches(flat)) {
      if (taken.any((t) => m.start >= t.$1 && m.start < t.$2)) continue;
      final before = flat.substring((m.start - 24).clamp(0, m.start), m.start);
      if (RegExp(r'\b(?:INJECT|DRAW|TAKE|USE)\s|\(|UNITS').hasMatch(before)) continue;
      final value = double.parse(m.group(1)!);
      if (value >= 0.5 && value <= 30) {
        volume = value;
        break;
      }
    }
  }

  // 5. Directions: "Inject 25 units (0.25 mL) … weekly".
  double? doseAmount;
  DoseUnit? doseUnit;
  final directions = RegExp('INJECT\\s+(?:UP\\s+TO\\s+)?$_num\\s*(UNITS?|IU|ML|MG|MCG)\\b')
      .firstMatch(flat.replaceAll('\n', ' '));
  // "Inject 0.64 mL (64 units)": syringe units are what most people draw, so they win.
  final inUnits = RegExp('INJECT\\s+[^\\n(]{0,30}\\(\\s*$_num\\s*UNITS?\\s*\\)').firstMatch(flat.replaceAll('\n', ' '));
  if (inUnits != null) {
    doseAmount = double.parse(inUnits.group(1)!);
    doseUnit = DoseUnit.units;
  } else if (directions != null) {
    final unit = switch (directions.group(2)!) {
      'ML' => DoseUnit.ml,
      'MG' => DoseUnit.mg,
      'MCG' => null,
      _ => DoseUnit.units,
    };
    if (unit != null) {
      doseAmount = double.parse(directions.group(1)!);
      doseUnit = unit;
    }
  }

  return LabelScan(
    drug: main?.ingredient,
    strengthMg: mainStrength?.amount,
    strengthPerMl: mainStrength?.per,
    volumeMl: volume,
    additives: additives,
    lot: _lot(flat),
    useBy: _useBy(flat, now ?? DateTime.now()),
    pharmacy: _pharmacy(lines),
    doseAmount: doseAmount,
    doseUnit: doseUnit,
  );
}

class _Mention {
  const _Mention(this.ingredient, this.start, this.end);
  final String ingredient;
  final int start, end;
}

class _Strength {
  const _Strength(this.ingredient, this.amount, this.unit, this.per, this.position);
  final String? ingredient;
  final double amount;
  final String unit;
  final double per;
  final int position;
}

/// Upper case, and the misreadings OCR makes most around numbers and units.
String _clean(String raw) {
  var t = raw.toUpperCase().replaceAll('\r', '');
  t = t.replaceAll(RegExp(r'[‐‑‒–—]'), '-').replaceAll('|', '/');
  // "2,5 MG" → "2.5 MG"; "1,000 MCG" → "1000 MCG".
  t = t.replaceAllMapped(RegExp(r'(\d),(\d{3})(?!\d)'), (m) => '${m[1]}${m[2]}');
  t = t.replaceAllMapped(RegExp(r'(\d),(\d)'), (m) => '${m[1]}.${m[2]}');
  // O or o read for zero, and l or I for one, when they sit inside a number.
  t = t.replaceAllMapped(RegExp(r'(?<=\d)[O](?=[\d.]|\s*M[GL])|(?<=[\d.])O(?=\d)'), (_) => '0');
  t = t.replaceAllMapped(RegExp(r'(?<=\d)[IL](?=\d)'), (_) => '1');
  // "MG/ML" written as "MG/1ML", "MG / ML", "MGIML" (slash read as I) or "MG/MI".
  t = t.replaceAllMapped(RegExp(r'(M[CG]G?)\s*[I1l]\s*ML\b'), (m) => '${m[1]}/ML');
  t = t.replaceAll(RegExp(r'\bMI\b'), 'ML').replaceAll(RegExp(r'(?<=\d)\s*MI\b'), ' ML');
  t = t.replaceAll(RegExp(r'\bMILLILITERS?\b|\bMLS\b'), 'ML').replaceAll(RegExp(r'\bMILLIGRAMS?\b'), 'MG');
  t = t.replaceAll(RegExp(r'\bMICROGRAMS?\b|\bµG\b|\bUG\b'), 'MCG');
  return t;
}

RegExp _word(String name) => RegExp('(?<![A-Z])${RegExp.escape(name)}(?![A-Z])');

/// The [count] names closest before [at], in label order: on the same line, or the line above.
List<String> _namesBefore(List<_Mention> mentions, int at, String flat, {required int count}) {
  final lineStart = flat.lastIndexOf('\n', at - 1);
  final prevStart = lineStart <= 0 ? 0 : flat.lastIndexOf('\n', lineStart - 1);
  final near = mentions.where((m) => m.end <= at && m.start >= (prevStart < 0 ? 0 : prevStart)).toList();
  // A name repeated on the label ("B12" inside "VITAMIN B12") counts once.
  final distinct = <_Mention>[];
  for (final m in near) {
    if (distinct.isNotEmpty && distinct.last.ingredient == m.ingredient) continue;
    if (distinct.any((d) => m.start >= d.start && m.end <= d.end)) continue;
    distinct.add(m);
  }
  final names = [for (final m in distinct) m.ingredient];
  return names.length <= count ? names : names.sublist(names.length - count);
}

/// The setup form's name for the add-on named closest before [at].
String? _additiveLabel(String flat, int at) {
  String? best;
  var bestAt = -1;
  for (final entry in _additiveNames.entries) {
    for (final name in entry.value) {
      for (final m in _word(name).allMatches(flat)) {
        if (m.end <= at && m.start > bestAt && at - m.end < 80) {
          best = entry.key;
          bestAt = m.start;
        }
      }
    }
  }
  return best;
}

double _round(double v) => double.parse(v.toStringAsFixed(4));

String? _lot(String flat) {
  final m = RegExp(r'\b(?:LOT\s*(?:NO\.?|NUMBER|#)|LOT|L0T)\s*[:#.]?\s*([A-Z0-9][A-Z0-9-]{2,19})\b').firstMatch(flat);
  final value = m?.group(1);
  if (value == null || const {'NUMBER', 'EXP', 'BUD'}.contains(value)) return null;
  return value;
}

const _months = {
  'JAN': 1,
  'FEB': 2,
  'MAR': 3,
  'APR': 4,
  'MAY': 5,
  'JUN': 6,
  'JUL': 7,
  'AUG': 8,
  'SEP': 9,
  'OCT': 10,
  'NOV': 11,
  'DEC': 12,
};

/// The beyond-use date, or the expiry when the label gives no BUD. Month-only dates mean the
/// last day of that month, as on pharmacy labels.
DateTime? _useBy(String flat, DateTime now) {
  const date =
      r'(\d{1,2}[/.-]\d{1,2}[/.-]\d{2,4}|\d{4}-\d{1,2}-\d{1,2}|\d{1,2}[/.-]\d{4}|[A-Z]{3}[A-Z]*\.?\s+\d{1,2},?\s+\d{4}|\d{1,2}\s+[A-Z]{3}[A-Z]*\.?\s+\d{2,4}|[A-Z]{3}[A-Z]*\.?\s+\d{4})';
  for (final key in [
    r'BUD|BEYOND\s*USE(?:\s*DATE)?|USE\s*BY|USE\s*BEFORE|DISCARD\s*(?:AFTER|BY|ON)?|DO\s*NOT\s*USE\s*AFTER',
    r'EXP(?:IRES|IRATION)?(?:\s*DATE)?|EXP\.',
  ]) {
    final m = RegExp('(?:$key)\\s*[:.]?\\s*(?:DATE\\s*[:.]?\\s*)?$date').firstMatch(flat);
    if (m == null) continue;
    final parsed = _date(m.group(1)!, now);
    if (parsed != null) return parsed;
  }
  return null;
}

DateTime? _date(String s, DateTime now) {
  int year(String y) {
    final n = int.parse(y);
    return n < 100 ? (now.year ~/ 100) * 100 + n : n;
  }

  DateTime? make(int y, int m, int d) {
    if (m < 1 || m > 12 || d < 1 || d > 31 || y < now.year - 2 || y > now.year + 5) return null;
    final value = DateTime(y, m, d);
    return value.month == m ? value : null;
  }

  DateTime? endOfMonth(int y, int m) => m < 1 || m > 12 ? null : make(y, m, DateTime(y, m + 1, 0).day);

  if (RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})$').firstMatch(s) case final m?) {
    return make(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  }
  if (RegExp(r'^(\d{1,2})[/.-](\d{1,2})[/.-](\d{2,4})$').firstMatch(s) case final m?) {
    // US labels: month first.
    return make(year(m[3]!), int.parse(m[1]!), int.parse(m[2]!));
  }
  if (RegExp(r'^(\d{1,2})[/.-](\d{4})$').firstMatch(s) case final m?) {
    return endOfMonth(int.parse(m[2]!), int.parse(m[1]!));
  }
  if (RegExp(r'^([A-Z]{3})[A-Z]*\.?\s+(\d{1,2}),?\s+(\d{4})$').firstMatch(s) case final m?) {
    final month = _months[m[1]];
    return month == null ? null : make(int.parse(m[3]!), month, int.parse(m[2]!));
  }
  if (RegExp(r'^(\d{1,2})\s+([A-Z]{3})[A-Z]*\.?\s+(\d{2,4})$').firstMatch(s) case final m?) {
    final month = _months[m[2]];
    return month == null ? null : make(year(m[3]!), month, int.parse(m[1]!));
  }
  if (RegExp(r'^([A-Z]{3})[A-Z]*\.?\s+(\d{4})$').firstMatch(s) case final m?) {
    final month = _months[m[1]];
    return month == null ? null : endOfMonth(int.parse(m[2]!), month);
  }
  return null;
}

/// The pharmacy's name: the start of a line that ends in PHARMACY or similar, such as
/// "SAMPLE RX PHARMACY", without an address after it. Sentences that mention a pharmacy are
/// skipped by keeping to five words.
String? _pharmacy(List<String> lines) {
  final name = RegExp(r"^([A-Z0-9&'. -]{0,40}\b(?:PHARMACY|APOTHECARY|COMPOUNDING|PHARMACEUTICALS?))\b");
  for (final line in lines) {
    final m = name.firstMatch(line);
    if (m == null) continue;
    final text = m.group(1)!.trim();
    if (text.split(RegExp(r'\s+')).length > 5 || text.length < 6) continue;
    return _titleCase(text);
  }
  return null;
}

String _titleCase(String s) => [
  for (final w in s.toLowerCase().split(' '))
    if (const {'llc', 'rx', 'inc'}.contains(w))
      w.toUpperCase()
    else if (w.isNotEmpty)
      '${w[0].toUpperCase()}${w.substring(1)}',
].join(' ');
