/// The PC's side of file transfer.
///
/// A phone uploads with PUT, asking first how much already arrived. It
/// downloads with GET and a Range header. Both can resume.
library;

import 'dart:io';

import 'chat_log.dart';
import 'files.dart';
import 'identity.dart';

typedef Progress = void Function(String id, double? fraction);

class ServerFiles {
  ServerFiles({
    required this.chats,
    required this.saveDirectory,
    required this.onProgress,
    required this.onReceived,
    required this.now,
  });

  final ChatLogs chats;
  Directory saveDirectory;
  final Progress onProgress;
  final void Function(String key, ChatMessage message) onReceived;
  final DateTime Function() now;

  final Set<String> _arriving = {};
  final Set<String> _cancelled = {};
  final Map<String, (String, String, DateTime)> _tickets = {};

  File _partial(String key, String id) =>
      File('${saveDirectory.path}/.partial/${key.substring(0, 16)}-$id.part');

  /// Stops a transfer in either direction.
  void cancel(String key, ChatMessage message) {
    if (!message.mine && _arriving.contains(message.id)) {
      _cancelled.add(message.id);
    }
    chats.of(key).change(message, (m) => m.status = MessageStatus.failed);
    onProgress(message.id, null);
  }

  /// Lets a browser download one file with a plain link.
  String ticket(String key, String id) {
    final ticket = randomHex(24);
    _tickets[ticket] = (key, id, now().add(const Duration(minutes: 2)));
    return ticket;
  }

  /// The phone a ticket belongs to, if it is still good for [id].
  String? keyForTicket(String ticket, String id) {
    final found = _tickets[ticket];
    if (found == null || found.$2 != id || now().isAfter(found.$3)) return null;
    return found.$1;
  }

  /// How much of an upload is already here.
  int received(String key, String id) {
    final done = chats.of(key).find(id, mine: false);
    if (done?.status == MessageStatus.received) return done!.size!;
    final partial = _partial(key, id);
    return partial.existsSync() ? partial.lengthSync() : 0;
  }

  /// Takes an upload and returns the HTTP status for it.
  Future<int> upload(HttpRequest request, String key, String id) async {
    final size = int.tryParse(request.headers.value('x-size') ?? '');
    final offset = int.tryParse(request.uri.queryParameters['offset'] ?? '0');
    final hash = request.headers.value('x-sha256');
    final String name;
    try {
      name = safeFileName(
        Uri.decodeComponent(request.headers.value('x-name') ?? ''),
      );
    } on ArgumentError {
      return HttpStatus.badRequest;
    }
    if (size == null || size < 0 || offset == null) {
      return HttpStatus.badRequest;
    }

    final log = chats.of(key);
    var message = log.find(id, mine: false);
    // A retry after the reply was lost: the file is already here.
    if (message?.status == MessageStatus.received) return HttpStatus.ok;
    if (offset != received(key, id)) return HttpStatus.conflict;
    if (!_arriving.add(id)) return HttpStatus.conflict;
    _cancelled.remove(id);
    // Fixed now, in case the user changes the folder during the upload.
    final directory = saveDirectory;
    final partial = _partial(key, id);
    try {
      if (message == null) {
        message = ChatMessage(
          id: id,
          text: name,
          mine: false,
          time: now(),
          status: MessageStatus.receiving,
          size: size,
        );
        log.add(message);
      } else {
        log.change(message, (m) => m.status = MessageStatus.receiving);
      }
      final result = await _store(request, partial, id, offset, size);
      if (result != HttpStatus.ok) {
        log.change(message, (m) => m.status = MessageStatus.failed);
        return result;
      }
      if (hash != null && await hashFile(partial.path) != hash) {
        partial.deleteSync();
        log.change(message, (m) => m.status = MessageStatus.failed);
        return HttpStatus.unprocessableEntity;
      }
      directory.createSync(recursive: true);
      final saved = partial.renameSync(freePath(directory, name));
      log.change(message, (m) {
        m.status = MessageStatus.received;
        m.path = saved.path;
      });
      onReceived(key, message);
      return HttpStatus.ok;
    } catch (_) {
      final kept = message;
      if (kept != null) {
        log.change(kept, (m) => m.status = MessageStatus.failed);
      }
      rethrow;
    } finally {
      _arriving.remove(id);
      onProgress(id, null);
    }
  }

  Future<int> _store(
    HttpRequest request,
    File partial,
    String id,
    int offset,
    int size,
  ) async {
    partial.parent.createSync(recursive: true);
    final sink = await partial.open(
      mode: offset == 0 ? FileMode.write : FileMode.append,
    );
    var total = offset;
    var shown = 0;
    try {
      await for (final chunk in request) {
        if (_cancelled.remove(id)) return HttpStatus.gone;
        total += chunk.length;
        if (total > size) return HttpStatus.badRequest;
        await sink.writeFrom(chunk);
        // Redraw about every hundredth, not for every packet.
        final step = size == 0 ? 0 : total * 100 ~/ size;
        if (step != shown) {
          shown = step;
          onProgress(id, step / 100);
        }
      }
    } finally {
      await sink.close();
    }
    return total == size ? HttpStatus.ok : HttpStatus.badRequest;
  }

  /// Sends a file to the phone, from where its Range header asks.
  Future<void> download(HttpRequest request, String key, String id) async {
    final response = request.response;
    final message = chats.of(key).find(id, mine: true);
    final path = message?.path;
    final wanted =
        message != null &&
        (message.status == MessageStatus.sent ||
            message.status == MessageStatus.delivered);
    if (!wanted || path == null) {
      response.statusCode = HttpStatus.gone;
      return response.close();
    }
    final file = File(path);
    final size = message.size!;
    if (!file.existsSync() || file.lengthSync() != size) {
      chats.of(key).change(message, (m) => m.status = MessageStatus.failed);
      response.statusCode = HttpStatus.gone;
      return response.close();
    }
    final range = RegExp(r'^bytes=(\d+)-$')
        .firstMatch(request.headers.value(HttpHeaders.rangeHeader) ?? '');
    var start = int.tryParse(range?.group(1) ?? '') ?? 0;
    if (start >= size) start = 0;
    if (start > 0) {
      response.statusCode = HttpStatus.partialContent;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-${size - 1}/$size',
      );
    }
    response.headers.contentType = ContentType.binary;
    response.headers.set(
      'content-disposition',
      "attachment; filename*=UTF-8''${Uri.encodeComponent(message.text)}",
    );
    response.contentLength = size - start;
    var sent = start;
    var shown = 0;
    try {
      await response.addStream(
        file.openRead(start).map((chunk) {
          if (message.status == MessageStatus.failed) {
            throw const FileSystemException('Cancelled');
          }
          sent += chunk.length;
          final step = sent * 100 ~/ size;
          if (step != shown) {
            shown = step;
            onProgress(id, step / 100);
          }
          return chunk;
        }),
      );
      await response.close();
    } finally {
      onProgress(id, null);
    }
  }
}
