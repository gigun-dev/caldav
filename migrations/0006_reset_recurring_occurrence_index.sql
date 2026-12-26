-- 0006: 繰り返しのある予定の occurrence 索引を「未計算」(NULL)に戻す。
--
-- 【なぜ必要か】
-- first_occurrence / last_occurrence は PUT のときに RRULE を展開して書く。2026-12-27 に展開を
-- ical.js から自前(src/domain/ical/recurrence/rrule-iterator.ts)へ替え、回の並びが変わった:
--   - 2/29 から COUNT=3 の毎年: 最後の回が 2026-03-01 から 2032-02-29 へ延びる
--   - 規則に合わない DTSTART: 最初の回に加わり、開始が早まる
-- 古い索引のままだと SQL の期間の絞り込みで落ち、その回が検索にも空き時間にも出ない。
--
-- 【なぜ計算し直さず NULL にするか】
-- 展開は SQL ではできない。NULL は「常に候補」の意味で(0002 冒頭)、後段の展開が正確に判定する
-- ので、遅くなるだけで漏れない。次に PUT されたときに新しい値が入る。
--
-- 【対象】繰り返しのある VEVENT すべて。古い計算の値が入っているのは COUNT か UNTIL のある行だけだが、
-- ics から見分けようとすると、行の折り返しで「COU」「NT=」に分かれた行を漏らす。last_occurrence の
-- 上限(2100-01-01)で見分けると、展開の上限に達した有限の行を漏らす。終わりの無い行まで NULL にして
-- 失うのは「DTSTART より前の期間」の絞り込みだけなので、漏れない方を選ぶ。RRULE の名前は行頭に来る
-- ため折り返しで分かれない。VTODO と VJOURNAL の索引は RRULE を展開せずに決めるので触らない。
--
-- ics・etag は変えない(クライアントから見た変更は無く、再同期も起きない)。どの版のコードも NULL を
-- 読めるので前方互換。
UPDATE calendar_objects
SET first_occurrence = NULL, last_occurrence = NULL
WHERE component_kind = 'VEVENT'
  AND ics LIKE '%RRULE%';
