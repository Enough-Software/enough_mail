import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:enough_mail/enough_mail.dart';
import 'package:enough_mail/src/private/util/client_base.dart';
import 'package:test/test.dart';

// macOS limits certificates issued after 2019-07-01 to 825 days.
const _certPath = 'test/fixtures/ntlm/localhost-cert.pem';
const _keyPath = 'test/fixtures/ntlm/localhost-key.pem';
const _timeout = Duration(seconds: 3);
const _credentials = NtlmAuthentication('User', 'Password', domain: 'Domain');

void main() {
  test('NTLM credentials round trip and use normal password redaction', () {
    final json = _credentials.toJson();
    expect(MailAuthentication.fromJson(json), _credentials);
    expect(MailAuthentication.redactSecrets(json)['password'], '***');
    expect(_credentials.copyWithUserName('Other').domain, 'Domain');
  });

  test('SMTP selects NTLM only after the STARTTLS EHLO', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final serving = server.first.then((socket) async {
      var pending = '';
      final upgraded = Completer<SecureSocket>();
      late StreamSubscription<Uint8List> subscription;
      subscription = socket.listen((data) async {
        pending += ascii.decode(data);
        if (!pending.endsWith('\r\n')) {
          return;
        }
        final command = pending.trimRight();
        pending = '';
        if (command == 'EHLO localhost') {
          socket.write('250-localhost\r\n250 STARTTLS\r\n');
        } else {
          expect(command, 'STARTTLS');
          subscription.pause();
          socket.write('220 switch to TLS\r\n');
          await socket.flush();
          upgraded.complete(
            SecureSocket.secureServer(socket, _serverContext()),
          );
        }
      });
      try {
        socket.write(_greeting(ServerType.smtp));
        await _serve(
          await upgraded.future.timeout(_timeout),
          ServerType.smtp,
          _Outcome.success,
          [],
          sendGreeting: false,
        );
      } finally {
        await subscription.cancel();
        socket.destroy();
      }
    });
    final client = SmtpClient('localhost', securityContext: _clientContext());
    addTearDown(client.disconnect);
    await Future.wait([
      serving,
      () async {
        try {
          await client.connectToServer(
            server.address.address,
            server.port,
            isSecure: false,
            timeout: _timeout,
          );
          await client.ehlo();
          expect(client.serverInfo.supportsAuth(AuthMechanism.ntlm), isFalse);
          await client.startTls();
          expect(client.serverInfo.supportsStartTls, isFalse);
          final reply = await client.authenticate(
            r'Domain\User',
            'Password',
            AuthMechanism.ntlm,
          );
          expect(reply.code, 235);
          expect(client.isLoggedIn, isTrue);
        } finally {
          await client.disconnect();
        }
      }(),
    ]).timeout(const Duration(seconds: 8));
  });

  for (final protocol in [ServerType.smtp, ServerType.imap, ServerType.pop]) {
    group(protocol.name, () {
      for (final outcome in _Outcome.values) {
        test(outcome.name, () async {
          final server = await SecureServerSocket.bind(
            InternetAddress.loopbackIPv4,
            0,
            _serverContext(),
          );
          addTearDown(server.close);
          final tokens = <String>[];
          final serving = server.first.then(
            (socket) => _serve(socket, protocol, outcome, tokens),
          );
          final logs = <String>[];
          final client = _client(protocol, isLogEnabled: true);
          addTearDown(client.disconnect);
          await Future.wait([
            serving,
            runZoned(
              () async {
                await client.connectToServer(
                  server.address.address,
                  server.port,
                  timeout: _timeout,
                );
                try {
                  final auth = _authenticate(client, protocol);
                  if (outcome == _Outcome.success) {
                    await auth;
                    expect(client.isLoggedIn, isTrue);
                  } else {
                    await expectLater(auth, throwsA(isA<Exception>()));
                    expect(client.isLoggedIn, isFalse);
                    if (outcome != _Outcome.rejected &&
                        outcome != _Outcome.rejectedAtStart &&
                        outcome != _Outcome.rejectedAfterNegotiate) {
                      expect(client.isConnected, isFalse);
                    }
                  }
                } finally {
                  await client.disconnect();
                }
              },
              zoneSpecification: ZoneSpecification(
                print: (_, _, _, text) => logs.add(text),
              ),
            ),
          ]).timeout(const Duration(seconds: 8));
          expect(logs, isNotEmpty);
          for (final token in tokens) {
            expect(logs.join('\n'), isNot(contains(token)));
          }
        });
      }

      test('refuses clear-text NTLM even when requested explicitly', () async {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);
        final commands = <String>[];
        final subscription = server.listen((socket) {
          addTearDown(socket.destroy);
          socket
            ..write(_greeting(protocol))
            ..listen((data) => commands.add(utf8.decode(data)));
        });
        addTearDown(subscription.cancel);
        final client = _client(protocol);
        addTearDown(client.disconnect);
        await client.connectToServer(
          server.address.address,
          server.port,
          isSecure: false,
          timeout: _timeout,
        );
        await expectLater(
          _authenticate(client, protocol),
          throwsA(isA<Exception>()),
        );
        await client.disconnect();
        expect(commands, isEmpty);
      });
    });
  }
}

enum _Outcome {
  success,
  rejectedAtStart,
  rejectedAfterNegotiate,
  rejected,
  malformedChallenge,
  earlySuccess,
  disconnected,
}

SecurityContext _serverContext() => SecurityContext()
  ..useCertificateChain(_certPath)
  ..usePrivateKey(_keyPath);

SecurityContext _clientContext() =>
    SecurityContext()..setTrustedCertificates(_certPath);

ClientBase _client(ServerType protocol, {bool isLogEnabled = false}) =>
    switch (protocol) {
      ServerType.smtp => SmtpClient(
        'localhost',
        isLogEnabled: isLogEnabled,
        securityContext: _clientContext(),
      ),
      ServerType.imap => ImapClient(
        isLogEnabled: isLogEnabled,
        securityContext: _clientContext(),
      ),
      ServerType.pop => PopClient(
        isLogEnabled: isLogEnabled,
        securityContext: _clientContext(),
      ),
      _ => throw ArgumentError.value(protocol),
    };

Future<void> _authenticate(ClientBase client, ServerType protocol) async {
  if (client.tlsPeerCertificate != null) {
    if (client is SmtpClient) {
      await client.ehlo();
      expect(client.serverInfo.supportsAuth(AuthMechanism.ntlm), isTrue);
      expect(client.serverInfo.supportsAuth(AuthMechanism.plain), isFalse);
    } else if (client is PopClient) {
      expect(await client.capability(), ['SASL gssapi ntlm']);
      expect(client.serverInfo.supportsNtlm, isTrue);
    }
  }
  await _credentials.authenticate(
    ServerConfig(
      type: protocol,
      hostname: 'localhost',
      port: 0,
      socketType: SocketType.ssl,
      authentication: Authentication.ntlm,
      usernameType: UsernameType.emailLocalPart,
    ),
    smtp: client is SmtpClient ? client : null,
    imap: client is ImapClient ? client : null,
    pop: client is PopClient ? client : null,
  );
}

String _greeting(ServerType protocol) => switch (protocol) {
  ServerType.smtp => '220 localhost ESMTP\r\n',
  ServerType.imap => '* OK localhost IMAP4rev1\r\n',
  ServerType.pop => '+OK localhost POP3\r\n',
  _ => throw ArgumentError.value(protocol),
};

Future<void> _serve(
  SecureSocket socket,
  ServerType protocol,
  _Outcome outcome,
  List<String> tokens, {
  bool sendGreeting = true,
}) async {
  final lines = StreamIterator(
    socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter()),
  );
  Future<String> next() async {
    expect(await lines.moveNext().timeout(_timeout), isTrue);
    return lines.current;
  }

  Future<void> reply(String text) async {
    socket.write('$text\r\n');
    await socket.flush();
  }

  try {
    if (sendGreeting) {
      await reply(_greeting(protocol).trimRight());
    }
    final discovery = await next();
    switch (protocol) {
      case ServerType.smtp:
        expect(discovery, 'EHLO localhost');
        await reply('250-localhost\r\n250 auth GSSAPI ntlm XPLAIN');
      case ServerType.imap:
        expect(discovery, endsWith(' CAPABILITY'));
        await reply(
          '* CAPABILITY IMAP4rev1 AUTH=NTLM\r\n'
          '${discovery.split(' ').first} OK done',
        );
      case ServerType.pop:
        expect(discovery, 'CAPA');
        await reply('+OK capabilities\r\nSASL gssapi ntlm\r\n.');
      default:
        fail('Unexpected protocol');
    }
    final auth = await next();
    final tag = auth.split(' ').first;
    final ready = switch (protocol) {
      ServerType.smtp => '334 ntlm supported',
      ServerType.imap || ServerType.pop => '+',
      _ => fail('Unexpected protocol'),
    };
    final ok = switch (protocol) {
      ServerType.smtp => '235 authenticated',
      ServerType.imap => '$tag OK authenticated',
      ServerType.pop => '+OK authenticated',
      _ => fail('Unexpected protocol'),
    };
    if (protocol == ServerType.imap) {
      expect(auth, '$tag AUTHENTICATE NTLM');
    } else {
      expect(auth, 'AUTH NTLM');
    }
    final rejection = switch (protocol) {
      ServerType.smtp => '535 rejected',
      ServerType.imap => '$tag NO rejected',
      ServerType.pop => '-ERR rejected',
      _ => fail('Unexpected protocol'),
    };
    if (outcome == _Outcome.rejectedAtStart) {
      await reply(rejection);
      expect(await lines.moveNext().timeout(_timeout), isFalse);
      return;
    }
    if (outcome == _Outcome.earlySuccess) {
      await reply(ok);
      expect(await lines.moveNext().timeout(_timeout), isFalse);
      return;
    }
    await reply(ready);
    final negotiate = await next();
    tokens.add(negotiate);
    expect(_type(base64.decode(negotiate)), 1);
    if (outcome == _Outcome.disconnected) {
      return;
    }
    if (outcome == _Outcome.rejectedAfterNegotiate) {
      await reply(rejection);
      expect(await lines.moveNext().timeout(_timeout), isFalse);
      return;
    }
    final prefix = protocol == ServerType.smtp ? '334' : '+';
    if (outcome == _Outcome.malformedChallenge) {
      tokens.add('not.a.token');
      await reply('$prefix not.a.token');
      expect(await lines.moveNext().timeout(_timeout), isFalse);
      return;
    }
    final challenge = _challenge();
    final encodedChallenge = base64.encode(challenge);
    tokens.add(encodedChallenge);
    await reply('$prefix $encodedChallenge');
    final authenticate = await next();
    tokens.add(authenticate);
    _verifyAuthenticate(
      base64.decode(negotiate),
      challenge,
      base64.decode(authenticate),
    );
    await reply(outcome == _Outcome.rejected ? rejection : ok);
    // Leave the connection intact until the client has handled the last reply.
    await lines.moveNext().timeout(_timeout);
  } finally {
    await lines.cancel();
    socket.destroy();
  }
}

const _serverNonce = [1, 35, 69, 103, 137, 171, 205, 239];
const _timestamp = [0, 1, 2, 3, 4, 5, 6, 7];

Uint8List _challenge() {
  final result = Uint8List(64)
    ..setAll(0, ascii.encode('NTLMSSP\u0000'))
    ..setAll(24, _serverNonce)
    ..setAll(48, [7, 0, 8, 0, ..._timestamp, 0, 0, 0, 0]);
  ByteData.sublistView(result)
    ..setUint32(8, 2, Endian.little)
    ..setUint32(20, 0x00880201, Endian.little)
    ..setUint16(40, 16, Endian.little)
    ..setUint16(42, 16, Endian.little)
    ..setUint32(44, 48, Endian.little);
  return result;
}

int _type(Uint8List token) {
  expect(token.sublist(0, 8), ascii.encode('NTLMSSP\u0000'));
  return ByteData.sublistView(token).getUint32(8, Endian.little);
}

void _verifyAuthenticate(
  Uint8List negotiate,
  Uint8List challenge,
  Uint8List token,
) {
  expect(_type(token), 3);
  final data = ByteData.sublistView(token);
  List<int> field(int pos) {
    final offset = data.getUint32(pos + 4, Endian.little);
    final length = data.getUint16(pos, Endian.little);
    return token.sublist(offset, offset + length);
  }

  expect(field(12), Uint8List(24));
  expect(field(28), [68, 0, 111, 0, 109, 0, 97, 0, 105, 0, 110, 0]);
  expect(field(36), [85, 0, 115, 0, 101, 0, 114, 0]);
  final nt = field(20);
  final blob = nt.sublist(16);
  expect(blob.sublist(8, 16), _timestamp);
  final encodedCert = File(
    _certPath,
  ).readAsLinesSync().where((line) => !line.startsWith('---')).join();
  final endpoint = [
    ...ascii.encode('tls-server-end-point:'),
    ...sha256.convert(base64.decode(encodedCert)).bytes,
  ];
  final binding = md5.convert([
    ...Uint8List(16),
    endpoint.length,
    0,
    0,
    0,
    ...endpoint,
  ]).bytes;
  expect(blob.sublist(28), [
    7,
    0,
    8,
    0,
    ..._timestamp,
    6,
    0,
    4,
    0,
    2,
    0,
    0,
    0,
    10,
    0,
    16,
    0,
    ...binding,
    ...Uint8List(8),
  ]);
  // ResponseKeyNT for User/Domain/Password from the MS-NLMP NTLMv2 example.
  const key = [
    12,
    134,
    138,
    64,
    59,
    253,
    122,
    147,
    163,
    0,
    30,
    242,
    46,
    240,
    46,
    63,
  ];
  final proof = Hmac(md5, key).convert([..._serverNonce, ...blob]).bytes;
  expect(nt.sublist(0, 16), proof);
  final sessionKey = Hmac(md5, key).convert(proof).bytes;
  expect(token.sublist(64, 72), Uint8List(8));
  final zeroed = Uint8List.fromList(token)..fillRange(72, 88, 0);
  expect(
    token.sublist(72, 88),
    Hmac(
      md5,
      sessionKey,
    ).convert([...negotiate, ...challenge, ...zeroed]).bytes,
  );
}
