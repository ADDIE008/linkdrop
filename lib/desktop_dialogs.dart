/// Windows dialogs, drops and notifications, provided by the runner
/// (see flutter_window.cpp).
library;

import 'dart:io';

import 'package:flutter/services.dart';

const _channel = MethodChannel('linkdrop/dialogs');

/// The files the user chose; empty if they cancelled.
Future<List<String>> pickFiles() async =>
    await _channel.invokeListMethod<String>('pickFiles') ?? [];

Future<String?> pickFolder() async {
  final chosen = await _channel.invokeListMethod<String>('pickFolder');
  return chosen == null || chosen.isEmpty ? null : chosen.first;
}

/// Opens Explorer with the file selected.
Future<void> showInFolder(String path) =>
    Process.start('explorer.exe', ['/select,', path.replaceAll('/', r'\')]);

/// Calls [handler] with files dragged onto the window.
void onFilesDropped(void Function(List<String> paths)? handler) {
  _channel.setMethodCallHandler(
    handler == null
        ? null
        : (call) async {
            if (call.method == 'dropped') {
              handler((call.arguments as List).cast<String>());
            }
          },
  );
}

/// Shows a notification if the window is not in front.
Future<void> notifyDesktop(String title, String text) =>
    _channel.invokeMethod<void>('notify', {'title': title, 'text': text});
