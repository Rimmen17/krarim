-- Access and sync test for shared-events.sql, as real accounts (Nicolai and Joan on Rimbak and
-- The Rimmens, Nicolai on Krarim). It ends in an error on purpose, so the whole run is ROLLED BACK:
-- nothing is kept and no notification is sent (pg_net only sends after a commit). The error message
-- lists PASS/FAIL per check. Paste into the SQL editor.
do $$
declare
  joan_r uuid := (select id from auth.users where email = 'joan@rimmens.example');
  nic_r uuid := (select id from auth.users where email = 'nicolai@rimmens.example');
  joan_b uuid := (select id from auth.users where email = 'joan@familiekalender.example');
  nic_b uuid := (select id from auth.users where email = 'nicolai@familiekalender.example');
  nic_k uuid := (select id from auth.users where email = 'nicolai@krarim.example');
  ev uuid; rb uuid; rb2 uuid; pub2 uuid; ev3 uuid; rb3 uuid;
  n int; b boolean; t text; ts timestamptz;
  res text := '';
  everyone int := (select count(*) from rimbak.profiles); -- counted before acting as anyone
begin
  -- Krarim account: may not share, sees nothing.
  perform set_config('role', 'authenticated', true);
  perform set_config('request.jwt.claims', json_build_object('sub', nic_k, 'role', 'authenticated')::text, true);
  res := res || format(E'\n%s %s :: %s', case when coalesce(not public.can_share_to_rimbak(), false) then 'PASS' else 'FAIL' end, 'krarim cannot share', '');
  begin
    perform public.create_shared_event('x', '', '', '2027-01-15 17:00+00', null, null);
    res := res || format(E'\n%s %s :: %s', case when coalesce(false, false) then 'PASS' else 'FAIL' end, 'krarim create refused', 'was allowed');
  exception when others then
    res := res || format(E'\n%s %s :: %s', case when coalesce(true, false) then 'PASS' else 'FAIL' end, 'krarim create refused', sqlerrm);
  end;

  -- Joan on The Rimmens creates a shared event.
  perform set_config('request.jwt.claims', json_build_object('sub', joan_r, 'role', 'authenticated')::text, true);
  res := res || format(E'\n%s %s :: %s', case when coalesce(public.can_share_to_rimbak(), false) then 'PASS' else 'FAIL' end, 'joan (rimmens) can share', '');
  ev := public.create_shared_event('TEST delt aftale', 'note', 'Hjemme', '2027-01-15 17:00+00', '2027-01-15 19:00+00', null);

  perform set_config('role', 'postgres', true);
  select rimbak_event into rb from public.shared_events where rimmens_event = ev;
  select count(*) into n from rimbak.events where id = rb and title = 'TEST delt aftale' and created_by = joan_b and location = 'Hjemme';
  res := res || format(E'\n%s %s :: %s', case when coalesce(n = 1, false) then 'PASS' else 'FAIL' end, 'rimbak copy made, creator is joan on rimbak', rb::text);

  -- Nicolai on Rimbak sees it, answers himself, cannot answer for Joan.
  perform set_config('role', 'authenticated', true);
  perform set_config('request.jwt.claims', json_build_object('sub', nic_b, 'role', 'authenticated')::text, true);
  select count(*) into n from rimbak.events where id = rb;
  res := res || format(E'\n%s %s :: %s', case when coalesce(n = 1, false) then 'PASS' else 'FAIL' end, 'nicolai (rimbak) sees the copy', '');
  res := res || format(E'\n%s %s :: %s', case when coalesce(rb in (select rimbak.shared_event_ids()), false) then 'PASS' else 'FAIL' end, 'rimbak knows it is shared', '');
  insert into rimbak.responses (event_id, user_id, status, note) values (rb, nic_b, 'late', '10 min');
  begin
    insert into rimbak.responses (event_id, user_id, status, note) values (rb, joan_b, 'not_joining', '');
    res := res || format(E'\n%s %s :: %s', case when coalesce(false, false) then 'PASS' else 'FAIL' end, 'nicolai cannot answer for joan', 'was allowed');
  exception when others then
    res := res || format(E'\n%s %s :: %s', case when coalesce(true, false) then 'PASS' else 'FAIL' end, 'nicolai cannot answer for joan', sqlerrm);
  end;

  -- Joan answers on The Rimmens; everyone on Rimbak is listed there.
  perform set_config('request.jwt.claims', json_build_object('sub', joan_r, 'role', 'authenticated')::text, true);
  perform public.answer_shared(ev, 'joining', 'glæder mig');
  select count(*) into n from public.shared_answers(array[ev]);
  res := res || format(E'\n%s %s :: %s', case when coalesce(n = everyone, false) then 'PASS' else 'FAIL' end, 'the rimmens lists everyone on rimbak', n::text);
  select status into t from public.shared_answers(array[ev]) where user_name = 'Nicolai';
  res := res || format(E'\n%s %s :: %s', case when coalesce(t = 'late', false) then 'PASS' else 'FAIL' end, 'nicolai''s rimbak answer shows on the rimmens', coalesce(t, 'null'));
  select mine into b from public.shared_answers(array[ev]) where status = 'joining' and note = 'glæder mig';
  res := res || format(E'\n%s %s :: %s', case when coalesce(b, false) then 'PASS' else 'FAIL' end, 'joan''s own answer is marked mine', '');

  -- Joan on Rimbak sees the answer she gave on The Rimmens.
  perform set_config('request.jwt.claims', json_build_object('sub', joan_b, 'role', 'authenticated')::text, true);
  select status into t from rimbak.responses where event_id = rb and user_id = joan_b;
  res := res || format(E'\n%s %s :: %s', case when coalesce(t = 'joining', false) then 'PASS' else 'FAIL' end, 'joan''s the rimmens answer shows on rimbak', coalesce(t, 'null'));

  -- Edits follow both ways.
  perform set_config('request.jwt.claims', json_build_object('sub', nic_r, 'role', 'authenticated')::text, true);
  update public.events set title = 'TEST delt aftale 2', starts_at = '2027-01-15 18:00+00' where id = ev;
  perform set_config('request.jwt.claims', json_build_object('sub', joan_b, 'role', 'authenticated')::text, true);
  select title, starts_at into t, ts from rimbak.events where id = rb;
  res := res || format(E'\n%s %s :: %s', case when coalesce(t = 'TEST delt aftale 2' and ts = '2027-01-15 18:00+00', false) then 'PASS' else 'FAIL' end, 'edit on the rimmens reaches rimbak', t);
  update rimbak.events set location = 'Hos Joan' where id = rb;
  perform set_config('request.jwt.claims', json_build_object('sub', nic_r, 'role', 'authenticated')::text, true);
  select location into t from public.events where id = ev;
  res := res || format(E'\n%s %s :: %s', case when coalesce(t = 'Hos Joan', false) then 'PASS' else 'FAIL' end, 'edit on rimbak reaches the rimmens', t);
  begin
    update public.events set all_day = true where id = ev;
    res := res || format(E'\n%s %s :: %s', case when coalesce(false, false) then 'PASS' else 'FAIL' end, 'shared event cannot become all-day', 'was allowed');
  exception when others then
    res := res || format(E'\n%s %s :: %s', case when coalesce(true, false) then 'PASS' else 'FAIL' end, 'shared event cannot become all-day', sqlerrm);
  end;

  -- Krarim cannot read or answer it.
  perform set_config('request.jwt.claims', json_build_object('sub', nic_k, 'role', 'authenticated')::text, true);
  select count(*) into n from public.shared_answers(array[ev]);
  res := res || format(E'\n%s %s :: %s', case when coalesce(n = 0, false) then 'PASS' else 'FAIL' end, 'krarim reads no shared answers', n::text);
  select count(*) into n from public.events where id = ev;
  res := res || format(E'\n%s %s :: %s', case when coalesce(n = 0, false) then 'PASS' else 'FAIL' end, 'krarim does not see the event', '');
  begin
    perform public.answer_shared(ev, 'joining', '');
    res := res || format(E'\n%s %s :: %s', case when coalesce(false, false) then 'PASS' else 'FAIL' end, 'krarim cannot answer', 'was allowed');
  exception when others then
    res := res || format(E'\n%s %s :: %s', case when coalesce(true, false) then 'PASS' else 'FAIL' end, 'krarim cannot answer', sqlerrm);
  end;

  -- From Rimbak: Nicolai shares a new event with The Rimmens.
  perform set_config('request.jwt.claims', json_build_object('sub', nic_b, 'role', 'authenticated')::text, true);
  res := res || format(E'\n%s %s :: %s', case when coalesce(rimbak.can_share_to_rimmens(), false) then 'PASS' else 'FAIL' end, 'nicolai (rimbak) can share', '');
  rb2 := rimbak.create_shared_event('TEST fra Rimbak', '', '', '2027-01-16 17:00+00', null);
  perform set_config('role', 'postgres', true);
  select rimmens_event into pub2 from public.shared_events where rimbak_event = rb2;
  select count(*) into n from public.events where id = pub2 and space = 'rimmens' and created_by = nic_r;
  res := res || format(E'\n%s %s :: %s', case when coalesce(n = 1, false) then 'PASS' else 'FAIL' end, 'the rimmens copy made, creator is nicolai there', coalesce(pub2::text, 'null'));

  -- Sharing an existing The Rimmens event moves its answers, silently.
  perform set_config('role', 'authenticated', true);
  perform set_config('request.jwt.claims', json_build_object('sub', joan_r, 'role', 'authenticated')::text, true);
  insert into public.events (title, starts_at, created_by) values ('TEST deles bagefter', '2027-01-17 17:00+00', joan_r) returning id into ev3;
  insert into public.responses (event_id, user_id, status) values (ev3, joan_r, 'joining');
  perform set_config('request.jwt.claims', json_build_object('sub', nic_r, 'role', 'authenticated')::text, true);
  insert into public.responses (event_id, user_id, status) values (ev3, nic_r, 'not_joining');
  perform set_config('request.jwt.claims', json_build_object('sub', joan_r, 'role', 'authenticated')::text, true);
  rb3 := public.share_to_rimbak(ev3);
  perform set_config('role', 'postgres', true);
  select count(*) into n from rimbak.responses where event_id = rb3
    and ((user_id = joan_b and status = 'joining') or (user_id = nic_b and status = 'not_joining'));
  res := res || format(E'\n%s %s :: %s', case when coalesce(n = 2, false) then 'PASS' else 'FAIL' end, 'existing answers moved to rimbak', n::text);
  select count(*) into n from public.responses where event_id = ev3;
  res := res || format(E'\n%s %s :: %s', case when coalesce(n = 0, false) then 'PASS' else 'FAIL' end, 'nothing left in the rimmens answers', n::text);
  select count(*) into n from rimbak.response_notices where event_id = rb3;
  res := res || format(E'\n%s %s :: %s', case when coalesce(n = 0, false) then 'PASS' else 'FAIL' end, 'moving answers notifies nobody', n::text);

  -- Deleting one side deletes the other.
  perform set_config('role', 'authenticated', true);
  perform set_config('request.jwt.claims', json_build_object('sub', nic_r, 'role', 'authenticated')::text, true);
  delete from public.events where id = ev;
  perform set_config('role', 'postgres', true);
  select count(*) into n from rimbak.events where id = rb;
  res := res || format(E'\n%s %s :: %s', case when coalesce(n = 0, false) then 'PASS' else 'FAIL' end, 'delete on the rimmens removes rimbak copy', '');
  perform set_config('role', 'authenticated', true);
  perform set_config('request.jwt.claims', json_build_object('sub', nic_b, 'role', 'authenticated')::text, true);
  delete from rimbak.events where id = rb2;
  perform set_config('role', 'postgres', true);
  select count(*) into n from public.events where id = pub2;
  res := res || format(E'\n%s %s :: %s', case when coalesce(n = 0, false) then 'PASS' else 'FAIL' end, 'delete on rimbak removes the rimmens copy', '');

  -- Visitors get nothing.
  perform set_config('role', 'anon', true);
  perform set_config('request.jwt.claims', '{"role":"anon"}', true);
  begin
    perform public.can_share_to_rimbak();
    res := res || format(E'\n%s %s :: %s', case when coalesce(false, false) then 'PASS' else 'FAIL' end, 'visitor refused', 'was allowed');
  exception when others then
    res := res || format(E'\n%s %s :: %s', case when coalesce(true, false) then 'PASS' else 'FAIL' end, 'visitor refused', sqlerrm);
  end;
  perform set_config('role', 'postgres', true);
  -- Ending in an error rolls everything back; the message carries the results.
  raise exception 'RESULTS:%', res;
exception when others then
  if sqlerrm like 'RESULTS:%' then
    raise;
  end if;
  raise exception 'RESULTS:% 
STOPPED BY ERROR: %', res, sqlerrm;
end;
$$;
