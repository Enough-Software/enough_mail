import '../../imap/response.dart';
import 'imap_response.dart';
import 'parser_helper.dart';

/// An invalid untagged result that fails its command after the tagged reply.
class InvalidUntaggedResult extends FormatException {
  /// Creates an error describing which result could not be parsed.
  const InvalidUntaggedResult(super.message);
}

final _decimalPattern = RegExp(r'^[0-9]+$');

/// Parses a positive decimal protocol number without accepting signs or hex.
int parseUntaggedNumber(String? text, String field, {int? max}) {
  final value = text != null && _decimalPattern.hasMatch(text)
      ? int.tryParse(text, radix: 10)
      : null;
  if (value == null || value <= 0 || (max != null && value > max)) {
    throw InvalidUntaggedResult('invalid $field');
  }
  return value;
}

/// Responsible for parsing server responses in form of a single line.
abstract class ResponseParser<T> {
  /// Parses the final response line, either starting with OK, NO or BAD.
  T? parse(ImapResponse imapResponse, Response<T> response);

  /// Parses intermediate untagged response lines.
  bool parseUntagged(ImapResponse imapResponse, Response<T>? response) => false;

  /// Helper method for parsing integer values within a line [details].
  int? parseInt(String details, int startIndex, String endCharacter) =>
      ParserHelper.parseInt(details, startIndex, endCharacter);

  /// Helper method to parse list entries in a line [details].
  List<String>? parseListEntries(
    String details,
    int startIndex,
    String? endCharacter, [
    String separator = ' ',
  ]) => ParserHelper.parseListEntries(
    details,
    startIndex,
    endCharacter,
    separator,
  );

  /// Helper method to parse a list of integer values in a line [details].
  List<int>? parseListIntEntries(
    String details,
    int startIndex,
    String endCharacter, [
    String separator = ' ',
  ]) => ParserHelper.parseListIntEntries(
    details,
    startIndex,
    endCharacter,
    separator,
  );
}
