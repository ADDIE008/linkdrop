import 'dart:convert';
import 'dart:io';

import 'package:basic_utils/basic_utils.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:linkdrop/chat_log.dart';
import 'package:linkdrop/files.dart';
import 'package:linkdrop/identity.dart';
import 'package:linkdrop/link.dart';
import 'package:linkdrop/settings.dart';
import 'package:linkdrop/transfer.dart';

void main() {
  late Directory folder;
  late PcIdentity identity;
  late TrustedDevices devices;
  late ChatLogs chats;
  late LinkServer server;
  final announced = <String>[];
  late int port;
  var now = DateTime(2026);

  setUpAll(() async {
    folder = Directory.systemTemp.createTempSync('linkdrop');
    identity = await PcIdentity.load(folder);
  });

  tearDownAll(() => folder.deleteSync(recursive: true));

  setUp(() async {
    announced.clear();
    final file = File('${folder.path}/devices.json');
    if (file.existsSync()) file.deleteSync();
    final history = Directory('${folder.path}/chats');
    if (history.existsSync()) history.deleteSync(recursive: true);
    devices = TrustedDevices(file);
    chats = ChatLogs(history);
    for (final name in ['saved', 'phone']) {
      final old = Directory('${folder.path}/$name');
      if (old.existsSync()) old.deleteSync(recursive: true);
      old.createSync();
    }
    server = LinkServer(
      identity: identity,
      devices: devices,
      chats: chats,
      pcName: 'Test PC',
      saveDirectory: Directory('${folder.path}/saved'),
      wait: const Duration(seconds: 2),
      onReceived: (key, message) => announced.add(message.text),
      now: () => now,
    );
    port = await server.start(port: 0, address: InternetAddress.loopbackIPv4);
  });

  tearDown(() => server.stop());

  PairingLink link({String? code, String? fingerprint}) => PairingLink(
    host: '127.0.0.1',
    port: port,
    code: code ?? server.newCode(),
    fingerprint: fingerprint ?? identity.fingerprint,
  );

  ChatMessage message(String text) =>
      ChatMessage.outgoing(text, MessageStatus.sending);

  String onlyKey() => devices.all.single.key;

  Matcher fails(String part) => throwsA(
    isA<LinkException>().having((e) => e.message, 'message', contains(part)),
  );

  /// A request that skips the app's certificate check, like a browser.
  Future<(int, String)> raw(
    String method,
    String path, {
    Map<String, String> headers = const {},
    String? body,
  }) async {
    final client = HttpClient()..badCertificateCallback = (_, _, _) => true;
    final request = await client.openUrl(
      method,
      Uri.parse('https://127.0.0.1:$port$path'),
    );
    headers.forEach(request.headers.set);
    if (body != null) request.write(body);
    final response = await request.close();
    final text = await utf8.decodeStream(response);
    client.close();
    return (response.statusCode, text);
  }

  group('pairing', () {
    test('a wrong code is refused', () async {
      server.newCode();

      await expectLater(
        pairWith(link(code: '0' * 32), 'Phone'),
        fails('expired'),
      );
      expect(devices.all, isEmpty);
    });

    test('a code works only once', () async {
      final once = link();
      await pairWith(once, 'First');

      await expectLater(pairWith(once, 'Second'), fails('already used'));
      expect(devices.all, hasLength(1));
    });

    test('a code expires', () async {
      final old = link();
      now = now.add(codeLifetime + const Duration(seconds: 1));

      await expectLater(pairWith(old, 'Late'), fails('expired'));
    });

    test('repeated guessing cancels the code', () async {
      final real = server.newCode();
      for (var i = 0; i < 10; i++) {
        await raw('POST', '/pair', body: '{"code":"wrong"}');
      }

      await expectLater(pairWith(link(code: real), 'Phone'), fails('expired'));
    });

    test('the app refuses a PC with another certificate', () async {
      await expectLater(
        pairWith(link(fingerprint: 'a' * 64), 'Phone'),
        fails('Could not verify'),
      );
      expect(devices.all, isEmpty);
    });

    test('a pairing link survives a round trip', () {
      final original = link();
      final parsed = PairingLink.tryParse(original.toString())!;

      expect(parsed.code, original.code);
      expect(parsed.fingerprint, original.fingerprint);
      expect(PairingLink.tryParse('https://example.com'), isNull);
    });

    test('the certificate meets what iPhones require', () {
      final certificate = X509Utils.x509CertificateFromPem(
        identity.certificatePem,
      ).tbsCertificate!;
      final validity = certificate.validity;

      expect(certificate.extensions!.subjectAlternativNames, isNotEmpty);
      expect(
        certificate.extensions!.extKeyUsage,
        contains(ExtendedKeyUsage.SERVER_AUTH),
      );
      expect(
        validity.notAfter.difference(validity.notBefore).inDays,
        lessThanOrEqualTo(825),
      );
    });

    test('trust survives restarting the PC app', () async {
      final pairing = await pairWith(link(), 'Phone');
      final reloaded = TrustedDevices(File('${folder.path}/devices.json'));
      final again = await PcIdentity.load(folder);

      expect(reloaded.nameFor(pairing.token), 'Phone');
      expect(again.fingerprint, identity.fingerprint);
    });
  });

  group('messages', () {
    test('phone to PC is kept in that phone\'s history', () async {
      final pairing = await pairWith(link(), 'Phone');
      await sendMessage(pairing, message('hello'));

      final saved = ChatLogs(Directory('${folder.path}/chats')).of(onlyKey());
      expect(saved.messages.single.text, 'hello');
      expect(saved.messages.single.mine, isFalse);
    });

    test('sending the same message again adds it once', () async {
      final pairing = await pairWith(link(), 'Phone');
      final hello = message('hello');
      await sendMessage(pairing, hello);
      await sendMessage(pairing, hello);

      expect(chats.of(onlyKey()).messages, hasLength(1));
    });

    test('PC to phone waits until the phone confirms it', () async {
      final pairing = await pairWith(link(), 'Phone');
      server.send(onlyKey(), 'from the PC');

      final first = await fetchInbox(pairing);
      final again = await fetchInbox(pairing);
      expect(first.single.text, 'from the PC');
      expect(again.single.id, first.single.id);

      await acknowledge(pairing, first);
      expect(await fetchInbox(pairing, wait: false), isEmpty);
      expect(
        chats.of(onlyKey()).messages.single.status,
        MessageStatus.delivered,
      );
    });

    test('a waiting phone gets a new message at once', () async {
      final pairing = await pairWith(link(), 'Phone');
      final watch = Stopwatch()..start();
      final waiting = fetchInbox(pairing);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      server.send(onlyKey(), 'quick');

      expect((await waiting).single.text, 'quick');
      expect(watch.elapsed, lessThan(const Duration(milliseconds: 1900)));
    });

    test('an empty wait ends with no messages', () async {
      final pairing = await pairWith(link(), 'Phone');

      expect(await fetchInbox(pairing), isEmpty);
    });

    test('one phone cannot read another\'s messages', () async {
      await pairWith(link(), 'First');
      final firstKey = onlyKey();
      final second = await pairWith(link(), 'Second');
      server.send(firstKey, 'private');

      expect(await fetchInbox(second, wait: false), isEmpty);
    });

    test('an oversized message is refused', () async {
      final pairing = await pairWith(link(), 'Phone');

      await expectLater(
        sendMessage(pairing, message('a' * (maxMessageLength + 1))),
        fails('refused'),
      );
      expect(chats.of(onlyKey()).messages, isEmpty);
    });
  });

  group('files', () {
    // Bigger than one network chunk, so progress and resume mean something.
    final bytes = List.generate(3 * 1024 * 1024 + 7, (i) => i * 31 % 251);

    File phoneFile(String name, [List<int>? content]) =>
        File('${folder.path}/phone/$name')..writeAsBytesSync(content ?? bytes);

    ChatMessage fromPhone(File file, {String? name}) => ChatMessage.outgoing(
      name ?? baseName(file.path),
      MessageStatus.sending,
      size: file.lengthSync(),
      path: file.path,
    );

    Future<void> upload(Pairing pairing, ChatMessage message, {Cancel? c}) =>
        uploadFile(pairing, message, onProgress: (_) {}, cancel: c);

    File part(String name) => File('${folder.path}/phone/$name.part');

    Future<void> download(Pairing pairing, ChatMessage offer, File to) =>
        downloadFile(pairing, offer, to, onProgress: (_) {});

    test('phone to PC arrives whole', () async {
      final pairing = await pairWith(link(), 'Phone');
      await upload(pairing, fromPhone(phoneFile('photo.jpg')));

      final received = chats.of(onlyKey()).messages.single;
      expect(received.status, MessageStatus.received);
      expect(File(received.path!).readAsBytesSync(), bytes);
    });

    test('an empty file works both ways', () async {
      final pairing = await pairWith(link(), 'Phone');
      final empty = phoneFile('empty.txt', []);
      await upload(pairing, fromPhone(empty));
      await server.sendFile(onlyKey(), empty.path);
      final offer = (await fetchInbox(pairing)).single;
      await download(pairing, offer, part('e'));

      expect(File('${folder.path}/saved/empty.txt').lengthSync(), 0);
      expect(part('e').lengthSync(), 0);
    });

    test('a second file of the same name does not replace the first', () async {
      final pairing = await pairWith(link(), 'Phone');
      await upload(pairing, fromPhone(phoneFile('a.txt', [1])));
      await upload(pairing, fromPhone(phoneFile('a.txt', [2])));

      expect(File('${folder.path}/saved/a.txt').readAsBytesSync(), [1]);
      expect(File('${folder.path}/saved/a (2).txt').readAsBytesSync(), [2]);
    });

    test('a name cannot place a file outside the folder', () async {
      final pairing = await pairWith(link(), 'Phone');
      await upload(
        pairing,
        fromPhone(phoneFile('x', [1]), name: r'..\..\evil.exe'),
      );

      final path = chats.of(onlyKey()).messages.single.path!;
      expect(File(path).parent.path, '${folder.path}/saved');
      expect(safeFileName('CON.txt'), '_CON.txt');
      expect(safeFileName('...'), 'file');
    });

    test('a damaged upload is refused', () async {
      final pairing = await pairWith(link(), 'Phone');
      final message = fromPhone(phoneFile('d.bin'))..sha256 = '0' * 64;

      await expectLater(upload(pairing, message), fails('damaged'));
      expect(chats.of(onlyKey()).messages.single.status, MessageStatus.failed);
      expect(File('${folder.path}/saved/d.bin').existsSync(), isFalse);
    });

    test('an interrupted upload continues where it stopped', () async {
      final pairing = await pairWith(link(), 'Phone');
      final message = fromPhone(phoneFile('big.bin'));
      final partial = File(
        '${folder.path}/saved/.partial/'
        '${onlyKey().substring(0, 16)}-${message.id}.part',
      );
      partial.createSync(recursive: true);
      // Marked, so a restart from zero would be visible.
      partial.writeAsBytesSync(List.filled(1000, 0));
      message.sha256 = null;
      final expected = [...List.filled(1000, 0), ...bytes.skip(1000)];
      message.sha256 = await hashFile(phoneFile('expected.bin', expected).path);

      await upload(pairing, message);

      expect(File('${folder.path}/saved/big.bin').readAsBytesSync(), expected);
    });

    test('PC to phone arrives whole and is marked delivered', () async {
      final pairing = await pairWith(link(), 'Phone');
      await server.sendFile(onlyKey(), phoneFile('doc.pdf').path);
      final offer = (await fetchInbox(pairing)).single;
      await download(pairing, offer, part('doc'));
      await acknowledge(pairing, [offer]);

      expect(offer.size, bytes.length);
      expect(part('doc').readAsBytesSync(), bytes);
      expect(
        chats.of(onlyKey()).messages.single.status,
        MessageStatus.delivered,
      );
    });

    test('an interrupted download continues where it stopped', () async {
      final pairing = await pairWith(link(), 'Phone');
      await server.sendFile(onlyKey(), phoneFile('r.bin').path);
      final offer = (await fetchInbox(pairing)).single;
      part('r').writeAsBytesSync(bytes.sublist(0, 500000));

      await download(pairing, offer, part('r'));

      expect(part('r').readAsBytesSync(), bytes);
    });

    test('a wrong partial copy is caught by the checksum', () async {
      final pairing = await pairWith(link(), 'Phone');
      await server.sendFile(onlyKey(), phoneFile('w.bin').path);
      final offer = (await fetchInbox(pairing)).single;
      part('w').writeAsBytesSync(List.filled(1000, 9));

      await expectLater(download(pairing, offer, part('w')), fails('damaged'));
      expect(part('w').existsSync(), isFalse);
    });

    test('a failed file can be offered again', () async {
      final pairing = await pairWith(link(), 'Phone');
      await server.sendFile(onlyKey(), phoneFile('f.bin').path);
      final offer = (await fetchInbox(pairing)).single;
      await acknowledge(pairing, [], failed: [offer]);
      expect(await fetchInbox(pairing, wait: false), isEmpty);

      final log = chats.of(onlyKey());
      await server.retry(onlyKey(), log.messages.single);

      expect((await fetchInbox(pairing, wait: false)).single.id, offer.id);
    });

    test('a cancelled file cannot be downloaded', () async {
      final pairing = await pairWith(link(), 'Phone');
      await server.sendFile(onlyKey(), phoneFile('c.bin').path);
      final offer = (await fetchInbox(pairing)).single;
      server.files.cancel(onlyKey(), chats.of(onlyKey()).messages.single);

      await expectLater(
        download(pairing, offer, part('c')),
        fails('cancelled'),
      );
    });

    test('files already being fetched are not listed again', () async {
      final pairing = await pairWith(link(), 'Phone');
      await server.sendFile(onlyKey(), phoneFile('s.bin').path);
      final offer = (await fetchInbox(pairing)).single;

      expect(await fetchInbox(pairing, wait: false, skip: [offer.id]), isEmpty);
    });

    test('a browser ticket downloads that file only', () async {
      await pairWith(link(), 'First');
      final key = onlyKey();
      await server.sendFile(key, phoneFile('t.txt', [104, 105]).path);
      final id = chats.of(key).messages.single.id;
      final ticket = server.files.ticket(key, id);

      expect((await raw('GET', '/files/$id?ticket=$ticket')).$2, 'hi');
      expect(
        (await raw('GET', '/files/${'a' * 32}?ticket=$ticket')).$1,
        HttpStatus.unauthorized,
      );
      now = now.add(const Duration(minutes: 3));
      expect(
        (await raw('GET', '/files/$id?ticket=$ticket')).$1,
        HttpStatus.unauthorized,
      );
    });

    test('a forgotten phone cannot upload', () async {
      final pairing = await pairWith(link(), 'Phone');
      devices.forget(onlyKey());

      await expectLater(
        upload(pairing, fromPhone(phoneFile('n.txt', [1]))),
        fails('Pair again'),
      );
    });
  });

  group('settings', () {
    test('a phone can change its name', () async {
      final pairing = await pairWith(link(), 'Old name');
      await renameDevice(pairing, 'New name');

      expect(devices.all.single.value, 'New name');
      expect(
        TrustedDevices(File('${folder.path}/devices.json'))
            .nameFor(pairing.token),
        'New name',
      );
    });

    test('the PC is told once about each arrival', () async {
      final pairing = await pairWith(link(), 'Phone');
      final hello = message('hello');
      await sendMessage(pairing, hello);
      await sendMessage(pairing, hello);
      final file = File('${folder.path}/phone/pic.jpg')
        ..writeAsBytesSync([1, 2]);
      await uploadFile(
        pairing,
        ChatMessage.outgoing(
          'pic.jpg',
          MessageStatus.sending,
          size: 2,
          path: file.path,
        ),
        onProgress: (_) {},
      );

      expect(announced, ['hello', 'pic.jpg']);
    });

    test('choices survive a restart', () {
      final file = File('${folder.path}/settings.json');
      Settings(file)
        ..name = 'Study PC'
        ..notifications = false
        ..autoAccept = false
        ..dark = true
        ..save();
      final again = Settings(file);

      expect(again.name, 'Study PC');
      expect(
        (again.notifications, again.autoAccept, again.dark),
        (false, false, true),
      );
      file.writeAsStringSync('{{');
      expect(Settings(file).notifications, isTrue);
    });
  });

  group('access', () {
    test('requests without a token are refused', () async {
      final send = await raw('POST', '/send', body: '{"text":"hi"}');
      final inbox = await raw('GET', '/inbox');

      expect(send.$1, HttpStatus.unauthorized);
      expect(inbox.$1, HttpStatus.unauthorized);
    });

    test('a forgotten phone can no longer send or receive', () async {
      final pairing = await pairWith(link(), 'Phone');
      devices.forget(onlyKey());

      await expectLater(
        sendMessage(pairing, message('hi')),
        fails('Pair again'),
      );
      await expectLater(fetchInbox(pairing), fails('Pair again'));
    });

    test('another website cannot post a message', () async {
      final pairing = await pairWith(link(), 'Phone');
      final (status, _) = await raw(
        'POST',
        '/send',
        headers: {
          'origin': 'https://example.com',
          'authorization': 'Bearer ${pairing.token}',
        },
        body: '{"id":"${'a' * 32}","text":"hi"}',
      );

      expect(status, HttpStatus.forbidden);
      expect(chats.of(onlyKey()).messages, isEmpty);
    });

    test('the PC serves the browser page', () async {
      final (status, body) = await raw('GET', '/');

      expect(status, HttpStatus.ok);
      expect(body, contains('Type a message'));
    });
  });

  group('history', () {
    test('a failed status and retry are saved', () {
      final file = File('${folder.path}/one.json');
      final log = ChatLog(file);
      final hello = message('hello');
      log.add(hello);
      log.mark([hello.id], MessageStatus.failed);

      expect(ChatLog(file).messages.single.status, MessageStatus.failed);
      log.delete();
      expect(file.existsSync(), isFalse);
    });

    test('a damaged file is set aside, not overwritten', () {
      final file = File('${folder.path}/bad.json')..writeAsStringSync('{{');
      final log = ChatLog(file);

      expect(log.messages, isEmpty);
      expect(File('${file.path}.damaged').readAsStringSync(), '{{');
    });
  });
}
