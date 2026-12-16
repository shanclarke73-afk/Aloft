import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../dose/dose_math.dart';
import 'label_parser.dart';

/// Thrown when the phone couldn't read text from a photo at all.
class LabelUnreadable implements Exception {
  const LabelUnreadable([this.reason]);

  /// What the phone said went wrong, when it said anything; shown so it can be reported.
  final String? reason;
}

/// Reads the text printed in a photo, on the phone itself: nothing is sent anywhere.
abstract class LabelReader {
  /// The text found, once for each way up the photo was tried. Labels are often photographed
  /// sideways, so the phone reads it upright and turned both ways.
  Future<List<String>> read(File photo);
}

/// Apple's Vision on iPhone and Google's ML Kit on Android, through the `aloft/text` channel
/// (ios/Runner/AppDelegate.swift and MainActivity.kt). Both run offline.
class DeviceLabelReader implements LabelReader {
  static const _channel = MethodChannel('aloft/text');

  @override
  Future<List<String>> read(File photo) async {
    try {
      final texts = await _channel.invokeListMethod<String>('read', {'path': photo.path});
      return texts ?? const [];
    } on PlatformException catch (e) {
      throw LabelUnreadable(e.message);
    } on MissingPluginException {
      throw const LabelUnreadable('This build has no text reader.');
    }
  }
}

/// Reads every photo and puts what was found together. For each photo, the way up that finds
/// the most is used; across photos, the first value found for each field wins, since a label
/// that wraps around a vial is usually photographed from the front first.
Future<LabelScan> scanLabels(LabelReader reader, List<File> photos, {DateTime? now}) async =>
    (await readLabels(reader, photos, now: now)).scan;

/// What was read from label photos: the details found, and the text each photo gave (the way
/// up that was used), so the person can see what the phone actually read.
typedef LabelReading = ({LabelScan scan, List<String> texts, List<String> problems});

/// [scanLabels], also returning the text read from each photo.
Future<LabelReading> readLabels(LabelReader reader, List<File> photos, {DateTime? now}) async {
  final scans = <LabelScan>[];
  final kept = <String>[];
  final problems = <String>[];
  var readAny = false;
  for (final photo in photos) {
    List<String> texts;
    try {
      texts = await reader.read(photo);
      readAny = true;
    } on LabelUnreadable catch (e) {
      if (e.reason != null) problems.add(e.reason!);
      continue;
    }
    LabelScan? best;
    String? bestText;
    for (final text in texts) {
      final scan = parseLabel(text, now: now);
      // On a tie, the reading with more text is the one the right way up.
      final more = best == null || scan.foundNames.length > best.foundNames.length;
      final tie = best != null && scan.foundNames.length == best.foundNames.length;
      if (more || (tie && text.trim().length > bestText!.trim().length)) {
        best = scan;
        bestText = text;
      }
    }
    if (best != null) scans.add(best);
    if (bestText != null && bestText.trim().isNotEmpty) kept.add(bestText.trim());
  }
  if (!readAny && photos.isNotEmpty) throw LabelUnreadable(problems.isEmpty ? null : problems.join('\n'));
  return (scan: mergeScans(scans), texts: kept, problems: problems);
}

LabelScan mergeScans(List<LabelScan> scans) {
  T? first<T>(T? Function(LabelScan s) pick) {
    for (final s in scans) {
      final v = pick(s);
      if (v != null) return v;
    }
    return null;
  }

  // The strength and its "per mL" belong together, so they come from the same photo.
  final strength = scans.where((s) => s.strengthMg != null).firstOrNull;
  final dose = scans.where((s) => s.doseAmount != null).firstOrNull;
  final additives = <String, Additive>{
    for (final s in scans.reversed)
      for (final a in s.additives) a.name: a,
  };
  return LabelScan(
    drug: first((s) => s.drug),
    strengthMg: strength?.strengthMg,
    strengthPerMl: strength?.strengthPerMl,
    volumeMl: first((s) => s.volumeMl),
    additives: additives.values.toList(),
    lot: first((s) => s.lot),
    useBy: first((s) => s.useBy),
    pharmacy: first((s) => s.pharmacy),
    doseAmount: dose?.doseAmount,
    doseUnit: dose?.doseUnit,
  );
}

/// Tests override this with a fake.
final labelReaderProvider = Provider<LabelReader>((ref) => DeviceLabelReader());
