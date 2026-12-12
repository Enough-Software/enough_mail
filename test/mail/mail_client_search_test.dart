import 'package:enough_mail/enough_mail.dart';
import 'package:test/test.dart';

import 'imap_loopback_server.dart';

void main() {
  for (final capabilities in ['IMAP4rev1', 'IMAP4rev1 UIDPLUS']) {
    test('search and fetch use UIDs with $capabilities', () async {
      final server = await ImapLoopbackServer.start();
      addTearDown(server.close);
      server.capabilities = capabilities;
      final client = MailClient(
        MailAccount.fromManualSettings(
          name: 'test',
          email: 'user@example.com',
          password: '',
          incomingHost: server.host,
          incomingPort: server.port,
          incomingSocketType: SocketType.plainNoStartTls,
          outgoingHost: server.host,
        ),
      );
      await client.connect();
      addTearDown(client.disconnect);
      await client.selectInbox();

      final result = await client.searchMessages(
        const MailSearch('test', SearchQueryType.subject),
      );

      expect(result.messages.single.uid, 4711);
      expect(result.messageIdAt(0), 4711);
      expect(result.isUidBased, isTrue);
      expect(server.requests, contains(contains(' UID SEARCH ')));
      expect(server.requests, contains(contains(' UID FETCH 4711 ')));
    });
  }
}
