import 'dart:convert';

import 'package:enough_mail/enough_mail.dart';
import 'package:test/test.dart';

// cSpell:disable

void main() {
  const french =
      'Réunion de décembre: compte rendu détaillé des activités du service '
      'développement';
  const russian =
      'Ежемесячный отчёт о деятельности отдела разработки программного '
      'обеспечения за декабрь 2026 года';
  const japanese = '会議の議事録：2026年12月の開発チーム定例ミーティング、次回の予定と課題の整理について';
  const emoji =
      'Re: Fwd: [équipe] Les résultats du sprint 🎉🚀 sont prêts, merci à tous '
      'pour le travail accompli 👩‍💻';
  const mostlyAscii =
      'Quarterly planning notes for the infrastructure and platform teams, '
      'naïve estimates included';
  const greekAndSpanish =
      'Ελληνικά και Español: año, señal, ποιότητα και πολλές άλλες λέξεις με '
      'τόνους';
  const subjects = [
    french,
    russian,
    japanese,
    emoji,
    mostlyAscii,
    greekAndSpanish,
  ];

  for (final encoding in [HeaderEncoding.Q, HeaderEncoding.B]) {
    group('${encoding.name} encoded subject', () {
      for (final subject in subjects) {
        test(subject, () {
          final rendered = _render(subject, encoding);
          final lines = _subjectLines(rendered);
          for (final line in lines) {
            expect(line.length, lessThanOrEqualTo(78), reason: line);
          }
          final value = lines
              .join('\r\n')
              .substring('Subject: '.length)
              .replaceAll(RegExp(r'\r\n(?=[ \t])'), '');
          expect(_decodeStrictly(value), subject);
          expect(MimeMessage.parseFromText(rendered).decodeSubject(), subject);
        });
      }
    });
  }

  test('only words with non-ASCII characters are encoded', () {
    expect(
      MailCodec.quotedPrintable.encodeHeader('Re: Réunion de décembre'),
      'Re: =?UTF-8?Q?R=C3=A9union?= de =?UTF-8?Q?d=C3=A9cembre?=',
    );
    expect(
      MailCodec.quotedPrintable.encodeHeader('Re: Réunion à Paris'),
      'Re: =?UTF-8?Q?R=C3=A9union_=C3=A0?= Paris',
    );
    expect(
      MailCodec.base64.encodeHeader('Re: Réunion à Paris'),
      'Re: =?UTF-8?B?UsOpdW5pb24gw6A=?= Paris',
    );
  });

  test('B encoding encodes U+0080', () {
    expect(MailCodec.base64.encodeHeader('x\u0080'), '=?UTF-8?B?eMKA?=');
  });

  test('a subject folds at white space only', () {
    const subject =
        'Minutes of the weekly sync: roadmap, hiring, budget and '
        'deadlines,owners,reviewers for the next quarter';
    final rendered = _render(subject, HeaderEncoding.Q);
    expect(MimeMessage.parseFromText(rendered).decodeSubject(), subject);
  });
}

String _render(String subject, HeaderEncoding encoding) =>
    (MessageBuilder()
          ..from = const [MailAddress('Me', 'me@example.com')]
          ..to = const [MailAddress('You', 'you@example.com')]
          ..subject = subject
          ..subjectEncoding = encoding
          ..addTextPlain('Body'))
        .buildMimeMessage()
        .renderMessage();

List<String> _subjectLines(String rendered) {
  final lines = rendered.split('\r\n');
  final start = lines.indexWhere((line) => line.startsWith('Subject: '));
  var end = start + 1;
  while (lines[end].startsWith(' ') || lines[end].startsWith('\t')) {
    end++;
  }

  return lines.sublist(start, end);
}

final _encodedWord = RegExp(r'^=\?([^?]+)\?([QqBb])\?([^?]*)\?=$');

/// Decodes the unfolded header [value] the way RFC 2047 section 6 asks of a
/// strict reader, failing on an encoded-word that is glued to other text or
/// does not hold whole characters.
String _decodeStrictly(String value) {
  final buffer = StringBuffer();
  String? whiteSpace;
  var previousIsEncodedWord = false;
  for (final match in RegExp(r'[ \t]+|[^ \t]+').allMatches(value)) {
    final token = match[0]!;
    if (token.trim().isEmpty) {
      whiteSpace = token;
      continue;
    }
    final isEncodedWord = token.contains('=?') || token.contains('?=');
    var text = token;
    if (isEncodedWord) {
      final word = _encodedWord.firstMatch(token);
      expect(word, isNotNull, reason: '"$token" is not a whole encoded-word');
      expect(token.length, lessThanOrEqualTo(75), reason: token);
      expect(word![1]!.toUpperCase(), 'UTF-8');
      final encodedText = word[3]!;
      final bytes = word[2]!.toUpperCase() == 'B'
          ? _decodeB(encodedText)
          : _decodeQ(encodedText);
      text = utf8.decode(bytes);
    }
    if (whiteSpace != null && !(previousIsEncodedWord && isEncodedWord)) {
      buffer.write(whiteSpace);
    }
    whiteSpace = null;
    buffer.write(text);
    previousIsEncodedWord = isEncodedWord;
  }

  return buffer.toString();
}

List<int> _decodeB(String text) {
  expect(text.length % 4, 0, reason: text);

  return base64.decode(text);
}

List<int> _decodeQ(String text) {
  final bytes = <int>[];
  for (var i = 0; i < text.length; i++) {
    final code = text.codeUnitAt(i);
    if (code == 0x5F) {
      bytes.add(0x20);
    } else if (code == 0x3D) {
      bytes.add(int.parse(text.substring(i + 1, i + 3), radix: 16));
      i += 2;
    } else {
      expect(code, inInclusiveRange(0x21, 0x7E), reason: text);
      bytes.add(code);
    }
  }

  return bytes;
}
