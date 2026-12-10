-- Calendar subscription links for Rimbak, Krarim, Kririm and The Rimmens (all in this project).
-- Each account gets one secret token; the Edge Function "calendar-feed" turns
-- .../functions/v1/calendar-feed/<token>.ics into that account's events as an iCal file,
-- which Apple Calendar, Google Calendar and others can subscribe to.
-- Run once in the SQL editor. Safe to read: it holds no keys or tokens.

create table public.calendar_feeds (
  user_id uuid primary key references auth.users on delete cascade,
  token text not null unique,
  created_at timestamptz not null default now()
);

-- Nobody reads the tokens through the API; only the functions below and the
-- Edge Function (service role) touch this table.
alter table public.calendar_feeds enable row level security;
revoke all on public.calendar_feeds from public, anon, authenticated;
-- This project does not grant new tables to service_role by itself; the feed function
-- reads the tokens and Rimbak's answers with it (both grants ran 2026-12-10 after the rest).
grant select on public.calendar_feeds to service_role;
grant select on rimbak.responses to service_role;

-- The logged-in person's token, made on first use. renew = true replaces it,
-- so the old link stops working.
create function public.calendar_feed_link(renew boolean default false)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  t text;
begin
  if auth.uid() is null then
    raise exception 'Not logged in';
  end if;
  if not renew then
    select token into t from public.calendar_feeds where user_id = auth.uid();
    if t is not null then
      return t;
    end if;
  end if;
  -- 24 random bytes as 32 URL-safe characters.
  t := translate(encode(extensions.gen_random_bytes(24), 'base64'), '+/', '-_');
  insert into public.calendar_feeds (user_id, token) values (auth.uid(), t)
  on conflict (user_id) do update set token = excluded.token, created_at = now();
  return t;
end;
$$;

revoke execute on function public.calendar_feed_link(boolean) from public, anon;
grant execute on function public.calendar_feed_link(boolean) to authenticated;

-- Rimbak's site talks to the schema "rimbak", so it gets the same function there.
create function rimbak.calendar_feed_link(renew boolean default false)
returns text
language sql
security definer
set search_path = ''
as $$
  select public.calendar_feed_link(renew);
$$;

revoke execute on function rimbak.calendar_feed_link(boolean) from public, anon;
grant execute on function rimbak.calendar_feed_link(boolean) to authenticated;
