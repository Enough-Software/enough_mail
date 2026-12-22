import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart';
import 'package:test/test.dart';

void main() {
  test('decodes Korean MIME subjects using the reported charset (#282)', () {
    final message = MimeMessage.parseFromText(
      'Subject: =?ks_c_5601-1987?B?vsiz58fPvLy/5A==?=\r\n\r\n',
    );
    expect(message.decodeSubject(), '안녕하세요');
  });

  test('preserves ASCII text after an invalid Korean lead byte', () {
    final message = MimeMessage.parseFromData(
      Uint8List.fromList([
        ...'Content-Type: text/plain; charset=euc-kr\r\n'
                'Content-Transfer-Encoding: 8bit\r\n\r\n'
            .codeUnits,
        0x81,
        0x20,
        0x41,
        0x81,
      ]),
    );
    expect(message.decodeContentText(), '� A�');
  });

  test('decodes Korean quoted-printable text, including CP949 extensions', () {
    final message = MimeMessage.parseFromText(
      'Content-Type: text/plain; charset=ks_c_5601-1987\r\n'
      'Content-Transfer-Encoding: quoted-printable\r\n\r\n'
      '=BE=C8=B3=E7=C7=CF=BC=BC=BF=E4 =81A',
    );
    expect(message.decodeContentText(), '안녕하세요 갂');
  });
}
