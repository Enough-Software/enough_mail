import 'dart:convert';
import 'dart:typed_data';

import '../mail_conventions.dart';
import '../private/util/ascii_runes.dart';
import 'encoded_words.dart';
import 'mail_codec.dart';

/// Provides base64 encoder and decoder.
///
/// Compare https://tools.ietf.org/html/rfc2045#page-23 for details.
class Base64MailCodec extends MailCodec {
  /// Creates a new base64 mail codec
  const Base64MailCodec();

  /// Encodes the specified text in base64 format.
  ///
  /// [text] specifies the text to be encoded.
  /// [codec] the optional codec, defaults to utf8 [MailCodec.encodingUtf8].
  /// Set [wrap] to `false` in case you do not want to wrap lines.
  @override
  String encodeText(
    String text, {
    Codec codec = MailCodec.encodingUtf8,
    bool wrap = true,
  }) {
    final charCodes = codec.encode(text);

    return encodeData(charCodes, wrap: wrap);
  }

  /// Encodes the header text in base64 only if required.
  ///
  /// [text] specifies the text to be encoded.
  /// Set the optional [fromStart] to true in case the encoding should
  /// start at the beginning of the text and not in the middle.
  /// Set the [nameLength] for ensuring there is enough place for the
  /// name of the encoding.
  @override
  String encodeHeader(
    String text, {
    int nameLength = 0,
    bool fromStart = false,
  }) {
    if (!text.runes.any(needsEncodedWord)) {
      return text;
    }

    return encodeWords(
      text,
      encoding: 'B',
      runeSize: (rune) =>
          MailCodec.encodingUtf8.encode(String.fromCharCode(rune)).length,
      encodedTextLength: (size) => (size + 2) ~/ 3 * 4,
      encodeRunes: (runes) =>
          encodeText(String.fromCharCodes(runes), wrap: false),
      nameLength: nameLength,
      encodeAll: fromStart,
    );
  }

  /// Decodes base64 [part] data leniently.
  ///
  /// RFC 2045 section 6.8 requires decoders to ignore any character outside
  /// of the base64 alphabet, e.g. line breaks or white space. A truncated
  /// final group is decoded up to its last complete byte.
  @override
  Uint8List decodeData(final String part) {
    final buffer = StringBuffer();
    for (final code in part.codeUnits) {
      if (_isBase64Char(code)) {
        buffer.writeCharCode(code);
      } else if (code == AsciiRunes.runeEquals) {
        // the padding ends the data
        break;
      }
    }
    var cleaned = buffer.toString();
    final remainder = cleaned.length % 4;
    // final tailStart = cleaned.length > 12 ? cleaned.length - 12 : 0;
    // print(
    //   'base64 before padding: part.length=${part.length}, '
    //   'filtered.length=${cleaned.length}, remainder=$remainder, '
    //   'filtered.tail="${cleaned.substring(tailStart)}"',
    // );
    if (remainder == 1) {
      // a single trailing character cannot encode anything
      cleaned = cleaned.substring(0, cleaned.length - 1);
    } else if (remainder > 1) {
      // Clear bits that cannot form another byte before adding padding.
      // Dart's decoder rejects nonzero bits in these positions.
      const alphabet =
          'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
      final last = alphabet.indexOf(cleaned[cleaned.length - 1]);
      final mask = remainder == 2 ? 0x30 : 0x3C;
      cleaned =
          '${cleaned.substring(0, cleaned.length - 1)}'
          '${alphabet[last & mask]}${remainder == 2 ? '==' : '='}';
    }
    try {
      return base64.decode(cleaned);
    } on FormatException catch (e) {
      print('unable to decode base64 data: ${e.message}');
      // print('data: $cleaned');
      // print('original data: $part');

      return Uint8List(0);
    }
  }

  static bool _isBase64Char(int code) =>
      (code >= AsciiRunes.runeAUpperCase &&
          code <= AsciiRunes.runeZUpperCase) ||
      (code >= AsciiRunes.runeALowerCase &&
          code <= AsciiRunes.runeZLowerCase) ||
      (code >= AsciiRunes.rune0 && code <= AsciiRunes.rune9) ||
      code == 43 || // +
      code == AsciiRunes.runeSlash;

  @override
  String decodeText(String part, Encoding codec, {bool isHeader = false}) {
    final outputList = decodeData(part);

    return codec.decode(outputList);
  }

  /// Encodes the specified [data] in base64 format.
  /// Set [wrap] to false in case you do not want to wrap lines.
  String encodeData(List<int> data, {bool wrap = true}) {
    var base64Text = base64.encode(data);
    if (wrap) {
      base64Text = _wrapText(base64Text);
    }

    return base64Text;
  }

  String _wrapText(String text) {
    const chunkLength = MailConventions.textLineMaxLength;
    var length = text.length;
    if (length <= chunkLength) {
      return text;
    }
    var chunkIndex = 0;
    final buffer = StringBuffer();
    // ignore: invariant_booleans
    while (length > chunkLength) {
      final startPos = chunkIndex * chunkLength;
      final endPos = startPos + chunkLength;
      buffer
        ..write(text.substring(startPos, endPos))
        ..write('\r\n');
      chunkIndex++;
      length -= chunkLength;
    }
    if (length > 0) {
      final startPos = chunkIndex * chunkLength;
      buffer.write(text.substring(startPos));
    }

    return buffer.toString();
  }
}
