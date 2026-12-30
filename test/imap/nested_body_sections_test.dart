import 'dart:convert';
import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart';
import 'package:enough_mail/src/private/imap/fetch_parser.dart';
import 'package:enough_mail/src/private/imap/imap_response_reader.dart';
import 'package:test/test.dart';

MimeMessage _parseFetch(String items) {
  final parser = FetchParser(isUidFetch: true);
  ImapResponseReader((response) {
    expect(parser.parseUntagged(response, null), isTrue);
  }).onData(Uint8List.fromList(utf8.encode('* 1 FETCH ($items)\r\n')));

  return parser.lastParsedMessage!;
}

String _literal(String value) => '{${utf8.encode(value).length}}\r\n$value';

void main() {
  test('keeps numbered, HEADER, TEXT and MIME sections separate (#142)', () {
    const header = 'Subject: Embedded message\r\n\r\n';
    const text = 'Embedded body';
    const mime = 'Content-Type: image/gif\r\nContent-ID: <image>\r\n\r\n';
    final message = _parseFetch(
      'UID 7 BODY[4.2] ${_literal('$header$text')} '
      'body[4.2.header] ${_literal(header)} '
      'BODY[4.2.TEXT]<0> "$text" '
      'BODY[4.1.MIME] ${_literal(mime)} FLAGS (\\Seen)',
    );

    expect(message.getPart('4.2')?.decodeContentText(), '$header$text');
    final headerPart = message.getPart('4.2.HEADER')!;
    expect(headerPart.getHeaderValue('subject'), 'Embedded message');
    expect(headerPart.decodeContentText(), isEmpty);
    expect(message.getPart('4.2.text')?.decodeContentText(), text);
    expect(
      message.getPart('4.1.MIME')?.getHeaderValue('content-id'),
      '<image>',
    );
    expect(message.getPart('4.1'), isNull);
    expect(message.headers, isNull);
    expect(message.flags, [r'\Seen']);
  });

  test('parses nested HEADER.FIELDS and HEADER.FIELDS.NOT independently', () {
    final message = _parseFetch(
      'BODY[HEADER.FIELDS (SUBJECT)] ${_literal('Subject: Outer\r\n\r\n')} '
      'BODY[3.HEADER.FIELDS (SUBJECT FROM)] '
      '${_literal('Subject: Inner\r\nFrom: inner@example.com\r\n\r\n')} '
      'BODY[3.HEADER.FIELDS.NOT (SUBJECT FROM)] '
      '${_literal('X-Extra: kept\r\n\r\n')}',
    );

    expect(message.decodeSubject(), 'Outer');
    final fields = message.getPart('3.header.fields (Subject From)')!;
    expect(fields.getHeaderValue('subject'), 'Inner');
    expect(fields.getHeaderValue('from'), 'inner@example.com');
    final otherFields = message.getPart('3.HEADER.FIELDS.NOT (SUBJECT FROM)')!;
    expect(otherFields.getHeaderValue('x-extra'), 'kept');
    expect(otherFields.getHeaderValue('subject'), isNull);
    expect(message.getPart('3.HEADER'), isNull);
    expect(message.getPart('3'), isNull);
  });

  test('does not fall back to a numbered part for an unfetched section', () {
    final part = MimePart();
    final message = MimeMessage()..parts = [part];

    expect(message.getPart('1'), same(part));
    expect(message.getPart('1.HEADER'), isNull);
    expect(message.getPart('1.TEXT'), isNull);
    expect(message.getPart('1.MIME'), isNull);
  });
}
