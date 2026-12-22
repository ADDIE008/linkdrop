/// Small helpers for the files being transferred.
library;

import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';

/// SHA-256 of a whole file, worked out away from the screen's thread.
Future<String> hashFile(String path) => Isolate.run(
  () async => (await sha256.bind(File(path).openRead()).first).toString(),
);

/// A name from another device, made safe to create on Windows and Android.
String safeFileName(String name) {
  var safe = name
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
      .replaceAll(RegExp(r'[. ]+$'), '')
      .trim();
  if (safe.isEmpty) return 'file';
  final reserved = RegExp(
    r'^(con|prn|aux|nul|com\d|lpt\d)(\..*)?$',
    caseSensitive: false,
  );
  if (reserved.hasMatch(safe)) safe = '_$safe';
  if (safe.length > 150) {
    final dot = safe.lastIndexOf('.');
    final extension = dot > 0 && safe.length - dot <= 12
        ? safe.substring(dot)
        : '';
    safe = safe.substring(0, 150 - extension.length) + extension;
  }
  return safe;
}

/// A path in [directory] that no existing file has.
String freePath(Directory directory, String name) {
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final extension = dot > 0 ? name.substring(dot) : '';
  var path = '${directory.path}${Platform.pathSeparator}$name';
  for (var n = 2; File(path).existsSync(); n++) {
    path = '${directory.path}${Platform.pathSeparator}$stem ($n)$extension';
  }
  return path;
}

String baseName(String path) => path.split(RegExp(r'[/\\]')).last;

String readableSize(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(unit == 0 ? 0 : 1)} ${units[unit]}';
}
