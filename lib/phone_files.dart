/// The parts of Android the app needs: files, sharing and notifications.
library;

import 'dart:io';

import 'package:flutter/services.dart';

/// What another app handed over through the Share menu.
typedef Shared = ({String? text, List<String> files});

class PhoneFiles {
  static const _channel = MethodChannel('linkdrop/files');

  /// Copies of the files the user picked, in the app's private storage.
  Future<List<String>> pick() async =>
      await _channel.invokeListMethod<String>('pickFiles') ?? [];

  /// Where a download collects until it is complete.
  Future<File> partial(String id) async {
    final directory = await _channel.invokeMethod<String>('filesDir');
    return File('$directory/partial/$id');
  }

  /// Moves a finished download to Downloads/LinkDrop.
  Future<String> save(File file, String name) async =>
      (await _channel.invokeMethod<String>('saveToDownloads', {
        'path': file.path,
        'name': name,
      }))!;

  Future<bool> open(String location) async =>
      await _channel.invokeMethod<bool>('openFile', {'location': location}) ??
      false;

  /// Calls [handler] when something is shared while the app is already open.
  void onShared(void Function()? handler) {
    _channel.setMethodCallHandler(
      handler == null
          ? null
          : (call) async {
              if (call.method == 'shared') handler();
            },
    );
  }

  Future<Shared?> takeShared() async {
    final found = await _channel.invokeMapMethod<String, Object?>('takeShared');
    if (found == null) return null;
    return (
      text: found['text'] as String?,
      files: (found['files']! as List).cast<String>(),
    );
  }

  /// Stays connected to the PC while the app is out of sight.
  Future<void> setBackground(bool on, String pcName) =>
      _channel.invokeMethod<void>('setBackground', {'on': on, 'name': pcName});

  /// Shows a notification if the app is not on screen.
  Future<void> notify(String title, String text) =>
      _channel.invokeMethod<void>('notify', {'title': title, 'text': text});
}
