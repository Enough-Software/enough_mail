import '../../../pop/pop_response.dart';
import '../../util/ntlm.dart';
import '../pop_command.dart';

/// Frames an NTLM exchange using POP3 AUTH replies.
class PopAuthNtlmCommand extends PopCommand<String> {
  /// Starts a POP3 AUTH NTLM exchange.
  PopAuthNtlmCommand(this._exchange) : super('AUTH NTLM');

  final NtlmExchange _exchange;

  @override
  String? nextCommand(PopResponse response) {
    final line = response.result as String? ?? '';
    if (line == '+' || line.startsWith('+ ')) {
      return _exchange.next(line.substring(1).trim());
    }
    if (line == '-ERR' ||
        line.startsWith('-ERR ') ||
        (_exchange.isComplete && (line == '+OK' || line.startsWith('+OK ')))) {
      return null;
    }
    throw const FormatException('Unexpected POP3 NTLM reply');
  }
}
