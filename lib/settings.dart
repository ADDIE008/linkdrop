/// The user's choices, kept in a file.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Whether the app is drawn dark; the whole app listens.
final appDark = ValueNotifier<bool>(false);

class Settings {
  /// Without a [file] the choices last only while the app is open.
  Settings([this._file]) {
    final file = _file;
    if (file == null || !file.existsSync()) return;
    try {
      final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      name = json['name'] as String?;
      folder = json['folder'] as String?;
      notifications = json['notifications'] as bool? ?? true;
      autoAccept = json['autoAccept'] as bool? ?? true;
      dark = json['dark'] as bool? ?? false;
    } catch (_) {
      // A damaged file just means the defaults.
    }
  }

  final File? _file;

  /// What the other device calls this one.
  String? name;

  /// Where the PC saves received files.
  String? folder;
  bool notifications = true;

  /// Whether the phone downloads files without being asked.
  bool autoAccept = true;
  bool dark = false;

  void save() {
    appDark.value = dark;
    final file = _file;
    if (file == null) return;
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      jsonEncode({
        'name': name,
        'folder': folder,
        'notifications': notifications,
        'autoAccept': autoAccept,
        'dark': dark,
      }),
    );
  }
}
