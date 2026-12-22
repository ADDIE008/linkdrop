/// One conversation, kept in a file.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'identity.dart';

enum MessageStatus {
  /// Being prepared or uploaded by this device.
  sending,

  /// Waiting for the other device to collect it.
  sent,
  delivered,
  failed,

  /// A file still arriving.
  receiving,
  received,
}

class ChatMessage {
  ChatMessage({
    required this.id,
    required this.text,
    required this.mine,
    required this.time,
    required this.status,
    this.size,
    this.sha256,
    this.path,
  });

  /// A new message written on this device.
  ChatMessage.outgoing(this.text, this.status, {this.size, this.path})
    : id = randomHex(16),
      mine = true,
      time = DateTime.now();

  final String id;

  /// The message, or the file's name.
  final String text;
  final bool mine;
  final DateTime time;
  MessageStatus status;

  /// The file's length in bytes; null for a text message.
  final int? size;
  String? sha256;

  /// Where this device keeps the file, if it still has it.
  String? path;

  bool get isFile => size != null;

  Map<String, dynamic> toJson() => {
    'id': id,
    'text': text,
    'mine': mine,
    'time': time.millisecondsSinceEpoch,
    'status': status.name,
    'size': ?size,
    'sha256': ?sha256,
    'path': ?path,
  };

  static ChatMessage fromJson(Map<String, dynamic> json) => ChatMessage(
    id: json['id'] as String,
    text: json['text'] as String,
    mine: json['mine'] as bool,
    time: DateTime.fromMillisecondsSinceEpoch(json['time'] as int),
    status: MessageStatus.values.byName(json['status'] as String),
    size: json['size'] as int?,
    sha256: json['sha256'] as String?,
    path: json['path'] as String?,
  );
}

class ChatLog {
  /// Without a [file] the history lasts only while the app is open.
  ChatLog([this._file]) {
    final file = _file;
    if (file == null || !file.existsSync()) return;
    try {
      for (final entry in jsonDecode(file.readAsStringSync()) as List) {
        _messages.add(ChatMessage.fromJson(entry as Map<String, dynamic>));
      }
    } catch (_) {
      // Keep the damaged file for recovery instead of writing over it.
      file.renameSync('${file.path}.damaged');
      _messages.clear();
    }
  }

  static const int limit = 2000;

  final File? _file;
  final List<ChatMessage> _messages = [];
  final _changes = StreamController<void>.broadcast();

  List<ChatMessage> get messages => List.unmodifiable(_messages);
  Stream<void> get changes => _changes.stream;

  ChatMessage? find(String id, {required bool mine}) {
    for (final message in _messages) {
      if (message.id == id && message.mine == mine) return message;
    }
    return null;
  }

  /// Adds [message] unless it is already here, as after a retry.
  bool add(ChatMessage message) {
    if (find(message.id, mine: message.mine) != null) return false;
    _messages.add(message);
    if (_messages.length > limit) _messages.removeAt(0);
    _save();
    return true;
  }

  /// Applies [edit] to one message, if it is still here, and saves.
  void change(ChatMessage message, void Function(ChatMessage) edit) {
    final kept = find(message.id, mine: message.mine);
    if (kept == null) return;
    edit(kept);
    _save();
  }

  /// Changes the status of messages written on this device.
  void mark(Iterable<String> ids, MessageStatus status) {
    final wanted = ids.toSet();
    var changed = false;
    for (final message in _messages) {
      if (message.mine &&
          wanted.contains(message.id) &&
          message.status != status) {
        message.status = status;
        changed = true;
      }
    }
    if (changed) _save();
  }

  /// Marks transfers that closing the app cut off, so they can be retried.
  void failInterrupted() {
    var changed = false;
    for (final message in _messages) {
      if (message.status == MessageStatus.sending ||
          (message.status == MessageStatus.receiving && !message.mine)) {
        message.status = MessageStatus.failed;
        changed = true;
      }
    }
    if (changed) _save();
  }

  void delete() {
    _messages.clear();
    final file = _file;
    if (file != null && file.existsSync()) file.deleteSync();
    _changes.add(null);
  }

  void _save() {
    final file = _file;
    if (file != null) {
      file.parent.createSync(recursive: true);
      // Write aside first, so a crash cannot leave half a history.
      final draft = File('${file.path}.new');
      draft.writeAsStringSync(
        jsonEncode([for (final m in _messages) m.toJson()]),
      );
      draft.renameSync(file.path);
    }
    _changes.add(null);
  }
}

/// The PC's conversations, one for each paired phone.
class ChatLogs {
  ChatLogs([this._directory]);

  final Directory? _directory;
  final Map<String, ChatLog> _logs = {};

  ChatLog of(String key) => _logs[key] ??= ChatLog(
    _directory == null ? null : File('${_directory.path}/$key.json'),
  )..failInterrupted();

  void delete(String key) {
    of(key).delete();
    _logs.remove(key);
  }
}
