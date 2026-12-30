import 'dart:convert';

import 'package:enough_mail/enough_mail.dart';
import 'package:test/test.dart';

import 'imap_loopback_server.dart';

void main() {
  late ImapLoopbackServer server;
  late MailClient client;

  setUp(() async {
    server = await ImapLoopbackServer.start();
    addTearDown(server.close);
    client = MailClient(
      MailAccount.fromManualSettings(
        name: 'test',
        email: 'user@example.com',
        password: 'test-password',
        incomingHost: server.host,
        incomingPort: server.port,
        incomingSocketType: SocketType.plainNoStartTls,
        outgoingHost: server.host,
      ),
    );
    addTearDown(client.disconnect);
  });

  test(
    'BODYSTRUCTURE describes parts without fetching their bodies (#269)',
    () async {
      server.reply = (tag, command) => command.contains('BODYSTRUCTURE')
          ? '* 1 FETCH (UID 4711 BODYSTRUCTURE '
                '(("TEXT" "PLAIN" NIL NIL NIL "7BIT" 5 1) "MIXED"))\r\n'
                '$tag OK FETCH completed\r\n'
          : null;
      await client.connect();
      final inbox = await client.selectInbox();
      final messages = await client.fetchMessages(
        mailbox: inbox,
        count: 1,
        fetchPreference: FetchPreference.bodystructure,
      );
      expect(messages.single.body?.parts, hasLength(1));
      expect(messages.single.parts, isNull);
    },
  );

  test(
    'fetchMessagePart decodes an attachment without BODYSTRUCTURE (#268)',
    () async {
      const headers =
          'Content-Type: application/pdf\r\n'
          'Content-Transfer-Encoding: base64\r\n'
          'Content-Disposition: attachment; filename="sample.pdf"\r\n\r\n';
      const bytes = [0x25, 0x50, 0x44, 0x46, 0x00, 0xff];
      final encoded = base64.encode(bytes);
      server.reply = (tag, command) {
        if (!command.startsWith('UID FETCH 4711 ') ||
            !command.contains('BODY[2]')) {
          return null;
        }
        final mime = command.contains('BODY.PEEK[2.MIME]')
            ? ' BODY[2.MIME] {${headers.length}}\r\n$headers'
            : '';
        return '* 1 FETCH (UID 4711 BODY[2] {${encoded.length}}\r\n'
            '$encoded$mime)\r\n$tag OK FETCH completed\r\n';
      };
      await client.connect();
      await client.selectInbox();
      final message = MimeMessage()..uid = 4711;
      final part = await client.fetchMessagePart(message, '2');
      expect(part.decodeContentBinary(), bytes);
      expect(part.decodeFileName(), 'sample.pdf');
    },
  );

  test('fetchMessagePart returns a nested message header (#142)', () async {
    const header = 'Subject: Embedded message\r\n\r\n';
    server.reply = (tag, command) {
      if (command != 'UID FETCH 4711 (BODY[1.HEADER])') {
        return null;
      }
      return '* 1 FETCH (UID 4711 BODY[1.HEADER] {${header.length}}\r\n'
          '$header)\r\n$tag OK FETCH completed\r\n';
    };
    await client.connect();
    await client.selectInbox();
    final structure = BodyPart()..addPart().encoding = '7BIT';
    final message = MimeMessage()
      ..uid = 4711
      ..body = structure;
    final part = await client.fetchMessagePart(message, '1.HEADER');

    expect(part.getHeaderValue('subject'), 'Embedded message');
    expect(part.getHeaderValue('content-transfer-encoding'), isNull);
    expect(message.getPart('1.HEADER'), same(part));
    expect(message.getPart('1'), isNull);
    expect(message.decodeSubject(), isNull);
  });

  test('reads message counts from SELECT rather than LIST (#259)', () async {
    await client.connect();
    final imap = client.lowLevelIncomingMailClient as ImapClient;
    final mailboxes = await imap.listMailboxes();
    expect(
      mailboxes.firstWhere((box) => box.path == 'INBOX').messagesExists,
      0,
    );
    expect((await imap.selectInbox()).messagesExists, 1);
  });

  test('selectInbox returns the inbox without a prior LIST (#176)', () async {
    await client.connect();
    final imap = client.lowLevelIncomingMailClient as ImapClient;
    expect((await imap.selectInbox()).path, 'INBOX');
  });

  test('preserves the server reason for a failed LOGIN (#204)', () async {
    server.reply = (tag, command) =>
        command.startsWith('LOGIN ') ? '$tag NO LOGIN failed.\r\n' : null;
    await expectLater(
      client.connect(),
      throwsA(
        isA<MailException>().having(
          (error) => error.message,
          'message',
          contains('LOGIN failed.'),
        ),
      ),
    );
  });
}
