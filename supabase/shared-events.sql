-- Shared events: one event on both Rimbak (schema rimbak) and The Rimmens (public, space rimmens),
-- asked for by Christian 2026-12-10. Both copies stay in step (title, note, place, times; delete
-- removes both), and the answers live in ONE place, rimbak.responses, so an answer given on either
-- site shows on both: Alberte (Rimbak only) is seen on The Rimmens, Joan's answer on The Rimmens
-- is seen on Rimbak. People are matched across the sites by the name part of their login
-- (joan@rimmens.example is joan@familiekalender.example), as Rimbak's hub already does.
-- Rimbak sends the notifications for shared events; the shared notify function skips them.
-- "Hele dagen" cannot be shared (Rimbak has no all-day events), and a share cannot be undone
-- except by deleting the event (that would drop the Rimbak side's answers).
-- Run once in the SQL editor of project "krarim". One transaction: all or nothing.
begin;

create table public.shared_events (
  rimmens_event uuid not null unique references public.events on delete cascade,
  rimbak_event uuid not null unique references rimbak.events on delete cascade,
  created_at timestamptz not null default now(),
  primary key (rimmens_event, rimbak_event)
);
alter table public.shared_events enable row level security;
revoke all on public.shared_events from public, anon, authenticated;
grant select on public.shared_events to service_role;

-- Helpers (not callable from the sites) -------------------------------------

-- The name part of the logged-in account's address: "joan".
create function public.my_login_name()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select split_part(email, '@', 1) from auth.users where id = auth.uid();
$$;

-- The same person's Rimbak account, or null.
create function public.rimbak_twin(p_name text)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select u.id from auth.users u join rimbak.profiles p on p.id = u.id
  where u.email = p_name || '@familiekalender.example';
$$;

-- The same person's The Rimmens account, or null.
create function public.rimmens_twin(p_name text)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select u.id from auth.users u join public.profiles p on p.id = u.id
  where u.email = p_name || '@rimmens.example' and p.space = 'rimmens';
$$;

-- The login name of any account (for matching an event's creator).
create function public.login_name_of(p_user uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select split_part(email, '@', 1) from auth.users where id = p_user;
$$;

-- For the calendar feed (service role): a Rimmens account's Rimbak twin.
create function public.feed_rimbak_twin(p_user uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select public.rimbak_twin(public.login_name_of(p_user));
$$;

-- From The Rimmens --------------------------------------------------------------

create function public.can_share_to_rimbak()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(public.my_space() = 'rimmens', false)
     and public.rimbak_twin(public.my_login_name()) is not null;
$$;

-- A new event on The Rimmens and its Rimbak copy, in one go (so notifications see the link).
create function public.create_shared_event(
  p_title text, p_description text, p_location text,
  p_starts_at timestamptz, p_ends_at timestamptz, p_who uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  twin uuid := public.rimbak_twin(public.my_login_name());
  local_id uuid;
  remote_id uuid;
begin
  if not public.can_share_to_rimbak() then
    raise exception 'Du kan ikke dele aftaler med Rimbak';
  end if;
  if not public.partner_ok(p_who) then
    raise exception 'Ukendt person';
  end if;
  insert into public.events (title, description, location, starts_at, ends_at, all_day, who, created_by, space)
  values (p_title, coalesce(p_description, ''), coalesce(p_location, ''), p_starts_at, p_ends_at, false, p_who, auth.uid(), 'rimmens')
  returning id into local_id;
  insert into rimbak.events (title, description, location, starts_at, ends_at, created_by)
  values (p_title, coalesce(p_description, ''), coalesce(p_location, ''), p_starts_at, p_ends_at, twin)
  returning id into remote_id;
  insert into public.shared_events (rimmens_event, rimbak_event) values (local_id, remote_id);
  return local_id;
end;
$$;

-- Shares an existing The Rimmens event. Answers already given there move to Rimbak.
create function public.share_to_rimbak(p_event uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  ev public.events;
  owner uuid;
  remote_id uuid;
begin
  if not public.can_share_to_rimbak() then
    raise exception 'Du kan ikke dele aftaler med Rimbak';
  end if;
  select * into ev from public.events where id = p_event and space = 'rimmens';
  if ev.id is null then
    raise exception 'Aftalen findes ikke';
  end if;
  if ev.all_day then
    raise exception 'Aftaler hele dagen kan ikke lægges på Rimbak';
  end if;
  if exists (select 1 from public.shared_events where rimmens_event = p_event) then
    return (select rimbak_event from public.shared_events where rimmens_event = p_event);
  end if;
  owner := coalesce(public.rimbak_twin(public.login_name_of(ev.created_by)), public.rimbak_twin(public.my_login_name()));
  insert into rimbak.events (title, description, location, starts_at, ends_at, created_by)
  values (ev.title, ev.description, ev.location, ev.starts_at, ev.ends_at, owner)
  returning id into remote_id;
  insert into public.shared_events (rimmens_event, rimbak_event) values (p_event, remote_id);
  -- Move the answers without telling the creator about each one again.
  perform set_config('rimmen.sync', 'on', true);
  insert into rimbak.responses (event_id, user_id, status, note)
  select remote_id, t.twin, r.status, r.note
  from public.responses r
  cross join lateral (select public.rimbak_twin(public.login_name_of(r.user_id)) as twin) t
  where r.event_id = p_event and t.twin is not null
  on conflict (event_id, user_id) do nothing;
  delete from public.responses where event_id = p_event;
  perform set_config('rimmen.sync', 'off', true);
  return remote_id;
end;
$$;

-- Everyone on Rimbak and their answer (null: not answered) for the shared events among p_events.
create function public.shared_answers(p_events uuid[])
returns table (event_id uuid, user_name text, status text, note text, mine boolean)
language sql
stable
security definer
set search_path = ''
as $$
  select s.rimmens_event, p.name, r.status, coalesce(r.note, ''),
         p.id = public.rimbak_twin(public.my_login_name())
  from public.shared_events s
  join public.events e on e.id = s.rimmens_event and e.space = public.my_space()
  cross join rimbak.profiles p
  left join rimbak.responses r on r.event_id = s.rimbak_event and r.user_id = p.id
  where s.rimmens_event = any (p_events)
  order by p.name;
$$;

-- Your own answer on a shared event, stored with Rimbak's answers.
create function public.answer_shared(p_event uuid, p_status text, p_note text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  twin uuid := public.rimbak_twin(public.my_login_name());
  remote_id uuid;
begin
  select s.rimbak_event into remote_id
  from public.shared_events s join public.events e on e.id = s.rimmens_event
  where s.rimmens_event = p_event and e.space = public.my_space();
  if remote_id is null or twin is null then
    raise exception 'Du kan ikke svare på denne aftale';
  end if;
  insert into rimbak.responses (event_id, user_id, status, note, updated_at)
  values (remote_id, twin, p_status, left(coalesce(p_note, ''), 120), now())
  on conflict (event_id, user_id) do update
    set status = excluded.status, note = excluded.note, updated_at = now();
end;
$$;

-- From Rimbak --------------------------------------------------------------------

create function rimbak.can_share_to_rimmens()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select rimbak.is_member() and public.rimmens_twin(public.my_login_name()) is not null;
$$;

create function rimbak.create_shared_event(
  p_title text, p_description text, p_location text, p_starts_at timestamptz, p_ends_at timestamptz)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  twin uuid := public.rimmens_twin(public.my_login_name());
  local_id uuid;
  remote_id uuid;
begin
  if not rimbak.can_share_to_rimmens() then
    raise exception 'Du kan ikke dele begivenheder med The Rimmens';
  end if;
  insert into rimbak.events (title, description, location, starts_at, ends_at, created_by)
  values (p_title, coalesce(p_description, ''), coalesce(p_location, ''), p_starts_at, p_ends_at, auth.uid())
  returning id into local_id;
  insert into public.events (title, description, location, starts_at, ends_at, all_day, who, created_by, space)
  values (p_title, coalesce(p_description, ''), coalesce(p_location, ''), p_starts_at, p_ends_at, false, null, twin, 'rimmens')
  returning id into remote_id;
  insert into public.shared_events (rimmens_event, rimbak_event) values (remote_id, local_id);
  return local_id;
end;
$$;

-- Shares an existing Rimbak event (its creator or the admin).
create function rimbak.share_to_rimmens(p_event uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  ev rimbak.events;
  owner uuid;
  remote_id uuid;
begin
  if not rimbak.can_share_to_rimmens() then
    raise exception 'Du kan ikke dele begivenheder med The Rimmens';
  end if;
  select * into ev from rimbak.events where id = p_event;
  if ev.id is null or not (rimbak.is_admin() or ev.created_by = auth.uid()) then
    raise exception 'Begivenheden findes ikke';
  end if;
  if exists (select 1 from public.shared_events where rimbak_event = p_event) then
    return (select rimmens_event from public.shared_events where rimbak_event = p_event);
  end if;
  owner := coalesce(public.rimmens_twin(public.login_name_of(ev.created_by)), public.rimmens_twin(public.my_login_name()));
  insert into public.events (title, description, location, starts_at, ends_at, all_day, who, created_by, space)
  values (ev.title, ev.description, ev.location, ev.starts_at, ev.ends_at, false, null, owner, 'rimmens')
  returning id into remote_id;
  insert into public.shared_events (rimmens_event, rimbak_event) values (remote_id, p_event);
  return remote_id;
end;
$$;

-- Which Rimbak events are also on The Rimmens.
create function rimbak.shared_event_ids()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select s.rimbak_event from public.shared_events s where rimbak.is_member();
$$;

-- Keeping both copies in step ---------------------------------------------------

create function public.sync_shared_from_rimmens()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if pg_trigger_depth() > 1 then
    return new;
  end if;
  if (new.title, new.description, new.location, new.starts_at, new.ends_at, new.all_day)
     is not distinct from (old.title, old.description, old.location, old.starts_at, old.ends_at, old.all_day) then
    return new;
  end if;
  if not exists (select 1 from public.shared_events where rimmens_event = new.id) then
    return new;
  end if;
  if new.all_day then
    raise exception 'En aftale, der også ligger på Rimbak, kan ikke være hele dagen';
  end if;
  update rimbak.events
  set title = new.title, description = new.description, location = new.location,
      starts_at = new.starts_at, ends_at = new.ends_at
  where id = (select rimbak_event from public.shared_events where rimmens_event = new.id);
  return new;
end;
$$;

create function public.sync_shared_from_rimbak()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if pg_trigger_depth() > 1 then
    return new;
  end if;
  if (new.title, new.description, new.location, new.starts_at, new.ends_at)
     is not distinct from (old.title, old.description, old.location, old.starts_at, old.ends_at) then
    return new;
  end if;
  update public.events
  set title = new.title, description = new.description, location = new.location,
      starts_at = new.starts_at, ends_at = new.ends_at
  where id = (select rimmens_event from public.shared_events where rimbak_event = new.id);
  return new;
end;
$$;

-- Deleting one copy deletes the other.
create function public.delete_shared_from_rimmens()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if pg_trigger_depth() > 1 then
    return old;
  end if;
  delete from rimbak.events where id = (select rimbak_event from public.shared_events where rimmens_event = old.id);
  return old;
end;
$$;

create function public.delete_shared_from_rimbak()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if pg_trigger_depth() > 1 then
    return old;
  end if;
  delete from public.events where id = (select rimmens_event from public.shared_events where rimbak_event = old.id);
  return old;
end;
$$;

create trigger events_sync_shared after update on public.events
  for each row execute function public.sync_shared_from_rimmens();
create trigger events_sync_shared after update on rimbak.events
  for each row execute function public.sync_shared_from_rimbak();
create trigger events_delete_shared before delete on public.events
  for each row execute function public.delete_shared_from_rimmens();
create trigger events_delete_shared before delete on rimbak.events
  for each row execute function public.delete_shared_from_rimbak();

-- Rimbak's answer notice, unchanged except that answers moved by share_to_rimbak are skipped.
create or replace function rimbak.queue_response_notice()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if current_setting('rimmen.sync', true) = 'on' then
    return null;
  end if;
  if tg_op = 'UPDATE' and new.status = old.status and new.note = old.note then
    return null;
  end if;
  if not exists (select 1 from rimbak.events e where e.id = new.event_id and e.starts_at > now()) then
    return null;
  end if;
  insert into rimbak.response_notices (event_id, user_id, status, note)
  values (new.event_id, new.user_id, new.status, new.note);
  perform rimbak.post_notify();
  return null;
exception when others then
  return null;
end;
$$;

-- Who may call what -----------------------------------------------------------------

revoke execute on function public.my_login_name(), public.rimbak_twin(text), public.rimmens_twin(text),
  public.login_name_of(uuid), public.feed_rimbak_twin(uuid),
  public.sync_shared_from_rimmens(), public.sync_shared_from_rimbak(),
  public.delete_shared_from_rimmens(), public.delete_shared_from_rimbak()
  from public, anon, authenticated;
grant execute on function public.feed_rimbak_twin(uuid) to service_role;

revoke execute on function public.can_share_to_rimbak(),
  public.create_shared_event(text, text, text, timestamptz, timestamptz, uuid),
  public.share_to_rimbak(uuid), public.shared_answers(uuid[]), public.answer_shared(uuid, text, text),
  rimbak.can_share_to_rimmens(), rimbak.create_shared_event(text, text, text, timestamptz, timestamptz),
  rimbak.share_to_rimmens(uuid), rimbak.shared_event_ids()
  from public, anon;
grant execute on function public.can_share_to_rimbak(),
  public.create_shared_event(text, text, text, timestamptz, timestamptz, uuid),
  public.share_to_rimbak(uuid), public.shared_answers(uuid[]), public.answer_shared(uuid, text, text),
  rimbak.can_share_to_rimmens(), rimbak.create_shared_event(text, text, text, timestamptz, timestamptz),
  rimbak.share_to_rimmens(uuid), rimbak.shared_event_ids()
  to authenticated;

commit;
