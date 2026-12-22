/// The phone's side of file transfer.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'chat_log.dart';
import 'files.dart';
import 'link.dart';

/// Stops one transfer from outside.
class Cancel {
  bool cancelled = false;
  HttpClient? _client;

  void cancel() {
    cancelled = true;
    _client?.close(force: true);
  }
}

/// A transfer that moves nothing for this long has lost its connection.
const Duration _stall = Duration(seconds: 30);

/// Sends [message]'s file, continuing from whatever the PC already has.
Future<void> uploadFile(
  Pairing pairing,
  ChatMessage message, {
  required void Function(double) onProgress,
  Cancel? cancel,
}) => _run(pairing, cancel, (client, touch) async {
  final file = File(message.path!);
  final size = message.size!;
  message.sha256 ??= await hashFile(file.path);

  final ask = await client.getUrl(_uri(pairing, '${message.id}/offset'));
  _authorise(ask, pairing);
  final answer = await ask.close();
  final reply = await utf8.decodeStream(answer);
  _check(answer.statusCode);
  final offset = (jsonDecode(reply) as Map)['offset'] as int;
  if (offset > size) throw LinkException('The file changed. Send it again.');

  final request = await client.putUrl(
    _uri(pairing, message.id, {'offset': '$offset'}),
  );
  _authorise(request, pairing);
  request.headers
    ..set('x-name', Uri.encodeComponent(message.text))
    ..set('x-size', '$size')
    ..set('x-sha256', message.sha256!);
  request.contentLength = size - offset;
  var sent = offset;
  await request.addStream(
    file.openRead(offset).map((chunk) {
      touch();
      sent += chunk.length;
      onProgress(size == 0 ? 1 : sent / size);
      return chunk;
    }),
  );
  touch();
  final response = await request.close();
  await response.drain<void>();
  _check(response.statusCode);
});

/// Fetches [message]'s file into [partial], resuming if part is there.
/// Returns only once the checksum matches.
Future<void> downloadFile(
  Pairing pairing,
  ChatMessage message,
  File partial, {
  required void Function(double) onProgress,
  Cancel? cancel,
}) => _run(pairing, cancel, (client, touch) async {
  final size = message.size!;
  partial.parent.createSync(recursive: true);
  var have = partial.existsSync() ? partial.lengthSync() : 0;
  if (have > size) have = 0;

  if (have < size || !partial.existsSync()) {
    final request = await client.getUrl(_uri(pairing, message.id));
    _authorise(request, pairing);
    if (have > 0) {
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
    }
    final response = await request.close();
    _check(response.statusCode);
    // A full reply means start over, even if part was already here.
    if (response.statusCode != HttpStatus.partialContent) have = 0;
    final sink = await partial.open(
      mode: have == 0 ? FileMode.write : FileMode.append,
    );
    try {
      await for (final chunk in response) {
        touch();
        have += chunk.length;
        if (have > size) throw LinkException('The file changed on the PC.');
        await sink.writeFrom(chunk);
        onProgress(size == 0 ? 1 : have / size);
      }
    } finally {
      await sink.close();
    }
    if (have != size) {
      throw LinkException(
        'The transfer was interrupted.',
        connectionLost: true,
      );
    }
  }

  if (message.sha256 != null &&
      await hashFile(partial.path) != message.sha256) {
    partial.deleteSync();
    throw LinkException('The file arrived damaged. Try again.');
  }
});

Uri _uri(Pairing pairing, String path, [Map<String, String>? query]) => Uri(
  scheme: 'https',
  host: pairing.host,
  port: pairing.port,
  path: '/files/$path',
  queryParameters: query,
);

void _authorise(HttpClientRequest request, Pairing pairing) {
  request.followRedirects = false;
  request.headers.set(
    HttpHeaders.authorizationHeader,
    'Bearer ${pairing.token}',
  );
}

void _check(int status) {
  switch (status) {
    case HttpStatus.ok || HttpStatus.partialContent:
      return;
    case HttpStatus.unauthorized:
      throw LinkException(
        'The PC no longer trusts this phone. Pair again.',
        unpaired: true,
      );
    case HttpStatus.gone:
      throw LinkException('The transfer was cancelled or the file is gone.');
    case HttpStatus.unprocessableEntity:
      throw LinkException('The file arrived damaged. Try again.');
    default:
      throw LinkException('The transfer failed ($status).');
  }
}

Future<void> _run(
  Pairing pairing,
  Cancel? cancel,
  Future<void> Function(HttpClient client, void Function() touch) body,
) async {
  final client = pinnedClient(pairing.fingerprint);
  cancel?._client = client;
  Timer? watchdog;
  void touch() {
    watchdog?.cancel();
    watchdog = Timer(_stall, () => client.close(force: true));
  }

  try {
    if (cancel?.cancelled ?? false) throw LinkException('Cancelled.');
    touch();
    await body(client, touch);
  } on LinkException {
    rethrow;
  } on FileSystemException catch (error) {
    throw LinkException('Could not read or write the file: ${error.message}');
  } on Exception {
    final cancelled = cancel?.cancelled ?? false;
    throw LinkException(
      cancelled
          ? 'Cancelled.'
          : 'The connection was lost. It will continue where it stopped.',
      connectionLost: !cancelled,
    );
  } finally {
    watchdog?.cancel();
    client.close(force: true);
  }
}
