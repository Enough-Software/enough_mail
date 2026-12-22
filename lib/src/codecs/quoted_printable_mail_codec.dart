import 'dart:convert';
import 'dart:typed_data';

import 'package:enough_convert/enough_convert.dart';

import '../mail_conventions.dart';
import '../private/util/ascii_runes.dart';
import 'encoded_words.dart';
import 'korean_mail_encoding.dart';
import 'mail_codec.dart';

/// Provides quoted printable encoder and decoder.
///
/// Compare https://tools.ietf.org/html/rfc2045#page-19 for details.
class QuotedPrintableMailCodec extends MailCodec {
  /// Creates a new quoted printable codec
  const QuotedPrintableMailCodec();

  /// Encodes the specified text in quoted printable format.
  ///
  /// [text] specifies the text to be encoded.
  /// [codec] the optional codec, which defaults to utf8.
  /// Set [wrap] to false in case you do not want to wrap lines.
  @override
  String encodeText(
    final String text, {
    Codec codec = MailCodec.encodingUtf8,
    bool wrap = true,
  }) {
    final buffer = StringBuffer();
    final runes = List.from(text.runes);
    final runeCount = runes.length;

    var lineCharacterCount = 0;

    for (var i = 0; i < runeCount; i++) {
      final rune = runes[i];
      if ((rune >= 32 && rune <= 60) ||
          (rune >= 62 && rune <= 126) ||
          rune == 9) {
        buffer.writeCharCode(rune);
        lineCharacterCount++;
      } else {
        if (i < runeCount - 1 &&
            rune == AsciiRunes.runeCarriageReturn &&
            runes[i + 1] == AsciiRunes.runeLineFeed) {
          buffer.write('\r\n');
          i++;
          lineCharacterCount = 0;
        } else if (rune == AsciiRunes.runeLineFeed) {
          buffer.write('\r\n');
          lineCharacterCount = 0;
        } else {
          //TODO some characters consist of more than a single rune
          lineCharacterCount += _writeQuotedPrintable(rune, buffer, codec);
        }
      }
      if (wrap && lineCharacterCount >= MailConventions.textLineMaxLength - 1) {
        buffer.write('=\r\n'); // soft line break
        lineCharacterCount = 0;
      }
    }

    return buffer.toString();
  }

  /// Encodes the header text in Q encoding only if required.
  ///
  /// Compare https://tools.ietf.org/html/rfc2047#section-4.2 for details.
  /// [text] specifies the text to be encoded.
  /// [nameLength] the length of the header name, for calculating the wrapping
  ///  point.
  /// [codec] the optional codec, which defaults to utf8.
  /// Set the optional [fromStart] to true in case the encoding should  start
  /// at the beginning of the text and not in the middle.
  /// Set [isPhrase] to true when the text replaces a `phrase`, e.g. the
  /// display name of an address: the whole text is then always encoded and
  /// only the characters allowed by RFC 2047 section 5 (3) are left as is.
  @override
  String encodeHeader(
    final String text, {
    int nameLength = 0,
    Codec codec = utf8,
    bool fromStart = false,
    bool isPhrase = false,
  }) {
    if (!isPhrase && !text.runes.any(needsEncodedWord)) {
      return text;
    }
    String encodeRune(int rune) {
      if (_isLiteralInEncodedWord(rune, isPhrase: isPhrase)) {
        return String.fromCharCode(rune);
      }
      if (rune == AsciiRunes.runeSpace) {
        return '_';
      }

      return _encodeQuotedPrintableChar(rune, codec);
    }

    // TODO Set the correct encoding
    return encodeWords(
      text,
      encoding: 'Q',
      runeSize: (rune) => encodeRune(rune).length,
      encodedTextLength: (size) => size,
      encodeRunes: (runes) => runes.map(encodeRune).join(),
      nameLength: nameLength,
      encodeAll: fromStart || isPhrase,
    );
  }

  /// Checks if the [rune] may be written as is in a Q encoded word.
  ///
  /// Within a phrase RFC 2047 section 5 (3) only allows letters, digits and
  /// `!*+-/`. In unstructured text every printable ASCII character but
  /// `=`, `?` and `_` is allowed; `"` and `\` are encoded there as well to
  /// stay on the safe side.
  static bool _isLiteralInEncodedWord(int rune, {required bool isPhrase}) {
    if (isPhrase) {
      return (rune >= 0x30 && rune <= 0x39) || // 0-9
          (rune >= 0x41 && rune <= 0x5A) || // A-Z
          (rune >= 0x61 && rune <= 0x7A) || // a-z
          rune == 0x21 || // !
          rune == 0x2A || // *
          rune == 0x2B || // +
          rune == 0x2D || // -
          rune == 0x2F; // /
    }

    return (rune > AsciiRunes.runeSpace &&
            rune <= 60 &&
            rune != AsciiRunes.runeDoubleQuote) ||
        (rune == 62) ||
        (rune > 63 &&
            rune <= 126 &&
            rune != AsciiRunes.runeUnderline &&
            rune != AsciiRunes.runeBackslash);
  }

  /// Decodes the specified text
  ///
  /// [part] the text part that should be decoded
  /// [codec] the character encoding (charset)
  /// Set [isHeader] to true to decode header text using the Q-Encoding scheme,
  /// compare https://tools.ietf.org/html/rfc2047#section-4.2
  @override
  String decodeText(
    final String part,
    final Encoding codec, {
    bool isHeader = false,
  }) {
    final buffer = StringBuffer();
    // remove all soft-breaks:
    final cleaned = part.replaceAll('=\r\n', '').replaceAll('=\n', '');
    // A multibyte character can contain both an escaped byte and a literal
    // ASCII byte, such as a GBK or CP949 lead byte followed by a trail byte.
    final hasAsciiTrailBytes =
        codec is GbkCodec || codec is Big5Codec || codec is KoreanMailEncoding;
    final bytes = <int>[];
    void flushBytes() {
      if (bytes.isNotEmpty) {
        try {
          buffer.write(codec.decode(bytes));
        } on FormatException {
          buffer.write(String.fromCharCodes(bytes));
        }
        bytes.clear();
      }
    }

    for (var i = 0; i < cleaned.length; i++) {
      final char = cleaned.codeUnitAt(i);
      if (char == AsciiRunes.runeEquals) {
        final byte = _decodeHexByte(cleaned, i + 1);
        if (byte != null) {
          bytes.add(byte);
          i += 2;
        } else {
          flushBytes();
          buffer.writeCharCode(char);
        }
      } else {
        final byte = isHeader && char == AsciiRunes.runeUnderline
            ? AsciiRunes.runeSpace
            : char;
        if (hasAsciiTrailBytes && byte <= 0x7f) {
          bytes.add(byte);
        } else {
          flushBytes();
          buffer.writeCharCode(byte);
        }
      }
    }
    flushBytes();

    return buffer.toString();
  }

  /// Decodes the two hex digits at [index] of [text], or returns `null` if
  /// there are none.
  static int? _decodeHexByte(String text, int index) {
    if (index + 1 >= text.length) {
      return null;
    }
    final high = _hexValue(text.codeUnitAt(index));
    final low = _hexValue(text.codeUnitAt(index + 1));
    if (high == null || low == null) {
      return null;
    }

    return (high << 4) | low;
  }

  static int? _hexValue(int code) {
    if (code >= 48 && code <= 57) {
      return code - 48;
    }
    if (code >= 65 && code <= 70) {
      return code - 55;
    }
    if (code >= 97 && code <= 102) {
      return code - 87;
    }

    return null;
  }

  int _writeQuotedPrintable(int rune, StringBuffer buffer, Codec codec) {
    List<int> encoded;
    if (rune < 128) {
      // this is 7 bit ASCII
      encoded = [rune];
    } else {
      final runeText = String.fromCharCode(rune);
      encoded = codec.encode(runeText);
    }
    final lengthBefore = buffer.length;
    for (final charCode in encoded) {
      final paddedHexValue = charCode.toRadixString(16).toUpperCase();
      buffer.write('=');
      if (paddedHexValue.length == 1) {
        buffer.write('0');
      }
      buffer.write(paddedHexValue);
    }

    return buffer.length - lengthBefore;
  }

  /// Encodes a single rune of a quoted printable word.
  ///
  /// Uses [_writeQuotedPrintable] internally.
  String _encodeQuotedPrintableChar(int rune, Codec codec) {
    final buffer = StringBuffer();
    _writeQuotedPrintable(rune, buffer, codec);

    return buffer.toString();
  }

  /// Decodes quoted-printable content to its raw bytes.
  ///
  /// Unlike [decodeText] this applies no charset: an attachment's bytes are
  /// the message's payload, not text. Returning the undecoded source here,
  /// which is what this used to do, hands the caller `=25PDF=2D1=2E7` where
  /// it asked for `%PDF-1.7`, so every quoted-printable attachment saved or
  /// previewed came out corrupt.
  @override
  Uint8List decodeData(String part) {
    // Soft line breaks carry no data.
    final cleaned = part.replaceAll('=\r\n', '').replaceAll('=\n', '');
    final out = Uint8List(cleaned.length);
    var length = 0;
    for (var i = 0; i < cleaned.length; i++) {
      final codeUnit = cleaned.codeUnitAt(i);
      if (codeUnit == AsciiRunes.runeEquals && i + 2 < cleaned.length) {
        final byte = int.tryParse(cleaned.substring(i + 1, i + 3), radix: 16);
        if (byte != null) {
          out[length++] = byte;
          i += 2;
          continue;
        }
      }
      out[length++] = codeUnit & 0xFF;
    }

    return Uint8List.sublistView(out, 0, length);
  }
}
