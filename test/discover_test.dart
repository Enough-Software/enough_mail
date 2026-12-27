import 'dart:convert';
import 'dart:io';

import 'package:enough_mail/discover.dart' as legacy;
import 'package:enough_mail/enough_mail.dart';
import 'package:enough_mail_discovery/enough_mail_discovery.dart' as discovery;
import 'package:test/test.dart';

const _autoconfig = '''<clientConfig version="1.1">
  <emailProvider id="example.test">
    <incomingServer type="imap">
      <hostname>imap.example.test</hostname>
      <port>143</port>
      <socketType>STARTTLS</socketType>
      <authentication>password-cleartext</authentication>
      <authentication>OAuth2</authentication>
      <username>%EMAILLOCALPART%</username>
    </incomingServer>
    <outgoingServer type="smtp">
      <hostname>smtp.example.test</hostname>
      <port>587</port>
      <socketType>STARTTLS</socketType>
    </outgoingServer>
  </emailProvider>
</clientConfig>''';

void main() {
  test('legacy discovery imports share the upstream config types', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final subscription = server.listen((request) async {
      request.response.write(_autoconfig);
      await request.response.close();
    });
    addTearDown(subscription.cancel);
    final requests = <Uri>[];
    final overrides = _DiscoveryHttpOverrides(server.port, requests);

    const email = 'jane+test@example.test';
    final config =
        await HttpOverrides.runWithHttpOverrides<Future<legacy.ClientConfig?>>(
          () => legacy.Discover.discover(email, forceSslConnection: true),
          overrides,
        );
    expect(requests.map((uri) => uri.scheme), ['https', 'http']);
    expect(requests.last.queryParameters['emailaddress'], email);
    expect(config?.isFromInsecureSource, isTrue);
    expect(config?.preferredOutgoingServer?.port, 465);
    expect(legacy.Discover, Discover);
    expect(config, isA<discovery.ClientConfig>());
    final account = MailAccount.fromDiscoveredSettings(
      name: 'Test',
      email: email,
      password: 'secret',
      userName: 'Jane',
      config: config!,
    );
    final serverConfig = account.incoming.serverConfig;
    expect(serverConfig, isA<discovery.ServerConfig>());
    expect(serverConfig, same(config.preferredIncomingImapServer));

    final json =
        jsonDecode(jsonEncode(account.toJson())) as Map<String, dynamic>;
    final incoming = json['incoming'] as Map<String, dynamic>;
    expect(incoming['serverConfig'], {
      'type': 'imap',
      'hostname': 'imap.example.test',
      'port': 993,
      'socketType': 'ssl',
      'authentication': 'passwordClearText',
      'authenticationAlternative': 'oauth2',
      'usernameType': 'emailLocalPart',
    });
    final restored = MailAccount.fromJson(json);
    expect(restored.incoming.serverConfig, serverConfig);
    expect(restored.toJson(), json);
  });

  test(
    'complete preserves settings when either server is already set',
    () async {
      for (final (incomingPort, outgoingPort) in [
        (993, 465),
        (0, 465),
        (993, 0),
      ]) {
        final account = _account(
          incomingPort: incomingPort,
          outgoingPort: outgoingPort,
        );
        expect(await Discover.complete(account), isNull);
        expect(account.incoming.serverConfig.port, incomingPort);
        expect(account.outgoing.serverConfig.port, outgoingPort);
      }
    },
  );

  test('complete replaces only the two server configurations', () async {
    final account = _account(incomingPort: 0, outgoingPort: 0);
    final completed = await IOOverrides.runWithIOOverrides(
      () => Discover.complete(account),
      _ProbeIOOverrides(),
    );
    expect(completed, isNotNull);
    final updated = completed!;
    expect(updated.incoming.serverConfig.port, 143);
    expect(updated.outgoing.serverConfig.port, 587);
    expect(
      updated.incoming.authentication,
      same(account.incoming.authentication),
    );
    expect(
      updated.outgoing.authentication,
      same(account.outgoing.authentication),
    );
    expect(updated.attributes, same(account.attributes));
    expect(updated.outgoingClientDomain, account.outgoingClientDomain);
  });
}

MailAccount _account({required int incomingPort, required int outgoingPort}) =>
    MailAccount.fromManualSettings(
      name: 'Test',
      email: 'jane@example.test',
      incomingHost: '127.0.0.42',
      outgoingHost: '127.0.0.42',
      password: 'secret',
      incomingPort: incomingPort,
      outgoingPort: outgoingPort,
      outgoingClientDomain: 'example.test',
    ).copyWith(attributes: {'test': true});

class _DiscoveryHttpOverrides extends HttpOverrides {
  _DiscoveryHttpOverrides(this.port, this.requests);

  final int port;
  final List<Uri> requests;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _DiscoveryHttpClient(super.createHttpClient(context), port, requests);
}

class _DiscoveryHttpClient implements HttpClient {
  _DiscoveryHttpClient(this.client, this.port, this.requests);

  final HttpClient client;
  final int port;
  final List<Uri> requests;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    requests.add(url);
    if (url.scheme == 'https') {
      throw const HandshakeException('CERTIFICATE_VERIFY_FAILED');
    }
    return client.openUrl(method, url.replace(host: '127.0.0.1', port: port));
  }

  @override
  void close({bool force = false}) => client.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _ProbeIOOverrides extends IOOverrides {
  @override
  Future<Socket> socketConnect(
    Object? host,
    int port, {
    Object? sourceAddress,
    int sourcePort = 0,
    Duration? timeout,
  }) async {
    if (port == 143 || port == 587) {
      return _ProbeSocket();
    }
    throw const SocketException('Endpoint is not reachable');
  }
}

class _ProbeSocket implements Socket {
  @override
  void destroy() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
