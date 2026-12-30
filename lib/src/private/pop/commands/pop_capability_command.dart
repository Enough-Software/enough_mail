import '../../../pop/pop_response.dart';
import '../pop_command.dart';
import '../pop_response_parser.dart';

/// Requests the server's POP3 extensions.
class PopCapabilityCommand extends PopCommand<List<String>> {
  /// Creates a CAPA command.
  PopCapabilityCommand()
    : super('CAPA', parser: _CapabilityParser(), isMultiLine: true);
}

class _CapabilityParser extends PopResponseParser<List<String>> {
  @override
  PopResponse<List<String>> parse(List<String> responseLines) {
    final response = PopResponse<List<String>>(
      result: responseLines.skip(1).where((line) => line.isNotEmpty).toList(),
    );
    parseOkStatus(responseLines, response);
    return response;
  }
}
