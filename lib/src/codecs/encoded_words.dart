import 'dart:math' as math;

import '../mail_conventions.dart';
import '../private/util/ascii_runes.dart';

/// Checks if [rune] has to be carried by an RFC 2047 encoded-word.
bool needsEncodedWord(int rune) => rune > 0x7F;

/// Replaces the words of the header [text] that hold non-ASCII characters
/// with `=?UTF-8?<encoding>?<encoded-text>?=` encoded-words.
///
/// Encoded-words start and end at white space (RFC 2047 section 5) and hold
/// whole characters. Consecutive words to encode share encoded-words, with
/// the white space between them encoded too: readers drop the white space
/// between two encoded-words. Each encoded-word fits the line it starts on,
/// given a header name of [nameLength], so that the header folds at white
/// space into lines of at most [MailConventions.textLineMaxLength].
///
/// The encoded-text of some runes is [encodedTextLength] of the sum of
/// their [runeSize], and [encodeRunes] produces it.
/// Set [encodeAll] to encode the whole [text] instead of selected words.
String encodeWords(
  String text, {
  required String encoding,
  required int Function(int rune) runeSize,
  required int Function(int size) encodedTextLength,
  required String Function(List<int> runes) encodeRunes,
  int nameLength = 0,
  bool encodeAll = false,
}) {
  final runes = text.runes.toList(growable: false);
  final head = '=?UTF-8?$encoding?';
  const tail = '?=';
  const lineMaxLength = MailConventions.textLineMaxLength;
  final buffer = StringBuffer();
  var column = nameLength + ': '.length;
  // No folding point precedes the first token of a header value.
  var isFirstToken = true;
  var pendingWhiteSpace = 0;

  void place(int tokenLength) {
    if (isFirstToken ||
        column + pendingWhiteSpace + tokenLength <= lineMaxLength) {
      column += pendingWhiteSpace + tokenLength;
    } else {
      column = 1 + tokenLength;
    }
    isFirstToken = false;
    pendingWhiteSpace = 0;
  }

  void writePlain(int start, int end) {
    var index = start;
    while (index < end) {
      if (_isWhiteSpace(runes[index])) {
        buffer.writeCharCode(runes[index]);
        pendingWhiteSpace++;
        index++;
        continue;
      }
      final wordStart = index;
      while (index < end && !_isWhiteSpace(runes[index])) {
        index++;
      }
      place(index - wordStart);
      buffer.write(String.fromCharCodes(runes, wordStart, index));
    }
  }

  int fill(int start, int end, int maxWordLength) {
    final maxTextLength =
        math.min(maxWordLength, MailConventions.encodedWordMaxLength) -
        head.length -
        tail.length;
    var size = 0;
    var index = start;
    while (index < end) {
      final next = size + runeSize(runes[index]);
      if (encodedTextLength(next) > maxTextLength) {
        break;
      }
      size = next;
      index++;
    }

    return index;
  }

  void writeEncoded(int start, int end) {
    var wordStart = start;
    while (wordStart < end) {
      final onThisLine = fill(
        wordStart,
        end,
        lineMaxLength - column - pendingWhiteSpace,
      );
      // A folded line starts with a tab.
      final onNextLine = fill(wordStart, end, lineMaxLength - 1);
      final splitsRun = onThisLine < end && onNextLine == end;
      final wordEnd = onThisLine == wordStart || (splitsRun && !isFirstToken)
          ? onNextLine
          : onThisLine;
      final encodedText = encodeRunes(runes.sublist(wordStart, wordEnd));
      place(head.length + encodedText.length + tail.length);
      buffer
        ..write(head)
        ..write(encodedText)
        ..write(tail);
      wordStart = wordEnd;
      if (wordStart < end) {
        buffer.writeCharCode(AsciiRunes.runeSpace);
        pendingWhiteSpace = 1;
      }
    }
  }

  if (encodeAll) {
    writeEncoded(0, runes.length);

    return buffer.toString();
  }
  var written = 0;
  var index = 0;
  while (index < runes.length) {
    final wordEnd = _wordEnd(runes, index);
    if (wordEnd == index ||
        !runes.sublist(index, wordEnd).any(needsEncodedWord)) {
      index = wordEnd == index ? index + 1 : wordEnd;
      continue;
    }
    // Extends the run over the following words that need encoding too.
    final runStart = index;
    var runEnd = wordEnd;
    var next = _whiteSpaceEnd(runes, runEnd);
    while (next < runes.length) {
      final nextEnd = _wordEnd(runes, next);
      if (!runes.sublist(next, nextEnd).any(needsEncodedWord)) {
        break;
      }
      runEnd = nextEnd;
      next = _whiteSpaceEnd(runes, runEnd);
    }
    writePlain(written, runStart);
    writeEncoded(runStart, runEnd);
    written = runEnd;
    index = runEnd;
  }
  writePlain(written, runes.length);

  return buffer.toString();
}

int _wordEnd(List<int> runes, int start) {
  var index = start;
  while (index < runes.length && !_isWhiteSpace(runes[index])) {
    index++;
  }

  return index;
}

int _whiteSpaceEnd(List<int> runes, int start) {
  var index = start;
  while (index < runes.length && _isWhiteSpace(runes[index])) {
    index++;
  }

  return index;
}

bool _isWhiteSpace(int rune) =>
    rune == AsciiRunes.runeSpace ||
    rune == AsciiRunes.runeTab ||
    rune == AsciiRunes.runeCarriageReturn ||
    rune == AsciiRunes.runeLineFeed;
