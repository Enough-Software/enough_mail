import 'package:enough_mail_discovery/enough_mail_discovery.dart' as discovery;

import '../mail/mail_account.dart';
import 'client_config.dart';

/// Helps discover email connection settings based on an email address.
class Discover {
  Discover._();

  /// Tries to discover mail settings for the specified [emailAddress].
  ///
  /// Set [forceSslConnection] to `true` to use implicit TLS in the returned
  /// preferred server settings. This does not change how the configuration
  /// was fetched; see [ClientConfig.isFromInsecureSource].
  ///
  /// Set [isLogEnabled] to `true` to log the discovery process.
  ///
  /// Use the discovered settings directly or convert them to a [MailAccount]
  /// with [MailAccount.fromDiscoveredSettings].
  static Future<ClientConfig?> discover(
    String emailAddress, {
    bool forceSslConnection = false,
    bool isLogEnabled = false,
  }) => discovery.Discover.discover(
    emailAddress,
    forceSslConnection: forceSslConnection,
    isLogEnabled: isLogEnabled,
  );

  /// Tries to complete [partialAccount] using its incoming and outgoing hosts.
  ///
  /// Both hostnames must be set. Returns `null` unless both servers need
  /// discovery and settings can be found for both.
  static Future<MailAccount?> complete(
    MailAccount partialAccount, {
    bool isLogEnabled = false,
  }) async {
    final incoming = partialAccount.incoming.serverConfig;
    final outgoing = partialAccount.outgoing.serverConfig;
    assert(
      partialAccount.email.isNotEmpty,
      'MailAccount requires email address',
    );
    assert(
      incoming.hostname.isNotEmpty,
      'MailAccount required incoming server host to be specified',
    );
    assert(
      outgoing.hostname.isNotEmpty,
      'MailAccount required outgoing server host to be specified',
    );
    // The legacy completion method only returns a result for a pair of
    // discovered servers. Leave accounts with one configured side unchanged.
    if (!_needsDiscovery(incoming) || !_needsDiscovery(outgoing)) {
      return null;
    }

    final (
      incoming: discoveredIncoming,
      outgoing: discoveredOutgoing,
    ) = await discovery.Discover.probeHosts(
      incomingHost: incoming.hostname,
      outgoingHost: outgoing.hostname,
      isLogEnabled: isLogEnabled,
    );
    if (discoveredIncoming == null || discoveredOutgoing == null) {
      return null;
    }

    return partialAccount.copyWith(
      incoming: partialAccount.incoming.copyWith(
        serverConfig: discoveredIncoming,
      ),
      outgoing: partialAccount.outgoing.copyWith(
        serverConfig: discoveredOutgoing,
      ),
    );
  }

  static bool _needsDiscovery(ServerConfig config) =>
      config.port == 0 ||
      config.socketType == SocketType.unknown ||
      config.type == ServerType.unknown;
}
