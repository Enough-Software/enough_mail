import 'dart:convert';
import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart';
import 'package:test/test.dart';

String _render(String filename) {
  final builder = MessageBuilder.prepareMultipartMixedMessage()
    ..from = [const MailAddress(null, 'sender@example.com')]
    ..to = [const MailAddress(null, 'recipient@example.com')]
    ..addTextPlain('See attached.')
    ..addBinary(
      Uint8List.fromList([1, 2, 3]),
      MediaSubtype.applicationPdf.mediaType,
      filename: filename,
    );

  return builder.buildMimeMessage().renderMessage();
}

Map<String, MimePart> _attachmentParsedBothWays(String text) => {
  for (final MapEntry(:key, :value) in {
    'from text': MimeMessage.parseFromText(text),
    'from bytes': MimeMessage.parseFromData(utf8.encode(text)),
  }.entries)
    key: value.parts![1],
};

void main() {
  group('an attachment file name', () {
    const names = {
      'plain ASCII': 'report.pdf',
      'non-ASCII': 'reçu été.pdf',
      'a double quote': 'a"b.pdf',
      'a backslash': r'a\b.pdf',
      'escapes next to each other': r'\"x\\".pdf',
      'only quotes around it': '"quoted"',
      'parameter separators': 'a;b=c d.pdf',
      'astral characters': '😀 photo 📷.jpg',
      'a long non-ASCII name':
          'Rapport annuel détaillé des activités du service de développement '
          'logiciel, révisé après la réunion de décembre.pdf',
      'a long CJK name': '年次報告書の最終版と添付資料一覧および会議の議事録.pdf',
      'a control character': 'tab\there.pdf',
    };

    for (final MapEntry(key: description, value: name) in names.entries) {
      test('with $description comes back intact', () {
        final rendered = _render(name);
        for (final MapEntry(key: way, value: part) in _attachmentParsedBothWays(
          rendered,
        ).entries) {
          expect(part.decodeFileName(), name, reason: way);
          expect(
            MailCodec.decodeHeader(
              part.getHeaderContentType()?.parameters['name'],
            ),
            name,
            reason: '$way, Content-Type name',
          );
        }
      });

      test('with $description keeps the headers 7-bit and folded', () {
        final rendered = _render(name);
        final headerLines = rendered
            .split('\r\n')
            .where((line) => !line.startsWith('--'))
            .where((line) => !RegExp(r'^[A-Za-z0-9+/=]+$').hasMatch(line));
        for (final line in headerLines) {
          expect(
            line.codeUnits.every((code) => code < 0x80),
            isTrue,
            reason: line,
          );
          expect(line.length, lessThanOrEqualTo(78), reason: line);
        }
      });
    }

    test('is written as a quoted-string with escapes when ASCII', () {
      final part = MimeMessage.parseFromText(_render(r'a"b\c.pdf')).parts![1];
      expect(
        part.getHeaderValue('content-disposition'),
        r'attachment; filename="a\"b\\c.pdf"; size=3',
      );
      expect(
        part.getHeaderValue('content-type'),
        r'application/pdf; name="a\"b\\c.pdf"',
      );
    });

    test('is written per RFC 2231 and RFC 2047 when not ASCII', () {
      final part = MimeMessage.parseFromText(_render('reçu été.pdf')).parts![1];
      expect(
        part.getHeaderValue('content-disposition'),
        "attachment; filename*=UTF-8''re%C3%A7u%20%C3%A9t%C3%A9.pdf; size=3",
      );
      expect(
        part.getHeaderValue('content-type'),
        'application/pdf; name="=?UTF-8?B?cmXDp3Ugw6l0w6kucGRm?="',
      );
    });

    test('is continued over sections when long', () {
      final name = '${'é' * 40}.pdf';
      final disposition = MimeMessage.parseFromText(
        _render(name),
      ).parts![1].getHeaderValue('content-disposition')!;
      expect(disposition, contains("filename*0*=UTF-8''%C3%A9"));
      expect(disposition, contains('filename*1*=%C3%A9'));
      expect(disposition, isNot(contains('filename*=')));
    });
  });

  group('a quoted parameter value', () {
    test('is unescaped when read', () {
      final header = ContentDispositionHeader(
        r'attachment; filename="a\"b\\c.pdf"',
      );
      expect(header.filename, r'a"b\c.pdf');
    });

    test('keeps a backslash that escapes nothing', () {
      final header = ContentDispositionHeader(
        r'attachment; filename="C:\Temp\x.pdf"',
      );
      expect(header.filename, r'C:\Temp\x.pdf');
    });

    test('names the attachment in the content info', () {
      final message = MimeMessage.parseFromText(_render('a"b.pdf'));
      final info = message.findContentInfo().single;
      expect(info.fileName, 'a"b.pdf');
    });
  });

  test('a name set through setParameter with quotes is not quoted twice', () {
    final header = ContentTypeHeader.from(MediaSubtype.applicationPdf.mediaType)
      ..setParameter('name', '"x.pdf"');
    expect(header.render(), 'application/pdf; name="x.pdf"');
  });
}
