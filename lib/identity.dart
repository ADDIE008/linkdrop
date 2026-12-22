/// What the PC remembers: its own certificate and the phones it trusts.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';

/// [bytes] random bytes from the system's secure source, as hex.
String randomHex(int bytes) {
  final random = Random.secure();
  return List.generate(
    bytes,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

/// SHA-256 of a PEM certificate's contents, which the phone checks.
String fingerprintOfPem(String pem) {
  final body = const LineSplitter()
      .convert(pem)
      .where((line) => !line.startsWith('-----'))
      .join();
  return sha256.convert(base64.decode(body.trim())).toString();
}

class PcIdentity {
  PcIdentity(this.certificatePem, this.keyPem);

  final String certificatePem;
  final String keyPem;

  String get fingerprint => fingerprintOfPem(certificatePem);

  /// Loads the identity from [directory], creating it the first time.
  static Future<PcIdentity> load(Directory directory) async {
    final certificate = File('${directory.path}/cert.pem');
    final key = File('${directory.path}/key.pem');
    if (certificate.existsSync() && key.existsSync()) {
      final pem = certificate.readAsStringSync();
      // An earlier version made certificates that iPhones may refuse. Replacing
      // one means pairing again.
      if (_hasName(pem)) return PcIdentity(pem, key.readAsStringSync());
    }
    // Making an RSA key takes a moment, so keep it off the UI thread.
    final (certificatePem, keyPem) = await Isolate.run(_generate);
    directory.createSync(recursive: true);
    certificate.writeAsStringSync(certificatePem);
    key.writeAsStringSync(keyPem);
    return PcIdentity(certificatePem, keyPem);
  }

  static bool _hasName(String pem) =>
      X509Utils.x509CertificateFromPem(pem)
          .tbsCertificate
          ?.extensions
          ?.subjectAlternativNames
          ?.isNotEmpty ??
      false;

  /// Follows Apple's rules for server certificates: a subject alternative name,
  /// marked for server use, valid for no more than 825 days.
  static (String, String) _generate() {
    final pair = CryptoUtils.generateRSAKeyPair();
    final privateKey = pair.privateKey as RSAPrivateKey;
    final request = X509Utils.generateRsaCsrPem(
      {'CN': 'LinkDrop'},
      privateKey,
      pair.publicKey as RSAPublicKey,
    );
    final certificate = X509Utils.generateSelfSignedCertificate(
      privateKey,
      request,
      820,
      sans: ['linkdrop.local'],
      extKeyUsage: [ExtendedKeyUsage.SERVER_AUTH],
      notBefore: DateTime.now().subtract(const Duration(days: 1)),
    );
    return (certificate, CryptoUtils.encodeRSAPrivateKeyToPem(privateKey));
  }
}

/// Paired phones. Only a hash of each phone's token is kept.
class TrustedDevices {
  TrustedDevices(this._file) {
    if (!_file.existsSync()) return;
    try {
      final saved = jsonDecode(_file.readAsStringSync()) as Map;
      _names.addAll(saved.cast<String, String>());
    } catch (_) {
      // A damaged list means every phone has to pair again.
    }
  }

  final File _file;
  final Map<String, String> _names = {};

  /// Token hash and device name.
  Iterable<MapEntry<String, String>> get all => _names.entries;

  static String _hash(String token) =>
      sha256.convert(utf8.encode(token)).toString();

  /// Trusts a new phone and returns the token it must keep.
  String add(String name) {
    final token = randomHex(32);
    _names[_hash(token)] = name;
    _save();
    return token;
  }

  String? nameFor(String token) => _names[_hash(token)];

  void rename(String key, String name) {
    if (!_names.containsKey(key)) return;
    _names[key] = name;
    _save();
  }

  /// The key a phone is listed under, or null if its token is not trusted.
  String? keyFor(String token) {
    final key = _hash(token);
    return _names.containsKey(key) ? key : null;
  }

  void forget(String tokenHash) {
    _names.remove(tokenHash);
    _save();
  }

  void _save() {
    _file.parent.createSync(recursive: true);
    _file.writeAsStringSync(jsonEncode(_names));
  }
}
