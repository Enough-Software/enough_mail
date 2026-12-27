import 'package:enough_mail/enough_mail.dart';
import 'package:test/test.dart';

void main() {
  group('Encoded words with a language (RFC 2231 section 5)', () {
    test('decode the example of the RFC', () {
      expect(
        MailCodec.decodeHeader(
          '=?US-ASCII*EN?Q?Keith_Moore?= <moore@cs.utk.edu>',
        ),
        'Keith Moore <moore@cs.utk.edu>',
      );
    });

    test('decode a Q encoded word', () {
      expect(MailCodec.decodeHeader('=?UTF-8*en?Q?caf=C3=A9?='), 'café');
    });

    test('decode a Base64 encoded word', () {
      expect(MailCodec.decodeHeader('=?utf-8*de?B?R3LDvMOfZQ==?='), 'Grüße');
    });

    test('decode the words around it', () {
      expect(
        MailCodec.decodeHeader(
          '=?UTF-8?Q?Un_?= =?UTF-8*fr?Q?caf=C3=A9?= =?UTF-8?Q?_noir?=',
        ),
        'Un café noir',
      );
    });

    test('join a character that is split across words', () {
      expect(
        MailCodec.decodeHeader('=?UTF-8*en?Q?caf=C3?= =?UTF-8*en-US?Q?=A9?='),
        'café',
      );
    });

    test('decode the subject of a message', () {
      final message = MimeMessage.parseFromText(
        'Subject: =?UTF-8*ja?B?44GT44KT44Gr44Gh44Gv?=\r\n\r\n',
      );
      expect(message.decodeSubject(), 'こんにちは');
    });

    test('leave a word with an unknown charset as it is', () {
      const input = '=?x-unknown*en?Q?caf=C3=A9?=';
      expect(MailCodec.decodeHeader(input), input);
    });
  });
}
