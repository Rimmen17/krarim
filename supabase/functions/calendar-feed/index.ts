// Calendar subscription feed for Rimbak, Krarim, Kririm and The Rimmens, which share this project.
// GET .../functions/v1/calendar-feed/<token>.ics (or ?t=<token>) answers with the events of the
// account that owns the token, as an iCal file that Apple Calendar, Google Calendar and others
// can subscribe to. A Rimbak account gets Rimbak's events; any other account gets its own
// space's events (Krarim, Kririm or The Rimmens), never another site's.
// The person's own answer is added to the title, for example "Julefrokost (Kommer)".
// On the sites with answer buttons (Rimbak, The Rimmens) an event is only in the feed when the
// person answered Kommer or Bliver forsinket, or created it (Christian, 2026-12-10). Krarim and
// Kririm have no answer buttons, so their feeds hold every event.
// An event shared between The Rimmens and Rimbak (supabase/shared-events.sql) has its answers on
// Rimbak; in a The Rimmens feed it uses the person's Rimbak answer, and it is left out when that
// person also has a Rimbak feed link, so a calendar showing both does not get it twice.
//
// Deployed as the Supabase Edge Function "calendar-feed" with JWT verification OFF:
// calendar apps cannot log in, so the secret token in the address is the only key.
// Tokens live in public.calendar_feeds (supabase/calendar-feed.sql); a renewed token
// makes the old link answer 404.
// SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are provided by Supabase.

const TZ = 'Europe/Copenhagen';
const DAY = 24 * 60 * 60 * 1000;
const PAST_DAYS = 60;
const RIMBAK_DOMAIN = 'familiekalender.example';
const SPACE_NAMES: Record<string, string> = { krarim: 'Krarim', kririm: 'Kririm', rimmens: 'The Rimmens' };
// What an event without a "Hvem" means on each site.
const NOBODY: Record<string, string> = { krarim: 'Begge', kririm: 'Begge', rimmens: 'Alle' };
const ANSWER: Record<string, string> = { joining: 'Kommer', late: 'Bliver forsinket', not_joining: 'Kommer ikke' };
const ANSWER_SITES = new Set(['rimbak', 'rimmens']);

// Whether an event goes in the feed: on answer sites only when the person said yes (or late)
// or made it; elsewhere always.
export function keepEvent(site: string, userId: string, createdBy: string | null, answer: string | null): boolean {
  if (!ANSWER_SITES.has(site)) return true;
  return createdBy === userId || answer === 'joining' || answer === 'late';
}

export type FeedEvent = {
  id: string;
  title: string;
  description: string;
  location: string;
  startsAt: string;
  endsAt: string | null;
  allDay: boolean;
  createdAt: string;
  answer: string | null; // joining, late, not_joining
  extra: string[]; // lines added after the description, e.g. "Hvem: Sisse"
};

// Escapes a text value (RFC 5545, 3.3.11).
export function escapeText(value: string): string {
  return value.replace(/\\/g, '\\\\').replace(/;/g, '\\;').replace(/,/g, '\\,').replace(/\r?\n/g, '\\n');
}

// Folds a line at 75 bytes without splitting a UTF-8 character (RFC 5545, 3.1).
export function foldLine(line: string): string {
  const enc = new TextEncoder();
  const parts: string[] = [];
  let current = '';
  let bytes = 0;
  for (const ch of line) {
    const size = enc.encode(ch).length;
    const limit = parts.length ? 74 : 75; // continuation lines start with a space
    if (bytes + size > limit) {
      parts.push(current);
      current = '';
      bytes = 0;
    }
    current += ch;
    bytes += size;
  }
  parts.push(current);
  return parts.join('\r\n ');
}

// 2026-12-24T18:30:00Z as 20261224T183000Z.
export function utcStamp(iso: string): string {
  return new Date(iso).toISOString().replace(/[-:]/g, '').replace(/\.\d{3}/, '');
}

// The Danish calendar date of an instant as 20261224.
export function localDate(iso: string): string {
  const p = Object.fromEntries(new Intl.DateTimeFormat('en-CA', {
    timeZone: TZ, year: 'numeric', month: '2-digit', day: '2-digit',
  }).formatToParts(new Date(iso)).map((x) => [x.type, x.value]));
  return `${p.year}${p.month}${p.day}`;
}

// The day after a 20261224 date.
export function nextDate(ymd: string): string {
  const d = new Date(Date.UTC(Number(ymd.slice(0, 4)), Number(ymd.slice(4, 6)) - 1, Number(ymd.slice(6, 8)) + 1));
  return d.toISOString().slice(0, 10).replace(/-/g, '');
}

export function buildCalendar(name: string, events: FeedEvent[], now = new Date()): string {
  const host = name.toLowerCase().replace(/[^a-z]/g, '');
  const lines = [
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    `PRODID:-//Rimmen//${name}//DA`,
    'CALSCALE:GREGORIAN',
    'METHOD:PUBLISH',
    `X-WR-CALNAME:${escapeText(name)}`,
    `X-WR-TIMEZONE:${TZ}`,
    // A hint only: Apple honours it, Google refreshes on its own schedule.
    'REFRESH-INTERVAL;VALUE=DURATION:PT1H',
    'X-PUBLISHED-TTL:PT1H',
  ];
  const stamp = utcStamp(now.toISOString());
  for (const ev of events) {
    const answer = ev.answer ? ANSWER[ev.answer] : null;
    const summary = answer ? `${ev.title} (${answer})` : ev.title;
    const description = [ev.description, ...ev.extra].filter(Boolean).join('\n');
    lines.push('BEGIN:VEVENT', `UID:${ev.id}@${host}`, `DTSTAMP:${stamp}`, `CREATED:${utcStamp(ev.createdAt)}`);
    if (ev.allDay) {
      const start = localDate(ev.startsAt);
      const last = ev.endsAt ? localDate(ev.endsAt) : start;
      lines.push(`DTSTART;VALUE=DATE:${start}`, `DTEND;VALUE=DATE:${nextDate(last > start ? last : start)}`);
    } else {
      lines.push(`DTSTART:${utcStamp(ev.startsAt)}`);
      if (ev.endsAt) lines.push(`DTEND:${utcStamp(ev.endsAt)}`);
    }
    lines.push(`SUMMARY:${escapeText(summary)}`);
    if (description) lines.push(`DESCRIPTION:${escapeText(description)}`);
    if (ev.location) lines.push(`LOCATION:${escapeText(ev.location)}`);
    lines.push('END:VEVENT');
  }
  lines.push('END:VCALENDAR');
  return lines.map(foldLine).join('\r\n') + '\r\n';
}

// The token from /calendar-feed/<token>.ics or ?t=<token>; null when it cannot be one.
export function tokenFrom(url: URL): string | null {
  const fromPath = url.pathname.match(/\/calendar-feed\/([A-Za-z0-9_-]+?)(?:\.ics)?\/?$/)?.[1];
  const token = fromPath ?? url.searchParams.get('t');
  return token && /^[A-Za-z0-9_-]{20,64}$/.test(token) ? token : null;
}

type Row = Record<string, any>;

function check<T>({ data, error }: { data: T; error: { message: string } | null }): T {
  if (error) throw new Error(error.message);
  return data;
}

// deno-lint-ignore no-explicit-any
async function loadFeed(sb: any, userId: string, email: string): Promise<{ name: string; events: FeedEvent[] }> {
  const from = new Date(Date.now() - PAST_DAYS * DAY).toISOString();
  const rimbak = email.endsWith(`@${RIMBAK_DOMAIN}`);
  const db = rimbak ? sb.schema('rimbak') : sb;
  let name = 'Rimbak';
  let site = 'rimbak';
  let events: Row[];
  if (rimbak) {
    events = check(await db.from('events')
      .select('id, title, description, location, starts_at, ends_at, created_at, created_by')
      .gte('starts_at', from).order('starts_at'));
  } else {
    const me = check(await sb.from('profiles').select('space').eq('id', userId).maybeSingle()) as Row | null;
    if (!me || !SPACE_NAMES[me.space]) return { name: '', events: [] };
    name = SPACE_NAMES[me.space];
    site = me.space;
    events = check(await sb.from('events')
      .select('id, title, description, location, starts_at, ends_at, all_day, who, created_at, created_by')
      .eq('space', me.space).gte('starts_at', from).order('starts_at'));
    events = events.map((e) => ({ ...e, space: me.space }));
  }
  const ids = events.map((e) => e.id);
  const answers = ids.length
    ? check(await db.from('responses').select('event_id, status').eq('user_id', userId).in('event_id', ids)) as Row[]
    : [];
  const answerOf = new Map(answers.map((r) => [r.event_id, r.status]));
  if (site === 'rimmens' && ids.length) {
    const links = check(await sb.from('shared_events').select('rimmens_event, rimbak_event').in('rimmens_event', ids)) as Row[];
    if (links.length) {
      const twin = check(await sb.rpc('feed_rimbak_twin', { p_user: userId })) as string | null;
      const twinFeed = twin
        ? check(await sb.from('calendar_feeds').select('user_id').eq('user_id', twin).maybeSingle())
        : null;
      if (twinFeed) {
        const gone = new Set(links.map((l) => l.rimmens_event));
        events = events.filter((e) => !gone.has(e.id));
      } else {
        const remote = twin
          ? check(await sb.schema('rimbak').from('responses').select('event_id, status')
            .eq('user_id', twin).in('event_id', links.map((l) => l.rimbak_event))) as Row[]
          : [];
        const statusOf = new Map(remote.map((r) => [r.event_id, r.status]));
        for (const l of links) {
          if (statusOf.has(l.rimbak_event)) answerOf.set(l.rimmens_event, statusOf.get(l.rimbak_event));
          else answerOf.delete(l.rimmens_event);
        }
      }
    }
  }
  events = events.filter((e) => keepEvent(site, userId, e.created_by ?? null, answerOf.get(e.id) ?? null));
  const people = new Set(events.flatMap((e) => [e.created_by, e.who]).filter(Boolean));
  const profiles = people.size
    ? check(await db.from('profiles').select('id, name').in('id', [...people])) as Row[]
    : [];
  const nameOf = new Map(profiles.map((p) => [p.id, p.name]));
  return {
    name,
    events: events.map((e) => {
      const extra: string[] = [];
      if (!rimbak) extra.push(`Hvem: ${(e.who && nameOf.get(e.who)) || NOBODY[e.space]}`);
      if (e.created_by && nameOf.get(e.created_by)) extra.push(`Oprettet af ${nameOf.get(e.created_by)}`);
      return {
        id: e.id,
        title: e.title,
        description: e.description ?? '',
        location: e.location ?? '',
        startsAt: e.starts_at,
        endsAt: e.ends_at,
        allDay: Boolean(e.all_day),
        createdAt: e.created_at,
        answer: answerOf.get(e.id) ?? null,
        extra,
      };
    }),
  };
}

const notFound = () => new Response('Not found\n', { status: 404, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });

export async function handle(req: Request): Promise<Response> {
  if (req.method !== 'GET' && req.method !== 'HEAD') return new Response('Method not allowed\n', { status: 405 });
  const token = tokenFrom(new URL(req.url));
  if (!token) return notFound();
  const env = (globalThis as any).Deno.env;
  const { createClient } = await import('npm:@supabase/supabase-js@2.45.4');
  const sb = createClient(env.get('SUPABASE_URL'), env.get('SUPABASE_SERVICE_ROLE_KEY'), {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  try {
    const feed = check(await sb.from('calendar_feeds').select('user_id').eq('token', token).maybeSingle()) as Row | null;
    if (!feed) return notFound();
    const { data: user, error } = await sb.auth.admin.getUserById(feed.user_id);
    if (error || !user?.user?.email) return notFound();
    const { name, events } = await loadFeed(sb, feed.user_id, user.user.email);
    if (!name) return notFound();
    const body = buildCalendar(name, events);
    return new Response(req.method === 'HEAD' ? null : body, {
      headers: {
        'Content-Type': 'text/calendar; charset=utf-8',
        'Content-Disposition': `inline; filename="${name.replace(/\s/g, '-')}.ics"`,
        'Cache-Control': 'no-cache',
      },
    });
  } catch (err) {
    console.error(err);
    return new Response('Error\n', { status: 500 });
  }
}

// Only when running as the Edge Function (the tests import this file in Node).
if ((globalThis as any).Deno?.serve) (globalThis as any).Deno.serve(handle);
