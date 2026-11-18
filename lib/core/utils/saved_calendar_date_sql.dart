/// Native counterpart of SavedRecordDate.tryParse's supported grammar.
/// No SQLite date(), julianday(), parser normalization or timezone inference.
/// Keep the direct SQL/Dart equivalence corpus when evolving either grammar.
abstract final class SavedRecordDateSql {
  /// Input CTE must be named saved_date_input and contain one column raw.
  /// Additional columns are retained for deterministic small-fixture testing.
  static const validationCtes = '''
saved_date_parts AS (
  SELECT *, CAST(substr(raw,1,4) AS INTEGER) saved_year,
    CAST(substr(raw,6,2) AS INTEGER) saved_month,
    CAST(substr(raw,9,2) AS INTEGER) saved_day,
    substr(raw,20) saved_tail
  FROM saved_date_input
),
saved_date_suffix AS (
  SELECT *, CASE
    WHEN substr(saved_tail,-1)='Z' THEN 'Z'
    WHEN substr(saved_tail,-6,1) IN ('+','-') THEN substr(saved_tail,-6)
    ELSE '' END saved_offset
  FROM saved_date_parts
),
saved_date_fraction AS (
  SELECT *, substr(saved_tail,1,length(saved_tail)-length(saved_offset))
    saved_fraction
  FROM saved_date_suffix
),
saved_date_validation AS (
  SELECT *, CASE WHEN
    typeof(raw)='text' AND instr(raw,char(0))=0
    AND substr(raw,1,10) GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]'
    AND saved_year BETWEEN 1 AND 9999
    AND saved_month BETWEEN 1 AND 12
    AND saved_day BETWEEN 1 AND CASE
      WHEN saved_month=2 THEN CASE
        WHEN saved_year%4=0 AND (saved_year%100<>0 OR saved_year%400=0)
          THEN 29 ELSE 28 END
      WHEN saved_month IN (4,6,9,11) THEN 30 ELSE 31 END
    AND (length(raw)=10 OR (
      substr(raw,11,1) IN (' ','T')
      AND substr(raw,12,8) GLOB '[0-9][0-9]:[0-9][0-9]:[0-9][0-9]'
      AND CAST(substr(raw,12,2) AS INTEGER)<=23
      AND CAST(substr(raw,15,2) AS INTEGER)<=59
      AND CAST(substr(raw,18,2) AS INTEGER)<=59
      AND (saved_offset IN ('','Z') OR (
        saved_offset GLOB '[+-][0-9][0-9]:[0-9][0-9]'
        AND CAST(substr(saved_offset,2,2) AS INTEGER)<=23
        AND CAST(substr(saved_offset,5,2) AS INTEGER)<=59
      ))
      AND (saved_fraction='' OR (
        substr(saved_fraction,1,1)='.' AND length(saved_fraction)>1
        AND substr(saved_fraction,2) NOT GLOB '*[^0-9]*'
      ))
    )) THEN 1 ELSE 0 END accepted
  FROM saved_date_fraction
)''';

  /// One native scalar result irrespective of historical row count.
  /// The existing FFI factory runs SQLite in its database worker isolate.
  static const invalidCountQuery = '''
WITH saved_date_input AS (
  SELECT created_at raw FROM pos_financial_entries
),
$validationCtes
SELECT COUNT(*) n FROM saved_date_validation WHERE accepted=0''';

  /// Raw fixed-width date prefixes order identically for every accepted value.
  /// Unlike substr(created_at), this permits existing date-index range seeks.
  static const selectedBounds = 'e.created_at >= ? AND e.created_at < ?';
}
