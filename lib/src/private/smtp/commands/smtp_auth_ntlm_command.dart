import '../../../smtp/smtp_response.dart';
import '../../util/ntlm.dart';
import '../smtp_command.dart';

/// Frames an NTLM exchange using SMTP AUTH replies.
class SmtpAuthNtlmCommand extends SmtpCommand {
  /// Starts an SMTP AUTH NTLM exchange.
  SmtpAuthNtlmCommand(this._exchange) : super('AUTH NTLM');

  final NtlmExchange _exchange;

  @override
  String? nextCommand(SmtpResponse response) {
    final code = response.code ?? 0;
    if (code == 334 && response.responseLines.length == 1) {
      return _exchange.next(response.message ?? '');
    }
    if ((code >= 400 && code <= 599) || (code == 235 && _exchange.isComplete)) {
      return null;
    }
    throw const FormatException('Unexpected SMTP NTLM reply');
  }
}
