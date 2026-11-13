/// A stretch of text in one script: Arabic (drawn right-to-left) or
/// everything else - Latin letters, digits, codes like "(LBP)" - drawn
/// left-to-right.
class ScriptRun {
  const ScriptRun(this.text, {required this.arabic});
  final String text;
  final bool arabic;

  @override
  bool operator ==(Object other) =>
      other is ScriptRun && other.text == text && other.arabic == arabic;

  @override
  int get hashCode => Object.hash(text, arabic);

  @override
  String toString() => '${arabic ? 'AR' : 'LTR'}("$text")';
}

bool isArabicRune(int rune) =>
    (rune >= 0x0600 && rune <= 0x06FF) ||
    (rune >= 0x0750 && rune <= 0x077F) ||
    (rune >= 0x08A0 && rune <= 0x08FF) ||
    (rune >= 0xFB50 && rune <= 0xFDFF) ||
    (rune >= 0xFE70 && rune <= 0xFEFF);

bool containsArabic(String value) => value.runes.any(isArabicRune);

/// Splits [text] at spaces into runs of consecutive Arabic words and
/// consecutive non-Arabic words, in logical (typed) order. A word counts as
/// Arabic if it contains any Arabic letter, so "ل.ل" stays one Arabic run
/// while "270,000" and "(USD)" stay left-to-right.
List<ScriptRun> splitScriptRuns(String text) {
  final words = text.split(' ').where((w) => w.isNotEmpty);
  final runs = <ScriptRun>[];
  for (final word in words) {
    final arabic = containsArabic(word);
    if (runs.isNotEmpty && runs.last.arabic == arabic) {
      runs[runs.length - 1] = ScriptRun(
        '${runs.last.text} $word',
        arabic: arabic,
      );
    } else {
      runs.add(ScriptRun(word, arabic: arabic));
    }
  }
  return runs;
}

/// Arabic vowel and Quranic marks (tanween, shadda, ...). The pdf package
/// draws them as separate glyphs - "شكراً" printed as "شكر1" - so they're
/// left out of printed documents; Arabic reads normally without them.
String stripArabicMarks(String text) =>
    text.replaceAll(RegExp('[\u064B-\u065F\u0670\u06D6-\u06ED]'), '');

/// What a PDF should draw, left to right: text split into script runs,
/// with every Arabic word as its own piece. The pdf package sometimes
/// drops the space between two Arabic words ("متجر الزاوية" printed as
/// "متجرالزاوية"), so Arabic words are laid out one by one. Runs go
/// right-to-left when the text starts with Arabic (unless [forceLtr]), and
/// the words inside an Arabic run always read right-to-left.
List<ScriptRun> pdfVisualPieces(String text, {bool forceLtr = false}) {
  final runs = splitScriptRuns(stripArabicMarks(text));
  final rtlBase = !forceLtr && runs.isNotEmpty && runs.first.arabic;
  return [
    for (final run in rtlBase ? runs.reversed : runs)
      if (run.arabic)
        for (final word in run.text.split(' ').reversed)
          ScriptRun(word, arabic: true)
      else
        run,
  ];
}
