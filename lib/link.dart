/// Networking. The PC serves HTTPS; a phone pairs once, then sends text and
/// keeps asking for messages the PC has for it.
///
/// The app trusts exactly one certificate, whose fingerprint arrives in the
/// pairing link. A browser cannot do that check and shows a warning instead.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'chat_log.dart';
import 'files.dart';
import 'identity.dart';
import 'server_files.dart';
import 'web_page.dart';

const int linkPort = 53317;
const int maxMessageLength = 4000;
const Duration linkTimeout = Duration(seconds: 8);
const Duration codeLifetime = Duration(minutes: 2);

/// How long the PC holds a phone's request open while it has nothing to send.
const Duration inboxWait = Duration(seconds: 20);
const int _maxBodyBytes = 64 * 1024;
const int _maxWrongCodes = 10;
const int _inboxBatch = 100;
final _messageId = RegExp(r'^[0-9a-f]{32}$');
final _fileRoute = RegExp(
  r'^(GET|PUT|POST) /files/([0-9a-f]{32})(/offset|/ticket)?$',
);

/// What the QR code holds.
class PairingLink {
  PairingLink({
    required this.host,
    required this.port,
    required this.code,
    required this.fingerprint,
  });

  final String host;
  final int port;
  final String code;
  final String fingerprint;

  // Everything secret is after the #, which browsers do not send.
  @override
  String toString() => 'https://$host:$port/#code=$code&fp=$fingerprint';

  static PairingLink? tryParse(String text) {
    final uri = Uri.tryParse(text.trim());
    if (uri == null || uri.scheme != 'https' || !uri.hasPort) return null;
    if (InternetAddress.tryParse(uri.host) == null) return null;
    final Map<String, String> values;
    try {
      values = Uri.splitQueryString(uri.fragment);
    } catch (_) {
      return null;
    }
    final code = values['code'] ?? '';
    final fingerprint = values['fp'] ?? '';
    if (!_messageId.hasMatch(code) ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(fingerprint)) {
      return null;
    }
    return PairingLink(
      host: uri.host,
      port: uri.port,
      code: code,
      fingerprint: fingerprint,
    );
  }
}

/// Runs on the PC.
class LinkServer {
  LinkServer({
    required this.identity,
    required this.devices,
    required this.chats,
    this.onPaired,
    this.onReceived,
    this.onRenamed,
    this.pcName = 'My PC',
    this.wait = inboxWait,
    Directory? saveDirectory,
    Progress? onProgress,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
    files = ServerFiles(
      chats: chats,
      saveDirectory:
          saveDirectory ?? Directory('${Directory.systemTemp.path}/LinkDrop'),
      onProgress: onProgress ?? (_, _) {},
      onReceived: (key, message) => onReceived?.call(key, message),
      now: _now,
    );
  }

  late final ServerFiles files;

  final PcIdentity identity;
  final TrustedDevices devices;
  final ChatLogs chats;
  final void Function(String name, String key)? onPaired;
  String pcName;

  /// A message or file has arrived from a phone.
  final void Function(String key, ChatMessage message)? onReceived;
  final void Function()? onRenamed;
  final Duration wait;
  final DateTime Function() _now;

  HttpServer? _server;
  String? _code;
  DateTime _codeExpires = DateTime(0);
  int _wrongCodes = 0;
  final Map<String, DateTime> _lastSeen = {};
  Completer<void> _stopped = Completer<void>();

  Future<int> start({int port = linkPort, InternetAddress? address}) async {
    final context = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(identity.certificatePem))
      ..usePrivateKeyBytes(utf8.encode(identity.keyPem));
    final server = await HttpServer.bindSecure(
      address ?? InternetAddress.anyIPv4,
      port,
      context,
    );
    _server = server;
    _stopped = Completer<void>();
    server.listen((request) async {
      try {
        await _handle(request);
      } catch (_) {
        // A phone that drops mid-request must not stop the server.
        try {
          await request.response.close();
        } catch (_) {}
      }
    }, onError: (_) {});
    return server.port;
  }

  Future<void> stop() async {
    if (!_stopped.isCompleted) _stopped.complete();
    await _server?.close(force: true);
    _server = null;
  }

  /// A fresh single-use code. Any earlier one stops working.
  String newCode() {
    _wrongCodes = 0;
    _codeExpires = _now().add(codeLifetime);
    return _code = randomHex(16);
  }

  /// How long the current code still works, or zero.
  Duration get codeTimeLeft {
    if (_code == null) return Duration.zero;
    final left = _codeExpires.difference(_now());
    return left.isNegative ? Duration.zero : left;
  }

  /// Whether the phone has been asking for messages just now.
  bool isOnline(String key) {
    final seen = _lastSeen[key];
    return seen != null &&
        _now().difference(seen) < wait + const Duration(seconds: 5);
  }

  /// Queues a message; it is marked delivered once the phone confirms it.
  void send(String key, String text) {
    chats.of(key).add(ChatMessage.outgoing(text, MessageStatus.sent));
  }

  /// Queues a file from the PC. The phone fetches it when it is ready.
  Future<void> sendFile(String key, String path) async {
    final log = chats.of(key);
    final message = ChatMessage.outgoing(
      baseName(path),
      MessageStatus.sending,
      size: await File(path).length(),
      path: path,
    );
    log.add(message);
    await _prepare(log, message);
  }

  /// Offers a failed or cancelled file again.
  Future<void> retry(String key, ChatMessage message) async {
    final log = chats.of(key);
    log.change(message, (m) => m.status = MessageStatus.sending);
    await _prepare(log, message);
  }

  /// Works out the checksum the phone will verify, then releases the file.
  Future<void> _prepare(ChatLog log, ChatMessage message) async {
    try {
      final hash = await hashFile(message.path!);
      // It may have been cancelled while the checksum was being worked out.
      if (log.find(message.id, mine: true)?.status != MessageStatus.sending) {
        return;
      }
      log.change(message, (m) {
        m.sha256 = hash;
        m.status = MessageStatus.sent;
      });
    } on Exception {
      log.change(message, (m) => m.status = MessageStatus.failed);
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final route = '${request.method} ${request.uri.path}';
    if (route == 'GET /') {
      request.response.headers.contentType = ContentType.html;
      request.response.write(webPage(maxMessageLength));
      return request.response.close();
    }
    const routes = {
      'POST /pair',
      'POST /send',
      'POST /name',
      'GET /inbox',
      'POST /ack',
    };
    final file = _fileRoute.firstMatch(route);
    if (!routes.contains(route) && file == null) {
      return _reply(request, HttpStatus.notFound);
    }

    // Browsers send Origin. Refuse other websites that try to post here.
    final origin = request.headers.value('origin');
    if (origin != null &&
        Uri.tryParse(origin)?.authority != request.headers.value('host')) {
      return _reply(request, HttpStatus.forbidden);
    }
    if (route == 'POST /pair') return _pair(request);

    final header = request.headers.value('authorization') ?? '';
    var key = header.startsWith('Bearer ')
        ? devices.keyFor(header.substring(7))
        : null;
    // A browser download carries a short-lived ticket instead.
    final ticket = request.uri.queryParameters['ticket'];
    if (key == null && ticket != null && file != null) {
      if (file.group(1) == 'GET' && file.group(3) == null) {
        final holder = files.keyForTicket(ticket, file.group(2)!);
        if (devices.all.any((device) => device.key == holder)) key = holder;
      }
    }
    if (key == null) return _reply(request, HttpStatus.unauthorized);
    _lastSeen[key] = _now();

    if (file != null) return _handleFile(request, key, file);
    return switch (route) {
      'POST /send' => _receive(request, key),
      'GET /inbox' => _inbox(request, key),
      'POST /name' => _rename(request, key),
      _ => _ack(request, key),
    };
  }

  Future<void> _pair(HttpRequest request) async {
    final body = await _readJson(request);
    final code = body?['code'];
    if (_code == null || codeTimeLeft == Duration.zero || code != _code) {
      if (++_wrongCodes >= _maxWrongCodes) _code = null;
      return _reply(request, HttpStatus.forbidden);
    }
    _code = null;
    final name = _deviceName(body?['name']);
    final token = devices.add(name);
    onPaired?.call(name, devices.keyFor(token)!);
    return _reply(request, HttpStatus.ok, {'token': token, 'pc': pcName});
  }

  String _deviceName(Object? given) {
    var name = '${given ?? ''}'.trim();
    if (name.isEmpty) name = 'Phone';
    return name.length > 40 ? name.substring(0, 40) : name;
  }

  Future<void> _rename(HttpRequest request, String key) async {
    final body = await _readJson(request);
    devices.rename(key, _deviceName(body?['name']));
    onRenamed?.call();
    return _reply(request, HttpStatus.ok);
  }

  Future<void> _receive(HttpRequest request, String key) async {
    final body = await _readJson(request);
    final id = body?['id'];
    final text = body?['text'];
    if (id is! String || !_messageId.hasMatch(id)) {
      return _reply(request, HttpStatus.badRequest);
    }
    if (text is! String || text.isEmpty) {
      return _reply(request, HttpStatus.badRequest);
    }
    if (text.length > maxMessageLength) {
      return _reply(request, HttpStatus.requestEntityTooLarge);
    }
    final message = ChatMessage(
      id: id,
      text: text,
      mine: false,
      time: _now(),
      status: MessageStatus.received,
    );
    if (chats.of(key).add(message)) onReceived?.call(key, message);
    return _reply(request, HttpStatus.ok);
  }

  Future<void> _handleFile(
    HttpRequest request,
    String key,
    RegExpMatch route,
  ) async {
    final id = route.group(2)!;
    switch ((route.group(1), route.group(3))) {
      case ('GET', null):
        return files.download(request, key, id);
      case ('GET', '/offset'):
        return _reply(request, HttpStatus.ok, {
          'offset': files.received(key, id),
        });
      case ('PUT', null):
        final status = await files.upload(request, key, id);
        return _reply(request, status);
      case ('POST', '/ticket'):
        return _reply(request, HttpStatus.ok, {
          'ticket': files.ticket(key, id),
        });
      default:
        return _reply(request, HttpStatus.notFound);
    }
  }

  Future<void> _inbox(HttpRequest request, String key) async {
    final log = chats.of(key);
    // Files the phone is already fetching need not be announced again.
    final skip = (request.uri.queryParameters['skip'] ?? '').split(',').toSet();
    List<ChatMessage> pending() => log.messages
        .where(
          (m) =>
              m.mine && m.status == MessageStatus.sent && !skip.contains(m.id),
        )
        .take(_inboxBatch)
        .toList();

    if (pending().isEmpty && request.uri.queryParameters['wait'] != '0') {
      final changed = Completer<void>();
      final subscription = log.changes.listen((_) {
        if (!changed.isCompleted && pending().isNotEmpty) changed.complete();
      });
      await Future.any([changed.future, _stopped.future])
          .timeout(wait, onTimeout: () {});
      await subscription.cancel();
    }
    // The phone may have been forgotten while this request was waiting.
    if (!devices.all.any((device) => device.key == key)) {
      return _reply(request, HttpStatus.unauthorized);
    }
    _lastSeen[key] = _now();
    return _reply(request, HttpStatus.ok, {
      'messages': [
        for (final m in pending())
          {
            'id': m.id,
            'text': m.text,
            'time': m.time.millisecondsSinceEpoch,
            'size': ?m.size,
            'sha256': ?m.sha256,
          },
      ],
    });
  }

  Future<void> _ack(HttpRequest request, String key) async {
    final body = await _readJson(request);
    final ids = body?['ids'];
    if (ids is! List) return _reply(request, HttpStatus.badRequest);
    final log = chats.of(key);
    log.mark(ids.whereType<String>(), MessageStatus.delivered);
    // Files the phone gave up on.
    final failed = body?['failed'];
    if (failed is List) {
      log.mark(failed.whereType<String>(), MessageStatus.failed);
    }
    return _reply(request, HttpStatus.ok);
  }

  Future<Map<String, dynamic>?> _readJson(HttpRequest request) async {
    final bytes = <int>[];
    await for (final chunk in request) {
      bytes.addAll(chunk);
      if (bytes.length > _maxBodyBytes) return null;
    }
    try {
      final value = jsonDecode(utf8.decode(bytes));
      return value is Map<String, dynamic> ? value : null;
    } on FormatException {
      return null;
    }
  }

  Future<void> _reply(HttpRequest request, int status, [Object? body]) {
    request.response.statusCode = status;
    if (body != null) {
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(body));
    }
    return request.response.close();
  }
}

/// What a phone keeps after pairing.
class Pairing {
  Pairing({
    required this.host,
    required this.port,
    required this.fingerprint,
    required this.token,
    required this.pcName,
  });

  final String host;
  final int port;
  final String fingerprint;
  final String token;
  final String pcName;

  Pairing withHost(String host) => Pairing(
    host: host,
    port: port,
    fingerprint: fingerprint,
    token: token,
    pcName: pcName,
  );

  Map<String, dynamic> toJson() => {
    'host': host,
    'port': port,
    'fingerprint': fingerprint,
    'token': token,
    'pcName': pcName,
  };

  static Pairing fromJson(Map<String, dynamic> json) => Pairing(
    host: json['host'] as String,
    port: json['port'] as int,
    fingerprint: json['fingerprint'] as String,
    token: json['token'] as String,
    pcName: json['pcName'] as String,
  );
}

/// A failure with a message fit to show the user.
class LinkException implements Exception {
  LinkException(
    this.message, {
    this.unpaired = false,
    this.connectionLost = false,
  });

  /// Worth trying again by itself.
  final bool connectionLost;

  final String message;

  /// The PC no longer trusts this phone.
  final bool unpaired;

  @override
  String toString() => message;
}

LinkException _forgotten() => LinkException(
  'The PC no longer trusts this phone. Pair again.',
  unpaired: true,
);

/// Runs on the phone.
Future<Pairing> pairWith(PairingLink link, String deviceName) async {
  final (status, body) = await _request(
    'POST',
    link.host,
    link.port,
    link.fingerprint,
    '/pair',
    body: {'code': link.code, 'name': deviceName},
  );
  if (status == HttpStatus.forbidden) {
    throw LinkException(
      'That code has expired or was already used. Make a new one on the PC.',
    );
  }
  if (status != HttpStatus.ok) throw LinkException('Pairing failed ($status).');
  final reply = jsonDecode(body) as Map<String, dynamic>;
  return Pairing(
    host: link.host,
    port: link.port,
    fingerprint: link.fingerprint,
    token: reply['token'] as String,
    pcName: reply['pc'] as String,
  );
}

/// Runs on the phone. Completes only once the PC confirms delivery.
Future<void> sendMessage(Pairing pairing, ChatMessage message) async {
  final (status, _) = await _request(
    'POST',
    pairing.host,
    pairing.port,
    pairing.fingerprint,
    '/send',
    body: {'id': message.id, 'text': message.text},
    token: pairing.token,
  );
  if (status == HttpStatus.unauthorized) throw _forgotten();
  if (status != HttpStatus.ok) {
    throw LinkException('The PC refused the message ($status).');
  }
}

/// Runs on the phone. Waits a while for messages if the PC has none yet.
Future<List<ChatMessage>> fetchInbox(
  Pairing pairing, {
  bool wait = true,
  Iterable<String> skip = const [],
}) async {
  final (status, body) = await _request(
    'GET',
    pairing.host,
    pairing.port,
    pairing.fingerprint,
    '/inbox',
    query: {
      if (!wait) 'wait': '0',
      if (skip.isNotEmpty) 'skip': skip.take(50).join(','),
    },
    token: pairing.token,
    timeout: wait ? inboxWait + linkTimeout : linkTimeout,
  );
  if (status == HttpStatus.unauthorized) throw _forgotten();
  if (status != HttpStatus.ok) throw LinkException('PC error ($status).');
  final reply = jsonDecode(body) as Map<String, dynamic>;
  return [
    for (final m in reply['messages'] as List)
      ChatMessage(
        id: (m as Map)['id'] as String,
        text: m['text'] as String,
        mine: false,
        time: DateTime.fromMillisecondsSinceEpoch(m['time'] as int),
        status: m['size'] == null
            ? MessageStatus.received
            : MessageStatus.receiving,
        size: m['size'] as int?,
        sha256: m['sha256'] as String?,
      ),
  ];
}

/// Runs on the phone: changes the name the PC shows for it.
Future<void> renameDevice(Pairing pairing, String name) async {
  final (status, _) = await _request(
    'POST',
    pairing.host,
    pairing.port,
    pairing.fingerprint,
    '/name',
    body: {'name': name},
    token: pairing.token,
  );
  if (status == HttpStatus.unauthorized) throw _forgotten();
}

/// Runs on the phone, after the messages are safely saved.
Future<void> acknowledge(
  Pairing pairing,
  List<ChatMessage> messages, {
  List<ChatMessage> failed = const [],
}) async {
  final (status, _) = await _request(
    'POST',
    pairing.host,
    pairing.port,
    pairing.fingerprint,
    '/ack',
    body: {
      'ids': [for (final m in messages) m.id],
      'failed': [for (final m in failed) m.id],
    },
    token: pairing.token,
  );
  if (status == HttpStatus.unauthorized) throw _forgotten();
}

/// A client that accepts only the certificate with this fingerprint.
HttpClient pinnedClient(String fingerprint) =>
    // No built-in trust, so every certificate is checked against ours.
    HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..connectionTimeout = linkTimeout
      ..badCertificateCallback = (certificate, _, _) =>
          sha256.convert(certificate.der).toString() == fingerprint;

Future<(int, String)> _request(
  String method,
  String host,
  int port,
  String fingerprint,
  String path, {
  Map<String, String>? query,
  Object? body,
  String? token,
  Duration timeout = linkTimeout,
}) async {
  final client = pinnedClient(fingerprint);

  Future<(int, String)> exchange() async {
    final uri = Uri(
      scheme: 'https',
      host: host,
      port: port,
      path: path,
      queryParameters: query,
    );
    final request = await client.openUrl(method, uri);
    request.followRedirects = false;
    if (token != null) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    }
    final response = await request.close();
    return (response.statusCode, await utf8.decodeStream(response));
  }

  try {
    return await exchange().timeout(timeout);
  } on HandshakeException {
    throw LinkException(
      'Could not verify the PC. It is not the one in the pairing code.',
    );
  } on Exception {
    throw LinkException(
      'Could not reach the PC. Check that LinkDrop is open on it and that both '
      'are on the same network.',
    );
  } finally {
    client.close(force: true);
  }
}

/// The addresses a phone might reach this PC on, most likely first.
Future<List<(String, String)>> localAddresses() async {
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
  );
  final found = [
    for (final interface in interfaces)
      for (final address in interface.addresses)
        if (!address.address.startsWith('169.254.'))
          (interface.name, address.address),
  ];
  int rank((String, String) entry) =>
      entry.$1.toLowerCase().contains('wi-fi') ? 0 : 1;
  found.sort((a, b) => rank(a) - rank(b));
  return found;
}
