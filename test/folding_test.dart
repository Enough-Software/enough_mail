import 'package:enough_mail/enough_mail.dart';
import 'package:test/test.dart';

void main() {
  test('Should not fold long email address in From header', () {
    const longEmail =
        'npub1mlfgj95gv89tdjemt2jc4jqvn4dumhujeymzv20ljqywcfupwz5s09pe55@testnm'
        'ail.uid.ovh';

    final builder = MessageBuilder()
      ..from = [const MailAddress('Test', longEmail)];
    final mimeMessage = builder.buildMimeMessage();
    final rendered = mimeMessage.renderMessage();

    expect(rendered, contains('<$longEmail>'));
  });

  test('Should not fold after punctuation inside a quoted string', () {
    const value =
        'attachment; filename='
        '"report[final].version.of.the.quarterly.numbers.for.the.team.pdf"';
    final buffer = StringBuffer();
    Header('Content-Disposition', value).render(buffer);
    final unfolded = buffer.toString().trimRight().replaceAll(
      RegExp(r'\r\n\t'),
      ' ',
    );

    expect(unfolded, 'Content-Disposition: $value');
  });
}
