import 'dart:convert';
import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart';
import 'package:test/test.dart';

void main() {
  group('quoted-printable', () {
    test('malformed sequences never throw', () {
      const qp = MailCodec.quotedPrintable;
      expect(qp.decodeText('Hello=', utf8), 'Hello=');
      expect(qp.decodeText('Hello=A', utf8), 'Hello=A');
      expect(qp.decodeText('=C3=A', utf8), 'Ã=A');
      expect(qp.decodeText('=C3=ZZ', utf8), 'Ã=ZZ');
      expect(qp.decodeText('x=-1y', utf8), 'x=-1y');
      expect(qp.decodeText('=C3=A4', utf8), 'ä');
      expect(qp.decodeText('a=\r\nb=\nc', utf8), 'abc');
    });

    test('decodes GBK lead bytes followed by a literal ASCII byte (#261)', () {
      for (final (encoded, expected) in [
        ('=CD=A8=D6=AA=EAP=EC=B6', '通知關於'),
        ('=BE=A7=D4=AA=8FS=B7=BF=EAP=E9]=CA=C2=ED=97', '晶元廠房關閉事項'),
      ]) {
        final message = MimeMessage.parseFromText(
          'Content-Type: text/plain; charset=gbk\r\n'
          'Content-Transfer-Encoding: quoted-printable\r\n\r\n$encoded',
        );
        expect(message.decodeContentText(), expected);
      }
    });

    test('malformed encoded words in headers are kept as is', () {
      expect(MailCodec.decodeHeader('=?utf-8?Q?abc=?='), 'abc=');
      expect(MailCodec.decodeHeader('=?utf-8?B?!!!!?='), '');
      expect(MailCodec.decodeHeader('=?utf-8?Q?=C3=A4?='), 'ä');
    });
  });

  group('base64', () {
    test('ignores invalid characters and fixes padding', () {
      const b64 = MailCodec.base64;
      expect(b64.decodeText('aGVs bG8=', utf8), 'hello');
      expect(b64.decodeText('aGVs\nbG8', utf8), 'hello');
      expect(b64.decodeText('aGVsbG8=trailing', utf8), 'hello');
      expect(b64.decodeText('!!!!', utf8), '');
      expect(b64.decodeText('A', utf8), '');
    });

    test('keeps a subject with non-zero base64 pad bits', () {
      // The final two bits of K are unused in the original subject (#282).
      final message = MimeMessage.parseFromText(
        'Subject: =?utf-8?B?0JfQsNC/0LjRgtCy0LDQvdC1INGC0LXRhNC70L7QvdC+0LK=?=\r\n\r\n',
      );
      expect(message.decodeSubject(), 'Запитване тефлонов');
    });

    test('ignores non-zero base64 pad bits with or without padding', () {
      const b64 = MailCodec.base64;
      expect(b64.decodeData('Zh=='), [0x66]);
      expect(b64.decodeData('Zh'), [0x66]);
      expect(b64.decodeData('Zm9='), [0x66, 0x6f]);
      expect(b64.decodeData('Zm9'), [0x66, 0x6f]);
    });

    test('bare LF base64 attachments decode from binary data', () {
      const text =
          'Content-Type: application/octet-stream\r\n'
          'Content-Transfer-Encoding: base64\r\n\r\n'
          'aGVs\nbG8=\r\n';
      final message = MimeMessage.parseFromData(utf8.encode(text));
      expect(utf8.decode(message.decodeContentBinary()!), 'hello');
    });
  });

  group('binary transfer encodings', () {
    test('binary and 8bit bodies are returned byte for byte', () {
      final header = utf8.encode(
        'Content-Type: application/octet-stream\r\n'
        'Content-Transfer-Encoding: binary\r\n\r\n',
      );
      final body = [0xFF, 0xC3, 0xA9, 0x00, 0x0D, 0x0A];
      final message = MimeMessage.parseFromData(
        Uint8List.fromList([...header, ...body]),
      );
      expect(message.decodeContentBinary(), body);
    });

    test('quoted-printable attachments are decoded from binary data', () {
      const text =
          'Content-Type: application/pdf\r\n'
          'Content-Transfer-Encoding: quoted-printable\r\n\r\n'
          '=25PDF=2D1=2E7\r\n';
      final message = MimeMessage.parseFromData(utf8.encode(text));
      expect(
        String.fromCharCodes(message.decodeContentBinary()!),
        startsWith('%PDF-1.7'),
      );
    });
  });

  group('parts', () {
    test('getPartWithContentId accepts any cid notation', () {
      const text =
          'Content-Type: multipart/related; boundary="b"\r\n\r\n'
          '--b\r\nContent-Type: text/html\r\n\r\n<img src="cid:Image1@foo">\r\n'
          '--b\r\nContent-Type: image/png\r\nContent-ID: <Image1@foo>\r\n\r\nx\r\n'
          '--b--\r\n';
      final message = MimeMessage.parseFromText(text);
      expect(message.getPartWithContentId('Image1@foo'), isNotNull);
      expect(message.getPartWithContentId('<Image1@foo>'), isNotNull);
      expect(message.getPartWithContentId('<image1@foo>'), isNotNull);
    });

    test('finds inline images without Content-Disposition (#248)', () {
      final message = MimeMessage.parseFromText(
        'Content-Type: multipart/related; boundary=b\r\n\r\n'
        '--b\r\nContent-Type: text/html\r\n\r\n<img src="cid:image@foo">\r\n'
        '--b\r\nContent-Type: image/png\r\nContent-ID: <image@foo>\r\n\r\nx\r\n'
        '--b--\r\n',
      );
      final image = message
          .findContentInfo(disposition: ContentDisposition.inline)
          .single;
      expect(image.fetchId, '2');
      expect(image.cid, '<image@foo>');
      expect(message.findContentInfo(), isEmpty);

      final structure = BodyPart()
        ..contentType = ContentTypeHeader('multipart/related')
        ..addPart(BodyPart()..contentType = ContentTypeHeader('text/html'))
        ..addPart(
          BodyPart()
            ..contentType = ContentTypeHeader('image/png')
            ..cid = '<image@foo>',
        );
      final metadata = MimeMessage()..body = structure;
      final info = metadata
          .findContentInfo(disposition: ContentDisposition.inline)
          .single;
      expect(info.fetchId, '2');
      expect(info.cid, '<image@foo>');
    });

    test('does not send a multipart preamble to the base64 decoder (#260)', () {
      final message = MimeMessage.parseFromText(
        'Content-Type: multipart/alternative; boundary=b\r\n'
        'Content-Transfer-Encoding: base64\r\n\r\n'
        'This is a multi-part message in MIME format.\r\n'
        '--b\r\nContent-Type: text/plain\r\n'
        'Content-Transfer-Encoding: base64\r\n\r\naGVsbG8=\r\n'
        '--b\r\nContent-Type: text/html\r\n\r\n<p>hello</p>\r\n'
        '--b--\r\n',
      );
      expect(message.decodeTextPlainPart(), 'hello');
    });

    test('does not truncate a long single-line HTML body (#219)', () {
      final html = '<html><body>${'x' * 100000}END</body></html>';
      final message = MimeMessage.parseFromData(
        utf8.encode('Content-Type: text/html; charset=utf-8\r\n\r\n$html'),
      );
      expect(message.decodeTextHtmlPart(), html);
    });

    test('text lookup ignores attached messages and text attachments', () {
      const text =
          'Content-Type: multipart/mixed; boundary="b"\r\n\r\n'
          '--b\r\nContent-Type: text/html\r\n\r\n<p>outer</p>\r\n'
          '--b\r\nContent-Type: message/rfc822\r\n\r\n'
          'Content-Type: text/plain\r\n\r\nforwarded text\r\n'
          '--b\r\nContent-Type: text/plain\r\n'
          'Content-Disposition: attachment; filename="notes.txt"\r\n\r\n'
          'attached notes\r\n'
          '--b--\r\n';
      final message = MimeMessage.parseFromText(text);
      expect(message.decodeTextHtmlPart(), '<p>outer</p>\r\n');
      expect(message.decodeTextPlainPart(), isNull);
    });
  });

  group('header parameters', () {
    test('are split at unquoted semicolons only and trimmed', () {
      final header = ContentDispositionHeader(
        'attachment; filename="a;b.txt" ; size=3',
      );
      expect(header.filename, 'a;b.txt');
      expect(header.size, 3);
      final contentType = ContentTypeHeader('text/plain ; charset=utf-8');
      expect(contentType.mediaType.sub, MediaSubtype.textPlain);
      expect(contentType.charset, 'utf-8');
    });

    test('decodes RFC 2231 encoded and continued parameters', () {
      final header = ContentDispositionHeader(
        "attachment; filename*=UTF-8''%E2%82%AC%20rates.txt",
      );
      expect(header.filename, '€ rates.txt');
      final continued = ContentDispositionHeader(
        "attachment; filename*0*=iso-8859-1''Gr%FC%DFe%20; "
        'filename*1*=aus%20; filename*2="München.txt"',
      );
      expect(continued.filename, 'Grüße aus München.txt');
    });

    test('a message/rfc822 part with astral display names parses', () {
      const text =
          'From: "😀 Bob" <bob@example.com>\r\nSubject: hi\r\n\r\nbody';
      final message = MimeMessage.parseFromText(text);
      expect(message.from?.first.email, 'bob@example.com');
      expect(message.from?.first.personalName, '😀 Bob');
    });
  });
}
