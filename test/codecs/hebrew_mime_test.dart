import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart';
import 'package:test/test.dart';

void main() {
  test('decodes windows-1255 MIME subjects', () {
    final message = MimeMessage.parseFromText(
      'Subject: =?windows-1255?B?+ezl7SDy5ezt?=\r\n\r\n',
    );
    expect(message.decodeSubject(), 'שלום עולם');
  });

  test('decodes windows-1255 quoted-printable subjects', () {
    final message = MimeMessage.parseFromText(
      'Subject: =?WINDOWS-1255?Q?=F9=EC=E5=ED_=F2=E5=EC=ED?=\r\n\r\n',
    );
    expect(message.decodeSubject(), 'שלום עולם');
  });

  test('decodes 8bit windows-1255 text, including the shekel sign', () {
    final message = MimeMessage.parseFromData(
      Uint8List.fromList([
        ...'Content-Type: text/plain; charset=windows-1255\r\n'
                'Content-Transfer-Encoding: 8bit\r\n\r\n'
            .codeUnits,
        0xf9, 0xec, 0xe5, 0xed, 0x20, 0x31, 0x30, 0xa4, //
      ]),
    );
    expect(message.decodeContentText(), 'שלום 10₪');
  });

  test('decodes iso-8859-8-i like iso-8859-8', () {
    final message = MimeMessage.parseFromText(
      'Subject: =?iso-8859-8-i?B?+ezl7SDy5ezt?=\r\n'
      'Content-Type: text/plain; charset="iso-8859-8-i"\r\n'
      'Content-Transfer-Encoding: quoted-printable\r\n\r\n'
      '=F9=EC=E5=ED',
    );
    expect(message.decodeSubject(), 'שלום עולם');
    expect(message.decodeContentText(), 'שלום');
  });
}
