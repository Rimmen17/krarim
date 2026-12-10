// Tests for the calendar feed's iCal output (supabase/functions/calendar-feed/index.ts).
// Needs Node's TypeScript stripping: npm test runs node --experimental-strip-types --test.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  buildCalendar, escapeText, foldLine, keepEvent, localDate, nextDate, tokenFrom, utcStamp,
} from '../supabase/functions/calendar-feed/index.ts';

const base = {
  id: 'a1b2', title: 'Julefrokost', description: '', location: '', startsAt: '2026-12-24T17:30:00Z',
  endsAt: null, allDay: false, createdAt: '2026-12-01T10:00:00Z', answer: null, extra: [],
};
const now = new Date('2026-12-10T08:00:00Z');
const unfold = (text) => text.replace(/\r\n /g, '');

test('escapes commas, semicolons, backslashes and line breaks', () => {
  assert.equal(escapeText('a,b;c\\d\ne'), 'a\\,b\\;c\\\\d\\ne');
});

test('folds long lines at 75 bytes without splitting æ ø å', () => {
  const line = 'DESCRIPTION:' + 'æøå'.repeat(40);
  const folded = foldLine(line);
  for (const part of folded.split('\r\n')) assert.ok(Buffer.byteLength(part) <= 75, part);
  assert.equal(folded.replace(/\r\n /g, ''), line);
  assert.equal(foldLine('short'), 'short');
});

test('dates: UTC stamp, Danish date across midnight, next day across month end', () => {
  assert.equal(utcStamp('2026-12-24T17:30:00.000Z'), '20261224T173000Z');
  assert.equal(localDate('2026-12-23T23:00:00Z'), '20261224'); // midnight in Denmark (winter)
  assert.equal(localDate('2026-06-30T22:00:00Z'), '20260701'); // midnight in Denmark (summer)
  assert.equal(nextDate('20261231'), '20270101');
  assert.equal(nextDate('20280228'), '20280229');
});

test('a timed event with the answer in the title and no end', () => {
  const ics = unfold(buildCalendar('Rimbak', [{ ...base, answer: 'late', location: 'Hjemme, stuen', extra: ['Oprettet af Joan'] }], now));
  assert.match(ics, /^BEGIN:VCALENDAR\r\n/);
  assert.match(ics, /END:VCALENDAR\r\n$/);
  assert.match(ics, /\r\nX-WR-CALNAME:Rimbak\r\n/);
  assert.match(ics, /\r\nUID:a1b2@rimbak\r\n/);
  assert.match(ics, /\r\nDTSTART:20261224T173000Z\r\n/);
  assert.doesNotMatch(ics, /DTEND/);
  assert.match(ics, /\r\nSUMMARY:Julefrokost \(Bliver forsinket\)\r\n/);
  assert.match(ics, /\r\nLOCATION:Hjemme\\, stuen\r\n/);
  assert.match(ics, /\r\nDESCRIPTION:Oprettet af Joan\r\n/);
  assert.match(ics, /\r\nDTSTAMP:20261210T080000Z\r\n/);
});

test('an all-day event is a date, ending the day after', () => {
  const ics = buildCalendar('The Rimmens', [{ ...base, allDay: true, startsAt: '2026-12-23T23:00:00Z', extra: ['Hvem: Alle'] }], now);
  assert.match(ics, /\r\nDTSTART;VALUE=DATE:20261224\r\n/);
  assert.match(ics, /\r\nDTEND;VALUE=DATE:20261225\r\n/);
  assert.match(ics, /\r\nUID:a1b2@therimmens\r\n/);
  assert.match(ics, /\r\nSUMMARY:Julefrokost\r\n/);
});

test('description and extra lines join with escaped line breaks', () => {
  const ics = unfold(buildCalendar('Krarim', [{ ...base, endsAt: '2026-12-24T20:00:00Z', description: 'Tag gaver med', extra: ['Hvem: Begge'] }], now));
  assert.match(ics, /\r\nDTEND:20261224T200000Z\r\n/);
  assert.match(ics, /\r\nDESCRIPTION:Tag gaver med\\nHvem: Begge\r\n/);
});

test('an empty calendar is still valid', () => {
  assert.equal(buildCalendar('Kririm', [], now).match(/BEGIN:VEVENT/g), null);
});

test('reads the token from the path or the query, refuses anything else', () => {
  const t = 'AbCdEfGhIjKlMnOpQrStUvWxYz012345';
  const u = (s) => new URL(`https://x.supabase.co/functions/v1/calendar-feed${s}`);
  assert.equal(tokenFrom(u(`/${t}.ics`)), t);
  assert.equal(tokenFrom(u(`/${t}`)), t);
  assert.equal(tokenFrom(u(`?t=${t}`)), t);
  assert.equal(tokenFrom(u('')), null);
  assert.equal(tokenFrom(u('/short.ics')), null);
  assert.equal(tokenFrom(u(`?t=${t}'--`)), null);
});

test('Rimbak and The Rimmens keep only Kommer, Bliver forsinket and your own events', () => {
  for (const site of ['rimbak', 'rimmens']) {
    assert.equal(keepEvent(site, 'me', 'joan', 'joining'), true);
    assert.equal(keepEvent(site, 'me', 'joan', 'late'), true);
    assert.equal(keepEvent(site, 'me', 'joan', 'not_joining'), false);
    assert.equal(keepEvent(site, 'me', 'joan', null), false);
    assert.equal(keepEvent(site, 'me', null, null), false);
    assert.equal(keepEvent(site, 'me', 'me', null), true);
    assert.equal(keepEvent(site, 'me', 'me', 'not_joining'), true);
  }
});

test('Krarim and Kririm keep every event (no answer buttons there)', () => {
  for (const site of ['krarim', 'kririm']) assert.equal(keepEvent(site, 'me', 'sisse', null), true);
});
