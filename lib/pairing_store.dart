/// Where the phone keeps its pairing and history between launches.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'link.dart';

abstract class PairingStore {
  Future<Pairing?> load();
  Future<void> save(Pairing pairing);
  Future<void> clear();

  /// Where the chat history goes, or null to keep it in memory only.
  Future<File?> historyFile();

  /// Where the settings go, or null to keep them in memory only.
  Future<File?> settingsFile();
}

/// Files in the app's private storage, which other apps cannot read.
class FilePairingStore implements PairingStore {
  static const _channel = MethodChannel('linkdrop/files');

  Future<File> _file(String name) async {
    final directory = await _channel.invokeMethod<String>('filesDir');
    return File('$directory/$name');
  }

  @override
  Future<Pairing?> load() async {
    try {
      final file = await _file('pairing.json');
      if (!await file.exists()) return null;
      final json = jsonDecode(await file.readAsString());
      return Pairing.fromJson(json as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> save(Pairing pairing) async {
    final file = await _file('pairing.json');
    await file.writeAsString(jsonEncode(pairing.toJson()));
  }

  @override
  Future<void> clear() async {
    final file = await _file('pairing.json');
    if (await file.exists()) await file.delete();
  }

  @override
  Future<File?> historyFile() => _file('history.json');

  @override
  Future<File?> settingsFile() => _file('settings.json');
}
