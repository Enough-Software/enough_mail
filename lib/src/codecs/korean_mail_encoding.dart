import 'dart:convert';

import 'package:cp949_codec/cp949/cp949table.dart'
    show cp949ToUnicodeCodeMap, unicodeToCp949CodeMap;

/// The EUC-KR encoding used by mail, including Windows-949 extensions.
/// Malformed bytes are replaced without consuming a following ASCII byte.
class KoreanMailEncoding extends Encoding {
  /// Creates the encoding used for Korean MIME charsets.
  const KoreanMailEncoding();

  @override
  String get name => 'euc-kr';

  @override
  Converter<List<int>, String> get decoder => const _KoreanDecoder();

  @override
  Converter<String, List<int>> get encoder => const _KoreanEncoder();
}

class _KoreanDecoder extends Converter<List<int>, String> {
  const _KoreanDecoder();

  @override
  String convert(List<int> input) {
    final output = StringBuffer();
    for (var index = 0; index < input.length; index++) {
      final byte = input[index];
      if (byte >= 0 && byte < 0x80) {
        output.writeCharCode(byte);
        continue;
      }
      if (byte >= 0x81 && byte <= 0xfe && index + 1 < input.length) {
        final trail = input[index + 1];
        final rune = trail >= 0x41 && trail <= 0xfe
            ? cp949ToUnicodeCodeMap[(byte << 8) | trail]
            : null;
        if (rune != null) {
          output.writeCharCode(rune);
          index++;
          continue;
        }
      }
      output.writeCharCode(unicodeReplacementCharacterRune);
    }
    return output.toString();
  }
}

class _KoreanEncoder extends Converter<String, List<int>> {
  const _KoreanEncoder();

  @override
  List<int> convert(String input) {
    final output = <int>[];
    for (final rune in input.runes) {
      if (rune < 0x80) {
        output.add(rune);
        continue;
      }
      final pair = unicodeToCp949CodeMap[rune];
      if (pair == null) {
        throw FormatException('Character cannot be encoded as EUC-KR', input);
      }
      output
        ..add(pair >> 8)
        ..add(pair & 0xff);
    }
    return output;
  }
}
