import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart';
import 'package:enough_mail/src/private/imap/command.dart';
import 'package:enough_mail/src/private/imap/imap_response.dart';
import 'package:enough_mail/src/private/imap/imap_response_line.dart';
import 'package:enough_mail/src/private/imap/imap_response_reader.dart';
import 'package:enough_mail/src/private/imap/response_parser.dart';
import 'package:enough_mail/src/private/util/client_base.dart';
import 'package:test/test.dart';

import '../mock_socket.dart';
import 'mock_imap_server.dart';

class _ThrowingParser extends ResponseParser<String> {
  @override
  String? parse(ImapResponse imapResponse, Response<String> response) =>
      throw const FormatException('simulated parser bug');
}

late ImapClient client;
late MockImapServer mockServer;

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

void main() {
  setUp(() async {
    client = ImapClient(defaultResponseTimeout: const Duration(seconds: 1));
    final connection = MockConnection();
    client.connect(
      connection.socketClient,
      connectionInformation: const ConnectionInfo(
        'imaptest.enough.de',
        993,
        isSecure: true,
      ),
    );
    mockServer = MockImapServer(connection.socketServer);
    connection.socketServer.write(
      '* OK [CAPABILITY IMAP4rev1 UIDPLUS QRESYNC ENABLE] ready\r\n',
    );
    await Future.delayed(const Duration(milliseconds: 15));
    mockServer.response = '<tag> OK LOGIN completed';
    await client.login('testuser', 'testpassword');
    mockServer.response =
        '* LIST (\\HasNoChildren) "." "INBOX"\r\n<tag> OK LIST completed';
    await client.listMailboxes();
    mockServer.response =
        '* 42 EXISTS\r\n* OK [UIDVALIDITY 1] ok\r\n<tag> OK [READ-WRITE] done';
    await client.selectMailboxByPath('INBOX');
  });

  group('ImapResponseReader', () {
    test('a line that only ends with } is not a literal', () {
      final responses = <ImapResponse>[];
      ImapResponseReader(responses.add).onData(_bytes('12345}\r\n'));
      expect(responses, hasLength(1));
      expect(responses.first.parseText, '12345}');
      expect(ImapResponseLine('* OK {-5}').isWithLiteral, isFalse);
      expect(ImapResponseLine('* OK {-5}').line, '* OK {-5}');
      expect(ImapResponseLine('* OK {12}').literal, 12);
      expect(ImapResponseLine('* OK {12+}').literal, 12);
    });

    test('an empty literal does not swallow the rest of the line', () {
      final responses = <ImapResponse>[];
      ImapResponseReader(responses.add).onData(
        _bytes('* 1 FETCH (UID 5 BODY[TEXT] {0}\r\n FLAGS (\\Seen))\r\n'),
      );
      expect(responses, hasLength(1));
      final values = responses.first.iterate().values;
      final fetch = values.firstWhere((v) => v.value == 'FETCH');
      expect(fetch.children?.map((v) => v.value), contains('FLAGS'));
    });

    test('rejects literals above the size limit', () {
      final reader = ImapResponseReader((_) {}, maxLiteralSize: 1024);
      expect(
        () => reader.onData(_bytes('* 1 FETCH (BODY[] {9999999999}\r\n')),
        throwsFormatException,
      );
    });

    test('many literals in one response do not overflow the stack', () {
      final buffer = StringBuffer('* 1 FETCH (');
      for (var i = 0; i < 100000; i++) {
        buffer.write('X {1}\r\na ');
      }
      buffer.write('UID 1)\r\n');
      final responses = <ImapResponse>[];
      ImapResponseReader(responses.add).onData(_bytes(buffer.toString()));
      expect(responses, hasLength(1));
    });

    test('keeps token separation before a literal', () {
      final responses = <ImapResponse>[];
      ImapResponseReader(
        responses.add,
      ).onData(_bytes('* LIST (\\HasNoChildren) "." {9}\r\nINBOX.Foo\r\n'));
      expect(
        responses.first.parseText,
        '* LIST (\\HasNoChildren) "." INBOX.Foo',
      );
    });
  });

  group('ImapClient', () {
    test(
      'a FETCH timeout closes the connection before another FETCH (#321)',
      () async {
        final first = client.uidFetchMessage(
          1,
          '(UID FLAGS)',
          responseTimeout: const Duration(milliseconds: 25),
        );
        await expectLater(
          first,
          throwsA(
            isA<ImapException>().having((e) => e.message, 'message', 'timeout'),
          ),
        );

        final firstTag = mockServer.requests.last.split(' ').first;
        expect(mockServer.requests.last, contains('UID FETCH 1 '));
        final second = client.uidFetchMessage(
          2,
          '(UID FLAGS)',
          responseTimeout: const Duration(seconds: 1),
        );
        final rejected = expectLater(second, throwsA(isA<ImapException>()));
        mockServer
          ..writeln(r'* 1 FETCH (UID 1 FLAGS (\Deleted))')
          ..writeln('$firstTag OK FETCH completed')
          ..writeln('* 2 FETCH (UID 2 FLAGS ())')
          ..writeln(
            'a${int.parse(firstTag.substring(1)) + 1} OK FETCH completed',
          );

        await rejected;
        expect(client.isConnected, isFalse);
        expect(mockServer.requests, isNot(contains(contains('UID FETCH 2 '))));
      },
    );

    test('a FETCH timeout also fails commands already queued (#321)', () async {
      final first = client.uidFetchMessage(
        1,
        '(UID FLAGS)',
        responseTimeout: const Duration(milliseconds: 25),
      );
      mockServer.response = null;
      final firstRejected = expectLater(first, throwsA(isA<ImapException>()));
      final queuedRejected = expectLater(
        client.noop(),
        throwsA(isA<ImapException>()),
      );
      // A NOOP would succeed if it were sent after the failed FETCH.
      await Future<void>.delayed(Duration.zero);
      mockServer.response = '<tag> OK NOOP completed';

      await Future.wait([firstRejected, queuedRejected]);
      expect(mockServer.requests, isNot(contains(endsWith(' NOOP\r\n'))));
    });

    test('malformed FETCH data fails the command instead of hanging', () async {
      mockServer.response =
          '* 1 FETCH (UID notanumber RFC822.SIZE x FLAGS (\\Seen ()))\r\n'
          '<tag> OK FETCH completed';
      await expectLater(
        client.fetchMessage(1, '(UID RFC822.SIZE FLAGS)'),
        throwsA(isA<ImapException>()),
      );

      // Some unrelated parsers still treat malformed untagged data as optional:
      mockServer.response =
          '* THREAD (a)\r\n'
          '<tag> OK THREAD completed';
      await client.threadMessages(method: 'REFERENCES', since: DateTime(2020));

      // a parser failing on the tagged response fails the command:
      mockServer.response = '<tag> OK NOOP completed';
      await expectLater(
        client.sendCommand(Command('NOOP'), _ThrowingParser()),
        throwsA(isA<ImapException>()),
      );

      // and the connection remains usable:
      mockServer.response = '<tag> OK NOOP completed';
      await client.noop();
    });

    for (final (item, value) in [
      ('UID', 'x'),
      ('MODSEQ', '(y)'),
      ('FLAGS', r'\Seen'),
    ]) {
      test('rejects a malformed FETCH $item (#322)', () async {
        mockServer.response = '* 1 FETCH ($item $value)\r\n<tag> OK FETCH done';
        await expectLater(
          client.uidFetchMessage(1, '($item)'),
          throwsA(
            isA<ImapException>().having(
              (e) => e.message,
              'message',
              contains(item),
            ),
          ),
        );
        mockServer.response =
            '* 1 FETCH (UID 1 FLAGS ())\r\n<tag> OK FETCH done';
        final result = await client.uidFetchMessage(1, '(UID FLAGS)');
        expect(result.messages.single.uid, 1);
        expect(result.messages.single.flags, isEmpty);
      });
    }

    test(
      'rejects SEARCH with a malformed ID instead of a partial result (#322)',
      () async {
        mockServer.response = '* SEARCH 1 x 3\r\n<tag> OK SEARCH done';
        await expectLater(
          client.uidSearchMessages(searchCriteria: 'ALL'),
          throwsA(
            isA<ImapException>().having(
              (e) => e.message,
              'message',
              contains('SEARCH'),
            ),
          ),
        );
        mockServer.response =
            '* SEARCH 1 3 (MODSEQ 42)\r\n<tag> OK SEARCH done';
        final result = await client.uidSearchMessages(searchCriteria: 'ALL');
        expect(result.matchingSequence?.toList(), [1, 3]);
        expect(result.highestModSequence, 42);
      },
    );

    test('drains a malformed FETCH through its tagged reply (#322)', () async {
      final first = client.uidFetchMessage(1, '(UID)');
      final rejected = expectLater(first, throwsA(isA<ImapException>()));
      final second = client.uidFetchMessage(2, '(UID)');
      await Future<void>.delayed(Duration.zero);
      final firstTag = mockServer.requests.last.split(' ').first;

      client.onDataReceived(_bytes('* 1 FETCH (UID x)\r\n'));
      await Future<void>.delayed(Duration.zero);
      expect(mockServer.requests, isNot(contains(contains('UID FETCH 2 '))));

      mockServer.response = '* 2 FETCH (UID 2)\r\n<tag> OK FETCH done';
      client.onDataReceived(
        _bytes('* 1 FETCH (UID 1)\r\n$firstTag OK FETCH done\r\n'),
      );
      await rejected;
      expect((await second).messages.map((message) => message.uid), [2]);
    });

    test('reports live VANISHED during UID FETCH as an event (#322)', () async {
      mockServer.response = '* ENABLED QRESYNC\r\n<tag> OK ENABLE done';
      await client.enable(['QRESYNC']);
      final events = <ImapVanishedEvent>[];
      final subscription = client.eventStream.listen((event) {
        if (event is ImapVanishedEvent) {
          events.add(event);
        }
      });
      addTearDown(subscription.cancel);
      mockServer.response =
          '* VANISHED (EARLIER) 6\r\n* VANISHED 7\r\n'
          '* 1 FETCH (UID 1)\r\n<tag> OK FETCH done';
      final result = await client.uidFetchMessage(1, '(UID)');
      await Future<void>.delayed(Duration.zero);
      expect(result.messages.single.uid, 1);
      expect(result.vanishedMessagesUidSequence?.toList(), [6]);
      final live = events.single;
      expect(live.isEarlier, isFalse);
      expect(live.vanishedMessages?.isUidSequence, isTrue);
      expect(live.vanishedMessages?.toList(), [7]);
    });

    for (final (label, suffix) in [
      ('an unknown item', ')'),
      ('an unclosed list', ''),
    ]) {
      test(
        'does not print FETCH data with $label when logging is off (#323)',
        () async {
          final printed = <String>[];
          await runZoned(
            () async {
              final fetched = client.uidFetchMessage(1, '(UID)');
              await Future<void>.delayed(Duration.zero);
              final tag = mockServer.requests.last.split(' ').first;
              client.onDataReceived(
                _bytes(
                  '* 1 FETCH (UID 1 X-EXAMPLE (sample)$suffix\r\n'
                  '$tag OK FETCH done\r\n',
                ),
              );
              expect((await fetched).messages.single.uid, 1);
            },
            zoneSpecification: ZoneSpecification(
              print: (_, _, _, line) => printed.add(line),
            ),
          );
          expect(printed, isEmpty);
        },
      );
    }

    test('acknowledges an OAUTHBEARER failure challenge (#234)', () async {
      mockServer.response =
          '+ eyJzdGF0dXMiOiJpbnZhbGlkX3JlcXVlc3QifQ==\r\n'
          '<tag> NO [AUTHENTICATIONFAILED] Invalid token';
      await expectLater(
        client.authenticateWithOAuthBearer('user@example.com', 'test-token'),
        throwsA(
          isA<ImapException>().having(
            (error) => error.message,
            'message',
            contains('Invalid token'),
          ),
        ),
      );
      final command = mockServer.requests.firstWhere(
        (request) => request.contains('AUTHENTICATE OAUTHBEARER '),
      );
      final payload = command.trimRight().split(' ').last;
      expect(
        utf8.decode(base64.decode(payload)),
        startsWith('n,a=user@example.com,\x01'),
      );
      expect(mockServer.requests, contains('AQ==\r\n'));
      mockServer.response = '<tag> OK NOOP completed';
      await client.noop();
    });

    test('reports Yahoo-style LOGIN rejection (#246)', () async {
      mockServer.response =
          '<tag> NO [AUTHENTICATIONFAILED] Invalid credentials';
      await expectLater(
        client.login('user@example.com', 'test-password'),
        throwsA(
          isA<ImapException>().having(
            (error) => error.message,
            'message',
            contains('Invalid credentials'),
          ),
        ),
      );
    });

    test('escaped quotes and backslashes in an ENVELOPE', () async {
      mockServer.response =
          r'* 1 FETCH (ENVELOPE ("Fri, 25 Oct 2019 16:35:28 +0200" '
          r'"Path C:\\ and \"quoted\"" (("Me" NIL "me" "example.com")) '
          r'(("Me" NIL "me" "me.com")) (("Me" NIL "me" "me.com")) '
          r'(("You" NIL "you" "example.com")) NIL NIL NIL "<id@example.com>"))'
          '\r\n<tag> OK FETCH completed';
      final result = await client.fetchMessages(
        MessageSequence.fromId(1),
        '(ENVELOPE)',
      );
      final envelope = result.messages.first.envelope;
      expect(envelope, isNotNull);
      expect(envelope?.subject, r'Path C:\ and "quoted"');
      expect(envelope?.to?.first.email, 'you@example.com');
    });

    test('partial fetch responses are attributed to the right part', () async {
      mockServer.response =
          '* 1 FETCH (UID 7 BODY[1]<0> {5}\r\nhello)\r\n'
          '<tag> OK FETCH completed';
      final result = await client.fetchMessages(
        MessageSequence.fromId(1),
        '(UID BODY[1]<0.5>)',
      );
      final message = result.messages.first;
      expect(message.uid, 7);
      expect(message.getPart('1')?.decodeContentText(), 'hello');
    });

    test('looks up a separately fetched part by Content-ID', () async {
      mockServer.response =
          '* 1 FETCH (BODYSTRUCTURE (("TEXT" "HTML" NIL NIL NIL "7BIT" 10 1)'
          '("IMAGE" "PNG" NIL "<Image1@foo>" NIL "BASE64" 4) "RELATED"))\r\n'
          '<tag> OK FETCH completed';
      final structure = await client.fetchMessage(1, '(BODYSTRUCTURE)');
      final message = structure.messages.single;
      expect(message.getPartWithContentId('<Image1@foo>'), isNull);

      mockServer.response =
          '* 1 FETCH (BODY[2] {4}\r\neA==)\r\n<tag> OK FETCH completed';
      final fetched = await client.fetchMessage(1, '(BODY[2])');
      final part = fetched.messages.single.getPart('2')!;
      message.setPart('2', part);

      expect(message.getPartWithContentId('<Image1@foo>'), same(part));
      expect(message.getPartWithContentId('Image1@foo'), same(part));
      expect(message.getPartWithContentId('<image1@foo>'), same(part));
      expect(message.getPartWithContentId('other@foo'), isNull);
    });

    test('prefers an exact Content-ID in BODYSTRUCTURE', () async {
      mockServer.response =
          '* 1 FETCH (BODYSTRUCTURE ('
          '("IMAGE" "PNG" NIL "<IMG@a>" NIL "BASE64" 4)'
          '("IMAGE" "PNG" NIL "<img@a>" NIL "BASE64" 4) "RELATED") '
          'BODY[2] {4}\r\neA==)\r\n<tag> OK FETCH completed';
      final fetched = await client.fetchMessage(1, '(BODYSTRUCTURE BODY[2])');
      final message = fetched.messages.single;
      final part = message.getPart('2')!;
      expect(message.getPartWithContentId('<img@a>'), same(part));
      expect(message.getPartWithContentId('img@a'), same(part));
    });

    test('does not send DONE ahead of a queued IDLE (#242)', () async {
      Future<void> drainSocket() async {
        // MockSocket delivers each write via a timer.
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
      }

      final noop = client.noop();
      await drainSocket();
      final noopTag = mockServer.requests.last.split(' ').first;
      expect(mockServer.requests.last, endsWith(' NOOP\r\n'));
      await client.idleStart();
      final done = client.idleDone()..ignore();
      await drainSocket();
      expect(mockServer.requests, isNot(contains('DONE\r\n')));

      mockServer.writeln('$noopTag OK NOOP completed');
      await noop;
      await drainSocket();
      final idle = mockServer.requests.last;
      expect(idle, endsWith(' IDLE\r\n'));
      expect(mockServer.requests, isNot(contains('DONE\r\n')));
      mockServer.writeln('+ idling');
      await drainSocket();
      expect(mockServer.requests.last, 'DONE\r\n');
      mockServer.writeln('${idle.split(' ').first} OK IDLE completed');
      await done;
    });

    test(
      'appends a Unicode message to the mailbox returned by LIST (#251)',
      () async {
        const encodedMailbox = '&ZbBlh072WTk-'; // 新文件夹 in modified UTF-7.
        mockServer.response =
            '* LIST (\\HasNoChildren) "/" "$encodedMailbox"\r\n'
            '<tag> OK LIST completed';
        final mailbox = (await client.listMailboxes()).single;
        expect(mailbox.path, '新文件夹');
        const message =
            'Content-Type: text/plain; charset=utf-8\r\n'
            'Content-Transfer-Encoding: quoted-printable\r\n\r\n'
            '=E6=B5=8B=E8=AF=95=E9=82=AE=E4=BB=B6';
        mockServer.response = '+ send literal\r\n<tag> OK APPEND completed';
        await client.appendMessageText(message, targetMailbox: mailbox);
        expect(
          mockServer.requests,
          contains(
            endsWith(' APPEND "$encodedMailbox" {${message.length}}\r\n'),
          ),
        );
        expect(mockServer.requests, contains('$message\r\n'));
      },
    );

    test('literal mailbox names in LIST responses', () async {
      mockServer.response =
          '* LIST (\\HasNoChildren) "." {9}\r\nINBOX.Foo\r\n'
          '<tag> OK LIST completed';
      final boxes = await client.listMailboxes();
      expect(boxes, hasLength(1));
      expect(boxes.first.path, 'INBOX.Foo');
      expect(boxes.first.name, 'Foo');
    });

    test(
      'COPYUID preserves mapping order across ordinary ranges (#324)',
      () async {
        mockServer.response = '<tag> OK [COPYUID 14 2:3,7 8:9,12] done';
        final copied = await client.uidCopy(
          MessageSequence.parse('2:3,7', isUidSequence: true),
          targetMailboxPath: 'Archive',
        );
        final mapping = copied.responseCodeCopyUid;
        expect(mapping?.uidValidity, 14);
        expect(mapping?.originalSequence?.toList(), [2, 3, 7]);
        expect(mapping?.targetSequence.toList(), [8, 9, 12]);
      },
    );

    test('huge VANISHED ranges are rejected without allocating them', () async {
      mockServer.response =
          '* VANISHED (EARLIER) 1:4294967295\r\n'
          '<tag> OK NOOP completed';
      await client.noop();
      expect(
        () => MessageSequence.parse('1:4294967296'),
        throwsA(isA<InvalidArgumentException>()),
      );
      expect(
        () => MessageSequence.parse('1:99999999'),
        throwsA(isA<InvalidArgumentException>()),
      );
      expect(MessageSequence.parse('1:1000000').length, 1000000);
    });

    test(
      'an oversized literal fails pending commands and disconnects',
      () async {
        client = ImapClient();
        final connection = MockConnection();
        client.connect(
          connection.socketClient,
          connectionInformation: const ConnectionInfo(
            'imaptest.enough.de',
            993,
            isSecure: true,
          ),
        );
        mockServer = MockImapServer(connection.socketServer);
        connection.socketServer.write('* OK ready\r\n');
        await Future.delayed(const Duration(milliseconds: 15));
        mockServer.response =
            '* 1 FETCH (BODY[] {999999999999}\r\n<tag> OK FETCH completed';
        await expectLater(
          client.fetchMessages(MessageSequence.fromId(1), '(BODY[])'),
          throwsA(
            isA<ImapException>().having(
              (e) => e.message,
              'message',
              allOf(
                startsWith('protocol error: '),
                isNot(contains('connection lost')),
              ),
            ),
          ),
        );
        await Future.delayed(const Duration(milliseconds: 50));
        expect(client.isConnected, isFalse);
      },
    );
  });
}
