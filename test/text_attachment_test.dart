import 'dart:convert';
import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart';
import 'package:test/test.dart';

String _message(String partHeaders, String body) =>
    'Content-Type: multipart/mixed; boundary="outer"\r\n'
    '\r\n'
    '--outer\r\n'
    'Content-Type: text/plain\r\n'
    '\r\n'
    'See attached.\r\n'
    '--outer\r\n'
    'Content-Type: text/plain; charset=utf-8; name="notes.txt"\r\n'
    'Content-Disposition: attachment; filename="notes.txt"\r\n'
    '$partHeaders'
    '\r\n'
    '$body\r\n'
    '--outer--\r\n';

Map<String, MimeMessage> _parsedBothWays(String text) => {
  'from text': MimeMessage.parseFromText(text),
  'from bytes': MimeMessage.parseFromData(utf8.encode(text)),
};

Uint8List? _notes(MimeMessage message) => message.parts!
    .firstWhere((part) => part.decodeFileName() == 'notes.txt')
    .decodeContentBinary();

void main() {
  group('text attachment without a transfer encoding', () {
    const encodings = {
      '7bit': 'Content-Transfer-Encoding: 7bit\r\n',
      '8bit': 'Content-Transfer-Encoding: 8bit\r\n',
      'binary': 'Content-Transfer-Encoding: binary\r\n',
      'no header': '',
    };
    const contents = [
      'line 1\r\nline 2\r\n',
      'line 1\r\nline 2',
      'réglé ✓\r\nligne 2\r\n',
      '',
    ];

    for (final MapEntry(key: name, value: header) in encodings.entries) {
      for (final content in contents) {
        test('$name ${jsonEncode(content)} comes back byte for byte', () {
          final parsed = _parsedBothWays(_message(header, content));
          for (final MapEntry(key: way, value: message) in parsed.entries) {
            expect(_notes(message), utf8.encode(content), reason: way);
          }
        });
      }
    }
  });

  test('a base64 attachment is unchanged', () {
    final content = utf8.encode('réglé ✓\r\nligne 2\r\n');
    final parsed = _parsedBothWays(
      _message('Content-Transfer-Encoding: base64\r\n', base64.encode(content)),
    );
    for (final MapEntry(key: way, value: message) in parsed.entries) {
      expect(_notes(message), content, reason: way);
    }
  });

  test('a quoted-printable attachment comes back byte for byte', () {
    const contents = {
      'a,b\r\n1,2\r\n': 'a,b\r\n1,2\r\n',
      'a,b\r\n1,2': 'a,b\r\n1,2',
      'r=C3=A9gl=C3=A9\r\n': 'réglé\r\n',
      'soft =\r\nbreak=\r\n': 'soft break',
    };
    for (final MapEntry(key: encoded, value: content) in contents.entries) {
      final parsed = _parsedBothWays(
        _message('Content-Transfer-Encoding: quoted-printable\r\n', encoded),
      );
      for (final MapEntry(key: way, value: message) in parsed.entries) {
        expect(
          _notes(message),
          utf8.encode(content),
          reason: '$way ${jsonEncode(encoded)}',
        );
      }
    }
  });

  test('a single part message keeps its last line break', () {
    const text =
        'Content-Type: text/plain; name="notes.txt"\r\n'
        'Content-Transfer-Encoding: 8bit\r\n'
        '\r\n'
        'réglé ✓\r\n';
    for (final message in _parsedBothWays(text).values) {
      expect(message.decodeContentBinary(), utf8.encode('réglé ✓\r\n'));
    }
  });
}
