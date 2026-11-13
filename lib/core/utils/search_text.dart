/// Search that forgives how people type: Arabic without the hamza or the
/// harakat (احمد finds أحمد, مدرسه finds مدرسة), Arabic-Indic digits, and
/// Latin without accents or case (cafe finds Café). The same rules as the
/// web (src/core/utils/searchText.js); test/shared_cases_test.dart keeps
/// them in step.
library;

// Harakat, the dagger alef, Quranic marks, the tatweel and combining accents.
final _marks = RegExp(
  '[\u0300-\u036F\u0610-\u061A\u064B-\u065F\u0670\u06D6-\u06ED\u0640]',
);
const _from =
    'أإآٱىئؤةکی٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹àáâãäåāçćèéêëēìíîïīñòóôõöøōùúûüūýÿ';
const _to = 'ااااييوهكي01234567890123456789aaaaaaacceeeeeiiiiinooooooouuuuuyy';
final _map = {
  for (var i = 0; i < _from.runes.length; i++)
    String.fromCharCode(_from.runes.elementAt(i)): _to[i],
};
final _oneOf = RegExp('[$_from]');
final _spaces = RegExp(r'\s+');

/// [text] as search compares it.
String searchKey(Object? text) =>
    '${text ?? ''}'
        .toLowerCase()
        .replaceAll(_marks, '')
        .replaceAllMapped(_oneOf, (m) => _map[m[0]]!)
        .replaceAll(_spaces, ' ')
        .trim();

/// Whether any of [fields] contains [query] (an empty query matches).
bool matchesSearch(String query, Iterable<Object?> fields) {
  final q = searchKey(query);
  if (q.isEmpty) return true;
  return fields.any((f) => f != null && searchKey(f).contains(q));
}
