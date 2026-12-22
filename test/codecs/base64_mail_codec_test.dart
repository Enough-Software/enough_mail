import 'dart:convert';

import 'package:enough_mail/src/codecs/mail_codec.dart';
import 'package:test/test.dart';

// cSpell:disable

void main() {
  group('Base64 decoding', () {
    test('encoding.iso-8859-1 base64 directly repeated', () {
      const input =
          '=?ISO-8859-1?B?SWYgeW91IGNhbiByZWFkIHRoaXMgeW8=?==?ISO-'
          '8859-2?B?dSB1bmRlcnN0YW5kIHRoZSBleGFtcGxlLg==?=';
      expect(
        MailCodec.decodeHeader(input),
        'If you can read this you understand the example.',
      );
    });

    test('encoding.UTF-8.Base64 with non-devidable-by-four base64 text', () {
      expect(MailCodec.base64.decodeText('8J+UkA', utf8), '🔐');
      const input = '=?utf-8?B?8J+UkA?= New Access Request - local.name';
      expect(
        MailCodec.decodeHeader(input),
        '🔐 New Access Request - local.name',
      );
    });

    test('recovers complete bytes from two or three trailing symbols', () {
      // Prefixes of IM2PIOKA, cut mid-quantum with nonzero unused bits.
      expect(MailCodec.base64.decodeData('IM2P\r\nIO'), [
        0x20,
        0xCD,
        0x8F,
        0x20,
      ]);
      expect(MailCodec.base64.decodeData('IM2PIOK'), [
        0x20,
        0xCD,
        0x8F,
        0x20,
        0xE2,
      ]);
    });

    test('drops a lone trailing symbol after a complete quantum', () {
      expect(MailCodec.base64.decodeData('iyDNjyDig'), [
        0x8B,
        0x20,
        0xCD,
        0x8F,
        0x20,
        0xE2,
      ]);
    });

    test('encoding.US-ASCII.Base64', () {
      var input = '=?US-ASCII?B?S2VpdGggTW9vcmU?= <moore@cs.utk.edu>';
      expect(MailCodec.decodeHeader(input), 'Keith Moore <moore@cs.utk.edu>');
      input = '=?US-ASCII?B?S2VpdGggTW9vcmU=?= <moore@cs.utk.edu>';
      expect(MailCodec.decodeHeader(input), 'Keith Moore <moore@cs.utk.edu>');
    });
  });

  group('Base64 encoding', () {
    test('encodeHeader.base64 with ASCII input', () {
      const input = 'Hello World';
      expect(MailCodec.base64.encodeHeader(input), 'Hello World');
    });
    test('encodeHeader.base64 with UTF8 input', () {
      const input = 'Hello Wörld';
      expect(
        MailCodec.base64.encodeHeader(input),
        'Hello =?UTF-8?B?V8O2cmxk?=',
      );
      // counter test:
      expect(
        MailCodec.decodeHeader('Hello W=?utf8?B?w7Y=?=rld'),
        'Hello Wörld',
      );
    });
  });
}
