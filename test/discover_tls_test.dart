import 'dart:io';

import 'package:enough_mail/src/private/util/discover_helper.dart';
import 'package:test/test.dart';

class _FailingDiscoveryClient implements HttpClient {
  final requested = <Uri>[];

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    requested.add(url);
    if (url.scheme == 'https') {
      throw const HandshakeException('CERTIFICATE_VERIFY_FAILED');
    }
    throw const SocketException('No HTTP endpoint');
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'autoconfig treats TLS verification failure as a failed lookup (#199)',
    () async {
      final client = _FailingDiscoveryClient();
      final config = await HttpOverrides.runZoned(
        () =>
            DiscoverHelper.discoverFromAutoConfigSubdomain('user@example.test'),
        createHttpClient: (_) => client,
      );
      expect(config, isNull);
      expect(client.requested.map((uri) => uri.scheme), ['https', 'http']);
    },
  );
}
