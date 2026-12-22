import 'dart:convert';
import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart';
import 'package:test/test.dart';

const _innerMessage =
    'From: a@example.com\r\n'
    'To: b@example.com\r\n'
    'Subject: Inner\r\n'
    'Content-Type: multipart/mixed; boundary="inner"\r\n'
    '\r\n'
    '--inner\r\n'
    'Content-Type: text/plain\r\n'
    '\r\n'
    'Hello\r\n'
    '--inner\r\n'
    'Content-Type: application/pdf; name="x.pdf"\r\n'
    'Content-Disposition: attachment; filename="x.pdf"\r\n'
    'Content-Transfer-Encoding: base64\r\n'
    '\r\n'
    'JVBERg==\r\n'
    '--inner--\r\n';

MimeMessage _sendAndReceive(Map<String, Uint8List> attachments) {
  final builder = MessageBuilder.prepareMultipartMixedMessage()
    ..from = [const MailAddress(null, 'sender@example.com')]
    ..to = [const MailAddress(null, 'recipient@example.com')]
    ..addTextPlain('See attached.');
  for (final MapEntry(key: filename, value: data) in attachments.entries) {
    builder.addBinary(
      data,
      MediaSubtype.messageRfc822.mediaType,
      filename: filename,
    );
  }

  return MimeMessage.parseFromText(builder.buildMimeMessage().renderMessage());
}

MimePart _attachment(MimeMessage message, String filename) =>
    message.parts!.firstWhere((part) => part.decodeFileName() == filename);

void main() {
  group('message/rfc822 attachment', () {
    test('ASCII message goes as 7bit and comes back byte for byte', () {
      final data = utf8.encode(_innerMessage);
      final part = _attachment(
        _sendAndReceive({'inner.eml': data}),
        'inner.eml',
      );

      expect(part.mediaType.sub, MediaSubtype.messageRfc822);
      expect(part.getHeaderValue('Content-Transfer-Encoding'), '7bit');
      expect(part.decodeContentBinary(), data);
    });

    test('UTF-8 message and file name go as 8bit', () {
      final data = utf8.encode(
        _innerMessage.replaceFirst('Hello', 'Facture réglée ✓'),
      );
      final part = _attachment(
        _sendAndReceive({'Facture été.eml': data}),
        'Facture été.eml',
      );

      expect(part.mediaType.sub, MediaSubtype.messageRfc822);
      expect(part.getHeaderValue('Content-Transfer-Encoding'), '8bit');
      expect(part.decodeContentBinary(), data);
    });

    test('bare LF line breaks are sent as CRLF', () {
      final data = utf8.encode(_innerMessage.replaceAll('\r\n', '\n'));
      final part = _attachment(
        _sendAndReceive({'inner.eml': data}),
        'inner.eml',
      );

      expect(part.decodeContentBinary(), utf8.encode(_innerMessage));
    });

    test('several messages keep their own content', () {
      final first = utf8.encode(_innerMessage);
      final second = utf8.encode(_innerMessage.replaceAll('Inner', 'Other'));
      final message = _sendAndReceive({'1.eml': first, '2.eml': second});

      expect(_attachment(message, '1.eml').decodeContentBinary(), first);
      expect(_attachment(message, '2.eml').decodeContentBinary(), second);
    });

    test('content that is not 7bit or 8bit text goes as a base64 file', () {
      final cases = {
        'long-line.eml': utf8.encode('Subject: x\r\n\r\n${'a' * 999}\r\n'),
        'latin1.eml': latin1.encode('Subject: café\r\n\r\nx\r\n'),
        'nul.eml': Uint8List.fromList([
          ...utf8.encode('Subject: x\r\n\r\n'),
          0,
        ]),
      };
      final message = _sendAndReceive(cases);

      for (final MapEntry(key: filename, value: data) in cases.entries) {
        final part = _attachment(message, filename);
        expect(part.mediaType.sub, MediaSubtype.applicationOctetStream);
        expect(part.getHeaderValue('Content-Transfer-Encoding'), 'base64');
        expect(part.decodeContentBinary(), data, reason: filename);
      }
    });

    test('unlabelled base64 written by older versions is decoded', () {
      final data = utf8.encode(_innerMessage);
      final message = MimeMessage.parseFromText(
        'Content-Type: multipart/mixed; boundary="outer"\r\n'
        '\r\n'
        '--outer\r\n'
        'Content-Type: message/rfc822; name="inner.eml"\r\n'
        'Content-Disposition: attachment; filename="inner.eml"\r\n'
        '\r\n'
        '${MailCodec.base64.encodeData(data)}\r\n'
        '--outer--\r\n',
      );

      expect(_attachment(message, 'inner.eml').decodeContentBinary(), data);
    });
  });
}
