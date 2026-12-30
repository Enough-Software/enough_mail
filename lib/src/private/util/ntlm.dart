import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/asn1.dart';
import 'package:pointycastle/digests/md4.dart';

/// One connection-bound NTLMv2 exchange ([MS-NLMP]). The mail protocols
/// supply their own framing; only base64 tokens cross this boundary.
class NtlmExchange {
  /// Creates an exchange bound to the peer's TLS certificate.
  NtlmExchange(
    String userName,
    this._password, {
    required X509Certificate certificate,
    String? domain,
  }) : _binding = _channelBinding(certificate) {
    final separator = userName.indexOf('\\');
    _domain = domain ?? (separator < 0 ? '' : userName.substring(0, separator));
    _user = separator < 0 ? userName : userName.substring(separator + 1);
    if (_user.isEmpty || _user.length > 512 || _domain.length > 512) {
      throw const FormatException('Invalid NTLM account name or domain');
    }
  }

  static const _signature = [78, 84, 76, 77, 83, 83, 80, 0];
  static const _unicode = 0x00000001;
  static const _ntlm = 0x00000200;
  static const _extendedSessionSecurity = 0x00080000;
  static const _targetInfo = 0x00800000;
  static const _flags = _unicode | _ntlm | _extendedSessionSecurity | 4;
  static const _requiredFlags = _unicode | _ntlm | _extendedSessionSecurity;
  final String _password;
  late final String _user;
  late final String _domain;
  final List<int> _binding;
  Uint8List? _negotiate;
  bool _isComplete = false;

  /// Whether the authenticate token has been generated.
  bool get isComplete => _isComplete;

  /// Sends a negotiate token on readiness, then answers the server challenge.
  String next(String continuation) {
    if (isComplete) {
      throw const FormatException('Unexpected NTLM continuation');
    }
    final negotiate = _negotiate;
    if (negotiate == null) {
      final message = Uint8List(32)..setAll(0, _signature);
      ByteData.sublistView(message)
        ..setUint32(8, 1, Endian.little)
        ..setUint32(12, _flags, Endian.little);
      _negotiate = message;
      return base64.encode(message);
    }
    try {
      if (continuation.isEmpty || continuation.length > 12000) {
        throw const FormatException();
      }
      final result = _authenticate(negotiate, base64.decode(continuation));
      _isComplete = true;
      return base64.encode(result);
    } on FormatException {
      // Do not propagate FormatException.source (which can hold a token).
      throw const FormatException('Invalid or unsupported NTLM challenge');
    }
  }

  Uint8List _authenticate(Uint8List negotiate, Uint8List challenge) {
    if (challenge.length < 48) {
      throw const FormatException();
    }
    final input = ByteData.sublistView(challenge);
    for (var i = 0; i < _signature.length; i++) {
      if (challenge[i] != _signature[i]) {
        throw const FormatException();
      }
    }
    final flags = input.getUint32(20, Endian.little);
    if (input.getUint32(8, Endian.little) != 2 ||
        flags & (_requiredFlags | _targetInfo) !=
            (_requiredFlags | _targetInfo)) {
      throw const FormatException();
    }
    final length = input.getUint16(40, Endian.little);
    final start = input.getUint32(44, Endian.little);
    final end = start + length;
    if (start < 48 || end > challenge.length) {
      throw const FormatException();
    }

    final attributes = BytesBuilder();
    Uint8List? timestamp;
    var avFlags = 0;
    final seen = <int>{};
    for (var offset = start; ;) {
      if (offset + 4 > end) {
        throw const FormatException();
      }
      final id = input.getUint16(offset, Endian.little);
      final size = input.getUint16(offset + 2, Endian.little);
      final next = offset + 4 + size;
      if (next > end || !seen.add(id)) {
        throw const FormatException();
      }
      if (id == 0) {
        if (size != 0 || next != end) {
          throw const FormatException();
        }
        break;
      }
      switch (id) {
        case 6: // MsvAvFlags: replace below with the MIC bit set.
          if (size != 4) {
            throw const FormatException();
          }
          avFlags = input.getUint32(offset + 4, Endian.little);
        case 7: // MsvAvTimestamp
          if (size != 8) {
            throw const FormatException();
          }
          timestamp = Uint8List.sublistView(challenge, offset + 4, next);
          attributes.add(challenge.sublist(offset, next));
        case 10: // MsvAvChannelBindings: use our own TLS binding instead.
          if (size != 16) {
            throw const FormatException();
          }
        default:
          attributes.add(challenge.sublist(offset, next));
      }
      offset = next;
    }
    attributes
      ..add([6, 0, 4, 0, ..._uint32(avFlags | 2)])
      ..add([10, 0, 16, 0, ..._binding])
      ..add([0, 0, 0, 0]);

    final random = Random.secure();
    final nonce = List<int>.generate(8, (_) => random.nextInt(256));
    final serverNonce = challenge.sublist(24, 32);
    final time =
        timestamp ??
        (ByteData(8)..setUint64(
              0,
              (DateTime.now().millisecondsSinceEpoch + 11644473600000) * 10000,
              Endian.little,
            ))
            .buffer
            .asUint8List();
    final blob = [
      1,
      1,
      0,
      0,
      0,
      0,
      0,
      0,
      ...time,
      ...nonce,
      0,
      0,
      0,
      0,
      ...attributes.takeBytes(),
      0,
      0,
      0,
      0,
    ];
    final hash = MD4Digest().process(_utf16le(_password));
    final key = _hmac(hash, _utf16le('${_user.toUpperCase()}$_domain'));
    final proof = _hmac(key, [...serverNonce, ...blob]);
    final sessionKey = _hmac(key, proof);
    final fields = <List<int>>[
      Uint8List(24), // Do not send an LMv2 response when TargetInfo is present.
      [...proof, ...blob],
      _utf16le(_domain),
      _utf16le(_user),
      [],
      [],
    ];
    // The MIC follows the Version field, which is zero when not negotiated.
    const micOffset = 72;
    var offset = micOffset + 16;
    final message = Uint8List(offset + fields.fold(0, (n, f) => n + f.length))
      ..setAll(0, _signature);
    final header = ByteData.sublistView(message)
      ..setUint32(8, 3, Endian.little)
      ..setUint32(60, flags & _flags, Endian.little);
    for (var i = 0; i < fields.length; i++) {
      final field = fields[i];
      final position = 12 + i * 8;
      header
        ..setUint16(position, field.length, Endian.little)
        ..setUint16(position + 2, field.length, Endian.little)
        ..setUint32(position + 4, offset, Endian.little);
      message.setAll(offset, field);
      offset += field.length;
    }
    return message..setAll(
      micOffset,
      _hmac(sessionKey, [...negotiate, ...challenge, ...message]),
    );
  }

  static Uint8List _utf16le(String text) => Uint8List.fromList([
    for (final unit in text.codeUnits) ...[unit & 255, unit >> 8],
  ]);

  static Uint8List _uint32(int value) =>
      (ByteData(4)..setUint32(0, value, Endian.little)).buffer.asUint8List();

  static List<int> _hmac(List<int> key, List<int> data) =>
      Hmac(md5, key).convert(data).bytes;

  // RFC 5929 tls-server-end-point, encoded as the GSS channel bindings
  // structure and hashed as specified for MsvAvChannelBindings in MS-NLMP.
  static List<int> _channelBinding(X509Certificate certificate) {
    final der = certificate.der;
    final cert = ASN1Parser(der).nextObject() as ASN1Sequence;
    final algorithm = cert.elements![1] as ASN1Sequence;
    final oid = (algorithm.elements!.first as ASN1ObjectIdentifier)
        .objectIdentifierAsString;
    final digest = switch (oid) {
      '1.2.840.113549.1.1.4' || // RSA/MD5 and SHA-1 use SHA-256 per RFC 5929.
      '1.2.840.113549.1.1.5' ||
      '1.2.840.113549.1.1.11' ||
      '1.2.840.10045.4.1' ||
      '1.2.840.10045.4.3.2' => sha256,
      '1.2.840.113549.1.1.14' || '1.2.840.10045.4.3.1' => sha224,
      '1.2.840.113549.1.1.12' || '1.2.840.10045.4.3.3' => sha384,
      '1.2.840.113549.1.1.13' || '1.2.840.10045.4.3.4' => sha512,
      _ => throw const FormatException('Unsupported TLS signature for NTLM'),
    };
    final endpoint = [
      ...ascii.encode('tls-server-end-point:'),
      ...digest.convert(der).bytes,
    ];
    return md5.convert([
      ...Uint8List(16),
      ..._uint32(endpoint.length),
      ...endpoint,
    ]).bytes;
  }
}
