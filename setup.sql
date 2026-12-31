-- 好友出遊分帳 trip-split setup.sql
-- Idempotent. Creates ONLY trip_* tables/functions. Touches no existing tables.
-- Auth: token SHA-256 hash for login; member token_plain also stored so admin
-- can re-copy the same fixed link (only trip_admin_get_member_link returns it;
-- trip_get_trip never includes it). Admin token plaintext is never stored.
-- Tables: RLS enabled, no anon/authenticated policies, no table grants.
-- Access only via SECURITY DEFINER RPCs granted EXECUTE to anon/authenticated.

create extension if not exists pgcrypto;

-- ============ tables ============
create table if not exists public.trip_admin (
  id int primary key check (id = 1),
  token_hash text not null check (token_hash ~ '^[0-9a-f]{64}$'),
  created_at timestamptz not null default now()
);

create table if not exists public.trips (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 80),
  start_date date,
  end_date date,
  locked boolean not null default false,
  archived boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.trip_members (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null references public.trips(id) on delete cascade,
  name text not null check (char_length(name) between 1 and 40),
  token_hash text unique check (token_hash is null or token_hash ~ '^[0-9a-f]{64}$'),
  active boolean not null default true,
  sort int not null default 0,
  created_at timestamptz not null default now()
);
create index if not exists trip_members_trip_idx on public.trip_members(trip_id, sort);
-- admin (Max) is a member of every trip he creates; no separate member link
alter table public.trip_members add column if not exists is_admin boolean not null default false;
alter table public.trip_members add column if not exists line_user_id text;
-- v1.48: one LINE binding remembered across trips (same member name auto-matches)
drop index if exists public.trip_members_line_user_id_idx;
create index if not exists trip_members_line_user_id_idx
  on public.trip_members(line_user_id) where line_user_id is not null;
create table if not exists public.trip_line_bindings (
  line_user_id text primary key check (line_user_id ~ '^U[0-9a-f]{32}$'),
  member_name text not null,
  created_at timestamptz not null default now()
);
alter table public.trip_line_bindings enable row level security;
alter table public.trip_members add column if not exists pay_info text;
-- v1.43: fixed member link, retrievable by admin only (see header note)
alter table public.trip_members add column if not exists token_plain text
  check (token_plain is null or char_length(token_plain) between 16 and 200);

create table if not exists public.trip_stops (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null references public.trips(id) on delete cascade,
  date date not null,
  time time,
  name text not null check (char_length(name) between 1 and 80),
  created_at timestamptz not null default now()
);
create index if not exists trip_stops_trip_idx on public.trip_stops(trip_id, date, time);

create table if not exists public.trip_expenses (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null references public.trips(id) on delete cascade,
  stop_id uuid references public.trip_stops(id) on delete set null,
  date date not null,
  time time,
  title text not null check (char_length(title) between 1 and 80),
  category text not null check (category in ('餐飲','交通','住宿','門票','購物','其他')),
  total int not null check (total between 0 and 10000000),
  payer_id uuid not null references public.trip_members(id),
  creator_id uuid references public.trip_members(id),
  mode text not null check (mode in ('equal','individual','mixed')),
  shared_amount int check (shared_amount is null or shared_amount between 0 and 10000000),
  remainder_member_id uuid references public.trip_members(id),
  no_receipt boolean not null default false,
  note text not null default '' check (char_length(note) <= 500),
  deleted boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.trip_expenses add column if not exists nav_place text;
alter table public.trip_expenses drop constraint if exists trip_expenses_nav_place_check;
alter table public.trip_expenses add constraint trip_expenses_nav_place_check check (nav_place is null or char_length(nav_place) <= 500);
create index if not exists trip_expenses_trip_idx on public.trip_expenses(trip_id, date, time) where not deleted;

create table if not exists public.trip_participants (
  expense_id uuid not null references public.trip_expenses(id) on delete cascade,
  member_id uuid not null references public.trip_members(id) on delete cascade,
  amount int check (amount is null or amount between 0 and 10000000),
  extra_amount int check (extra_amount is null or extra_amount between 0 and 10000000),
  filled_at timestamptz,
  updated_by uuid references public.trip_members(id),
  primary key (expense_id, member_id)
);

create table if not exists public.trip_receipts (
  id uuid primary key default gen_random_uuid(),
  expense_id uuid not null references public.trip_expenses(id) on delete cascade,
  mime text not null check (mime in ('image/jpeg','image/png','image/webp')),
  data_base64 text not null check (char_length(data_base64) <= 1200000),
  width int check (width is null or width between 1 and 10000),
  height int check (height is null or height between 1 and 10000),
  size_bytes int check (size_bytes is null or size_bytes between 0 and 2000000),
  uploaded_by uuid references public.trip_members(id),
  created_at timestamptz not null default now()
);
create index if not exists trip_receipts_expense_idx on public.trip_receipts(expense_id);

create table if not exists public.trip_history (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null references public.trips(id) on delete cascade,
  expense_id uuid references public.trip_expenses(id) on delete set null,
  actor_member_id uuid references public.trip_members(id),
  action text not null check (char_length(action) between 1 and 60),
  detail jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists trip_history_trip_idx on public.trip_history(trip_id, created_at desc);

alter table public.trip_admin enable row level security;
alter table public.trips enable row level security;
alter table public.trip_members enable row level security;
alter table public.trip_stops enable row level security;
alter table public.trip_expenses enable row level security;
alter table public.trip_participants enable row level security;
alter table public.trip_receipts enable row level security;
alter table public.trip_history enable row level security;

revoke all on public.trip_admin, public.trips, public.trip_members, public.trip_stops,
  public.trip_expenses, public.trip_participants, public.trip_receipts, public.trip_history
  from public, anon, authenticated;

-- Seed admin token hash (plaintext is only in ADMIN_LINK.txt, never committed).
insert into public.trip_admin (id, token_hash) values (1, '5ff4c1ab1fc180bbf6dcb54ccb269bd8e724373697efb82d3c38a49057bc994e')
on conflict (id) do nothing;

-- ============ internal helpers (no direct execute grants) ============
create or replace function public.trip__hash(p_token text) returns text
language sql immutable as $$
  select encode(sha256(convert_to(coalesce(p_token,''), 'UTF8')), 'hex')
$$;

create or replace function public.trip__auth(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_hash text; v_m record;
begin
  if p_token is null or char_length(p_token) < 16 or char_length(p_token) > 200 then
    raise exception 'unauthorized';
  end if;
  v_hash := public.trip__hash(p_token);
  if exists (select 1 from public.trip_admin where id = 1 and token_hash = v_hash) then
    return jsonb_build_object('role','admin','member_id',null,'trip_id',null);
  end if;
  select m.id, m.trip_id, m.name, m.is_admin into v_m
    from public.trip_members m where m.token_hash = v_hash and m.active;
  if not found then raise exception 'unauthorized'; end if;
  if v_m.is_admin then
    return jsonb_build_object('role','admin','member_id',v_m.id,'trip_id',null,'member_name',v_m.name);
  end if;
  return jsonb_build_object('role','member','member_id',v_m.id,'trip_id',v_m.trip_id,'member_name',v_m.name);
end $$;

create or replace function public.trip__require_admin(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_auth jsonb;
begin
  v_auth := public.trip__auth(p_token);
  if v_auth->>'role' <> 'admin' then raise exception 'admin only'; end if;
  return v_auth;
end $$;

create or replace function public.trip__require_trip(p_token text, p_trip_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_auth jsonb; v_m record;
begin
  v_auth := public.trip__auth(p_token);
  if not exists (select 1 from public.trips where id = p_trip_id) then
    raise exception 'trip not found';
  end if;
  if v_auth->>'role' = 'member' and (v_auth->>'trip_id')::uuid <> p_trip_id then
    raise exception 'unauthorized';
  end if;
  if v_auth->>'role' = 'admin' then
    -- admin acts as his own member row in this trip (fill own amount etc.)
    select m.id, m.name into v_m from public.trip_members m
     where m.trip_id = p_trip_id and m.is_admin and m.active limit 1;
    if found then
      v_auth := v_auth || jsonb_build_object('member_id', v_m.id, 'member_name', v_m.name);
    end if;
  end if;
  return v_auth;
end $$;

-- v1.43 admin preview: admin acts as a member of the trip. Returned auth has
-- role 'member' (so member permissions apply, no admin bypass), member_id =
-- previewed member, actor_member_id = admin's own member row, on_behalf=true.
create or replace function public.trip__require_trip_as(p_token text, p_trip_id uuid,
  p_as_member_id uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_auth jsonb; v_m record; v_admin_member uuid;
begin
  if p_as_member_id is null then
    return public.trip__require_trip(p_token, p_trip_id);
  end if;
  perform public.trip__require_admin(p_token);
  if not exists (select 1 from public.trips where id = p_trip_id) then
    raise exception 'trip not found';
  end if;
  select m.id, m.name into v_m from public.trip_members m
   where m.id = p_as_member_id and m.trip_id = p_trip_id and m.active and not m.is_admin;
  if not found then raise exception 'member not found'; end if;
  select m.id into v_admin_member from public.trip_members m
   where m.trip_id = p_trip_id and m.is_admin and m.active limit 1;
  return jsonb_build_object('role','member','member_id',v_m.id,'trip_id',p_trip_id,
    'member_name',v_m.name,'on_behalf',true,'actor_member_id',v_admin_member);
end $$;

create or replace function public.trip__check_unlocked(p_trip_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.trips where id = p_trip_id and locked) then
    raise exception 'trip locked';
  end if;
end $$;

create or replace function public.trip__history(p_trip_id uuid, p_expense_id uuid,
  p_actor uuid, p_action text, p_detail jsonb) returns void
language sql security definer set search_path = public as $$
  insert into public.trip_history (trip_id, expense_id, actor_member_id, action, detail)
  values (p_trip_id, p_expense_id, p_actor, p_action, coalesce(p_detail,'{}'::jsonb))
$$;

create or replace function public.trip__int(p jsonb, p_key text) returns int
language plpgsql immutable as $$
declare v text;
begin
  v := p->>p_key;
  if v is null then return null; end if;
  if v !~ '^-?[0-9]+$' then raise exception 'invalid amount: %', p_key; end if;
  return v::int;
end $$;

-- Recompute equal shares (mode equal: shared=total; mixed: shared_amount).
-- Remainder goes entirely to remainder_member_id (must be a participant).
create or replace function public.trip__apply_equal(p_expense_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_e record; v_n int; v_base int; v_rem int; v_shared int;
begin
  select * into v_e from public.trip_expenses where id = p_expense_id;
  if v_e.mode = 'individual' then return; end if;
  v_shared := case when v_e.mode = 'equal' then v_e.total else coalesce(v_e.shared_amount,0) end;
  select count(*) into v_n from public.trip_participants where expense_id = p_expense_id;
  if v_n = 0 then raise exception 'no participants'; end if;
  v_base := v_shared / v_n;
  v_rem := v_shared - v_base * v_n;
  update public.trip_participants
     set amount = v_base + case when member_id = v_e.remainder_member_id then v_rem else 0 end,
         filled_at = case when v_e.mode = 'equal' then coalesce(filled_at, now()) else filled_at end
   where expense_id = p_expense_id;
end $$;

revoke all on function public.trip__hash(text), public.trip__auth(text),
  public.trip__require_admin(text), public.trip__require_trip(text,uuid),
  public.trip__require_trip_as(text,uuid,uuid),
  public.trip__check_unlocked(uuid),
  public.trip__history(uuid,uuid,uuid,text,jsonb),
  public.trip__int(jsonb,text), public.trip__apply_equal(uuid)
  from public, anon, authenticated;

-- ============ public RPCs ============
create or replace function public.trip_whoami(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_auth jsonb; v_trip text;
begin
  v_auth := public.trip__auth(p_token);
  if v_auth->>'role' = 'member' then
    select name into v_trip from public.trips where id = (v_auth->>'trip_id')::uuid;
    v_auth := v_auth || jsonb_build_object('trip_name', v_trip);
  end if;
  return v_auth;
end $$;

create or replace function public.trip_admin_list_trips(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.trip__require_admin(p_token);
  return coalesce((select jsonb_agg(row order by (row->>'created_at') desc) from (
    select jsonb_build_object(
      'id', t.id, 'name', t.name, 'start_date', t.start_date, 'end_date', t.end_date,
      'locked', t.locked, 'archived', t.archived, 'created_at', t.created_at,
      'member_count', (select count(*) from public.trip_members m where m.trip_id = t.id and m.active),
      'expense_count', (select count(*) from public.trip_expenses e where e.trip_id = t.id and not e.deleted)
    ) as row from public.trips t) s), '[]'::jsonb);
end $$;

create or replace function public.trip_admin_create_trip(p_token text, p_name text,
  p_start_date date default null, p_end_date date default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_me uuid;
begin
  perform public.trip__require_admin(p_token);
  if char_length(trim(coalesce(p_name,''))) not between 1 and 80 then raise exception 'invalid name'; end if;
  insert into public.trips (name, start_date, end_date)
  values (trim(p_name), p_start_date, p_end_date) returning id into v_id;
  insert into public.trip_members (trip_id, name, token_hash, sort, is_admin)
  values (v_id, 'Max', null, 0, true) returning id into v_me;
  perform public.trip__history(v_id, null, v_me, 'create_trip', jsonb_build_object('name', trim(p_name)));
  return jsonb_build_object('id', v_id);
end $$;

create or replace function public.trip_admin_update_trip(p_token text, p_trip_id uuid, p_patch jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_old record;
begin
  perform public.trip__require_admin(p_token);
  select * into v_old from public.trips where id = p_trip_id;
  if not found then raise exception 'trip not found'; end if;
  if p_patch ? 'name' and char_length(trim(coalesce(p_patch->>'name',''))) not between 1 and 80 then
    raise exception 'invalid name';
  end if;
  update public.trips set
    name = case when p_patch ? 'name' then trim(p_patch->>'name') else name end,
    start_date = case when p_patch ? 'start_date' then nullif(p_patch->>'start_date','')::date else start_date end,
    end_date = case when p_patch ? 'end_date' then nullif(p_patch->>'end_date','')::date else end_date end,
    locked = case when p_patch ? 'locked' then (p_patch->>'locked')::boolean else locked end,
    archived = case when p_patch ? 'archived' then (p_patch->>'archived')::boolean else archived end,
    updated_at = now()
  where id = p_trip_id;
  perform public.trip__history(p_trip_id, null, null, 'update_trip',
    jsonb_build_object('patch', p_patch, 'old_locked', v_old.locked, 'old_name', v_old.name));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.trip_admin_delete_trip(p_token text, p_trip_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.trip__require_admin(p_token);
  if not exists (select 1 from public.trips where id = p_trip_id) then
    raise exception 'trip not found';
  end if;
  -- delete children explicitly in FK-safe order (receipts/participants/history
  -- reference members without cascade, so a bare trips delete can fail)
  delete from public.trip_receipts where expense_id in
    (select id from public.trip_expenses where trip_id = p_trip_id);
  delete from public.trip_participants where expense_id in
    (select id from public.trip_expenses where trip_id = p_trip_id);
  delete from public.trip_history where trip_id = p_trip_id;
  delete from public.trip_expenses where trip_id = p_trip_id;
  delete from public.trip_stops where trip_id = p_trip_id;
  delete from public.trip_members where trip_id = p_trip_id;
  delete from public.trips where id = p_trip_id;
  return jsonb_build_object('ok', true);
end $$;

drop function if exists public.trip_admin_add_member(text,uuid,text,text);
create or replace function public.trip_admin_add_member(p_token text, p_trip_id uuid,
  p_name text, p_token_hash text, p_token_plain text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_sort int; v_line text;
begin
  perform public.trip__require_admin(p_token);
  if not exists (select 1 from public.trips where id = p_trip_id) then raise exception 'trip not found'; end if;
  if char_length(trim(coalesce(p_name,''))) not between 1 and 40 then raise exception 'invalid name'; end if;
  if coalesce(p_token_hash,'') !~ '^[0-9a-f]{64}$' then raise exception 'invalid token hash'; end if;
  select coalesce(max(sort),0)+1 into v_sort from public.trip_members where trip_id = p_trip_id;
  if p_token_plain is not null and public.trip__hash(p_token_plain) <> p_token_hash then
    raise exception 'token mismatch';
  end if;
  select line_user_id into v_line from public.trip_line_bindings
   where member_name = trim(p_name) limit 1;
  insert into public.trip_members (trip_id, name, token_hash, token_plain, sort, line_user_id)
  values (p_trip_id, trim(p_name), p_token_hash, p_token_plain, v_sort, v_line) returning id into v_id;
  perform public.trip__history(p_trip_id, null, null, 'add_member',
    jsonb_build_object('member_id', v_id, 'name', trim(p_name)));
  return jsonb_build_object('id', v_id);
end $$;

create or replace function public.trip_admin_add_self(p_token text, p_trip_id uuid,
  p_name text default 'Max', p_member_id uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_sort int;
begin
  perform public.trip__require_admin(p_token);
  if not exists (select 1 from public.trips where id = p_trip_id) then raise exception 'trip not found'; end if;
  select id into v_id from public.trip_members
   where trip_id = p_trip_id and is_admin limit 1;
  if v_id is not null then return jsonb_build_object('id', v_id, 'already', true); end if;
  if p_member_id is not null then
    -- claim an existing member row as the admin himself; its link stops working
    update public.trip_members set is_admin = true, token_hash = null, token_plain = null, active = true
     where id = p_member_id and trip_id = p_trip_id returning id into v_id;
    if not found then raise exception 'member not found'; end if;
  else
    if char_length(trim(coalesce(p_name,''))) not between 1 and 40 then raise exception 'invalid name'; end if;
    select coalesce(min(sort),1)-1 into v_sort from public.trip_members where trip_id = p_trip_id;
    insert into public.trip_members (trip_id, name, token_hash, sort, is_admin)
    values (p_trip_id, trim(p_name), null, v_sort, true) returning id into v_id;
  end if;
  perform public.trip__history(p_trip_id, null, v_id, 'add_self', jsonb_build_object('member_id', v_id));
  return jsonb_build_object('id', v_id);
end $$;

drop function if exists public.trip_admin_regenerate_member(text,uuid,text);
create or replace function public.trip_admin_regenerate_member(p_token text, p_member_id uuid,
  p_token_hash text, p_token_plain text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_trip uuid;
begin
  perform public.trip__require_admin(p_token);
  if coalesce(p_token_hash,'') !~ '^[0-9a-f]{64}$' then raise exception 'invalid token hash'; end if;
  if p_token_plain is not null and public.trip__hash(p_token_plain) <> p_token_hash then
    raise exception 'token mismatch';
  end if;
  update public.trip_members set token_hash = p_token_hash, token_plain = p_token_plain, active = true
   where id = p_member_id and not is_admin returning trip_id into v_trip;
  if not found then raise exception 'member not found'; end if;
  perform public.trip__history(v_trip, null, null, 'regenerate_member',
    jsonb_build_object('member_id', p_member_id));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.trip_admin_deactivate_member(p_token text, p_member_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_trip uuid;
begin
  perform public.trip__require_admin(p_token);
  update public.trip_members set active = false
   where id = p_member_id and not is_admin returning trip_id into v_trip;
  if not found then raise exception 'member not found'; end if;
  perform public.trip__history(v_trip, null, null, 'deactivate_member',
    jsonb_build_object('member_id', p_member_id));
  return jsonb_build_object('ok', true);
end $$;

-- v1.43 fixed link: returns the member's existing token_plain (same link every
-- time). Legacy members without token_plain: first call stores the candidate
-- hash/plain supplied by the frontend (that becomes the fixed link; any older
-- link stops working that one time). Admin only.
create or replace function public.trip_admin_get_member_link(p_token text, p_member_id uuid,
  p_new_token_hash text default null, p_new_token_plain text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_m record;
begin
  perform public.trip__require_admin(p_token);
  select * into v_m from public.trip_members where id = p_member_id and not is_admin;
  if not found then raise exception 'member not found'; end if;
  if v_m.token_plain is not null then
    return jsonb_build_object('token', v_m.token_plain, 'name', v_m.name, 'created', false);
  end if;
  if coalesce(p_new_token_hash,'') !~ '^[0-9a-f]{64}$' or p_new_token_plain is null
     or public.trip__hash(p_new_token_plain) <> p_new_token_hash then
    raise exception 'invalid token';
  end if;
  update public.trip_members
     set token_hash = p_new_token_hash, token_plain = p_new_token_plain, active = true
   where id = p_member_id;
  perform public.trip__history(v_m.trip_id, null, null, 'fix_member_link',
    jsonb_build_object('member_id', p_member_id));
  return jsonb_build_object('token', p_new_token_plain, 'name', v_m.name, 'created', true);
end $$;

drop function if exists public.trip_get_trip(text,uuid);
create or replace function public.trip_get_trip(p_token text, p_trip_id uuid,
  p_as_member_id uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_auth jsonb;
begin
  v_auth := public.trip__require_trip_as(p_token, p_trip_id, p_as_member_id);
  return jsonb_build_object(
    'me', v_auth,
    'trip', (select to_jsonb(t) from public.trips t where t.id = p_trip_id),
    'members', coalesce((select jsonb_agg(jsonb_build_object(
        'id',m.id,'name',m.name,'active',m.active,'sort',m.sort,'is_admin',m.is_admin,'pay_info',m.pay_info) order by m.sort, m.created_at)
      from public.trip_members m where m.trip_id = p_trip_id), '[]'::jsonb),
    'stops', coalesce((select jsonb_agg(to_jsonb(s) order by s.date, s.time nulls last, s.created_at)
      from public.trip_stops s where s.trip_id = p_trip_id), '[]'::jsonb),
    'expenses', coalesce((select jsonb_agg(to_jsonb(e) order by e.date, e.time nulls last, e.created_at)
      from public.trip_expenses e where e.trip_id = p_trip_id and not e.deleted), '[]'::jsonb),
    'participants', coalesce((select jsonb_agg(to_jsonb(p))
      from public.trip_participants p join public.trip_expenses e on e.id = p.expense_id
      where e.trip_id = p_trip_id and not e.deleted), '[]'::jsonb),
    'receipts', coalesce((select jsonb_agg(jsonb_build_object(
        'id',r.id,'expense_id',r.expense_id,'mime',r.mime,'width',r.width,'height',r.height,
        'size_bytes',r.size_bytes,'uploaded_by',r.uploaded_by,'created_at',r.created_at)
        order by r.created_at)
      from public.trip_receipts r join public.trip_expenses e on e.id = r.expense_id
      where e.trip_id = p_trip_id and not e.deleted), '[]'::jsonb),
    'history', coalesce((select jsonb_agg(to_jsonb(h) order by h.created_at desc)
      from (select * from public.trip_history where trip_id = p_trip_id
            order by created_at desc limit 300) h), '[]'::jsonb)
  );
end $$;

-- Shared validation + write for create/update expense. Internal only.
create or replace function public.trip__write_expense(p_auth jsonb, p_trip_id uuid,
  p_expense_id uuid, p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_actor uuid := nullif(p_auth->>'member_id','')::uuid;
  v_old record; v_id uuid; v_stop uuid; v_parts uuid[]; v_part uuid;
  v_title text := trim(coalesce(p->>'title',''));
  v_category text := coalesce(p->>'category','其他');
  v_mode text := coalesce(p->>'mode','individual');
  v_total int := public.trip__int(p,'total');
  v_shared int := public.trip__int(p,'shared_amount');
  v_payer uuid := nullif(p->>'payer_id','')::uuid;
  v_remainder uuid := nullif(p->>'remainder_member_id','')::uuid;
  v_no_receipt boolean := coalesce((p->>'no_receipt')::boolean, false);
  v_note text := coalesce(p->>'note','');
  v_date date := nullif(p->>'date','')::date;
  v_time time := nullif(p->>'time','')::time;
  v_my_amount int := public.trip__int(p,'my_amount');
  v_my_extra int := public.trip__int(p,'my_extra');
  v_mode_changed boolean := false;
  v_old_total int := null; v_old_mode text := null;
begin
  if p_expense_id is not null then
    select * into v_old from public.trip_expenses where id = p_expense_id and trip_id = p_trip_id and not deleted;
    if not found then raise exception 'expense not found'; end if;
    if p_auth->>'role' <> 'admin' and v_old.creator_id is distinct from v_actor then
      raise exception 'only creator or admin can edit';
    end if;
    v_mode_changed := v_old.mode <> v_mode;
    v_old_total := v_old.total; v_old_mode := v_old.mode;
  end if;
  if char_length(v_title) not between 1 and 80 then raise exception 'invalid title'; end if;
  if v_category not in ('餐飲','交通','住宿','門票','購物','其他') then raise exception 'invalid category'; end if;
  if v_mode not in ('equal','individual','mixed') then raise exception 'invalid mode'; end if;
  if v_total is null or v_total not between 0 and 10000000 then raise exception 'invalid total'; end if;
  if v_date is null then raise exception 'date required'; end if;
  if char_length(v_note) > 500 then raise exception 'note too long'; end if;
  if v_no_receipt and char_length(trim(v_note)) = 0 then raise exception 'no-receipt note required'; end if;
  if v_mode = 'mixed' and (v_shared is null or v_shared not between 0 and v_total) then
    raise exception 'invalid shared_amount';
  end if;
  if v_mode = 'equal' then v_shared := v_total; end if;
  if v_mode = 'individual' then v_shared := null; end if;
  if v_my_amount is not null and v_my_amount not between 0 and 10000000 then raise exception 'invalid my_amount'; end if;
  if v_my_extra is not null and v_my_extra not between 0 and 10000000 then raise exception 'invalid my_extra'; end if;
  if v_payer is null or not exists (select 1 from public.trip_members
      where id = v_payer and trip_id = p_trip_id) then raise exception 'invalid payer'; end if;

  select array_agg(x::uuid order by ord) into v_parts from (
    select distinct on (x) x, ord
      from jsonb_array_elements_text(coalesce(p->'participant_ids','[]'::jsonb))
        with ordinality as t(x, ord)
     order by x, ord) d;
  if v_parts is null or array_length(v_parts,1) = 0 then raise exception 'no participants'; end if;
  foreach v_part in array v_parts loop
    if not exists (select 1 from public.trip_members where id = v_part and trip_id = p_trip_id) then
      raise exception 'participant not in trip';
    end if;
  end loop;
  if v_remainder is not null and not (v_remainder = any(v_parts)) then
    raise exception 'remainder member must be a participant';
  end if;
  if v_remainder is null then
    v_remainder := case when v_payer = any(v_parts) then v_payer else v_parts[1] end;
  end if;

  -- stop: existing id, or inline create by name, or none
  v_stop := nullif(p->>'stop_id','')::uuid;
  if v_stop is not null and not exists (select 1 from public.trip_stops
      where id = v_stop and trip_id = p_trip_id) then raise exception 'invalid stop'; end if;
  if v_stop is null and char_length(trim(coalesce(p->>'stop_name',''))) > 0 then
    if char_length(trim(p->>'stop_name')) > 80 then raise exception 'stop name too long'; end if;
    select id into v_stop from public.trip_stops
     where trip_id = p_trip_id and date = v_date and name = trim(p->>'stop_name')
     order by created_at limit 1;
    if v_stop is null then
      insert into public.trip_stops (trip_id, date, time, name)
      values (p_trip_id, v_date, v_time, trim(p->>'stop_name')) returning id into v_stop;
    end if;
  end if;

  if p_expense_id is null then
    insert into public.trip_expenses (trip_id, stop_id, date, time, title, category, total,
      payer_id, creator_id, mode, shared_amount, remainder_member_id, no_receipt, note)
    values (p_trip_id, v_stop, v_date, v_time, v_title, v_category, v_total,
      v_payer, v_actor, v_mode, v_shared, v_remainder, v_no_receipt, v_note)
    returning id into v_id;
  else
    v_id := p_expense_id;
    update public.trip_expenses set stop_id = v_stop, date = v_date, time = v_time,
      title = v_title, category = v_category, total = v_total, payer_id = v_payer,
      mode = v_mode, shared_amount = v_shared, remainder_member_id = v_remainder,
      no_receipt = v_no_receipt, note = v_note, updated_at = now()
    where id = v_id;
  end if;

  -- participants: drop removed, add new (null = 待填), keep retained rows
  delete from public.trip_participants
   where expense_id = v_id and not (member_id = any(v_parts));
  insert into public.trip_participants (expense_id, member_id)
  select v_id, unnest(v_parts) on conflict (expense_id, member_id) do nothing;

  if v_mode_changed and v_mode <> 'equal' then
    update public.trip_participants set amount = null, extra_amount = null, filled_at = null
     where expense_id = v_id;
  end if;
  if v_mode = 'equal' then
    update public.trip_participants set extra_amount = null where expense_id = v_id;
  end if;
  perform public.trip__apply_equal(v_id);

  -- only the actor's own amount/extra may be set here
  if v_actor is not null and v_actor = any(v_parts) then
    if v_mode = 'individual' and v_my_amount is not null then
      update public.trip_participants set amount = v_my_amount, filled_at = now(), updated_by = v_actor
       where expense_id = v_id and member_id = v_actor;
    end if;
    if v_mode = 'mixed' and v_my_extra is not null then
      update public.trip_participants set extra_amount = v_my_extra, filled_at = now(), updated_by = v_actor
       where expense_id = v_id and member_id = v_actor;
    end if;
  end if;

  perform public.trip__history(p_trip_id, v_id,
    coalesce(nullif(p_auth->>'actor_member_id','')::uuid, v_actor),
    case when p_expense_id is null then 'create_expense' else 'update_expense' end,
    jsonb_build_object('title', v_title, 'total', v_total, 'mode', v_mode,
      'payer_id', v_payer, 'old_total', v_old_total, 'old_mode', v_old_mode,
      'on_behalf_of', case when coalesce((p_auth->>'on_behalf')::boolean,false)
                           then v_actor else null end));
  return v_id;
end $$;
revoke all on function public.trip__write_expense(jsonb,uuid,uuid,jsonb) from public, anon, authenticated;

drop function if exists public.trip_create_expense(text,uuid,jsonb);
create or replace function public.trip_create_expense(p_token text, p_trip_id uuid, p_payload jsonb,
  p_as_member_id uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_auth jsonb; v_id uuid;
begin
  v_auth := public.trip__require_trip_as(p_token, p_trip_id, p_as_member_id);
  perform public.trip__check_unlocked(p_trip_id);
  v_id := public.trip__write_expense(v_auth, p_trip_id, null, p_payload);
  return jsonb_build_object('id', v_id);
end $$;

drop function if exists public.trip_update_expense(text,uuid,jsonb);
create or replace function public.trip_update_expense(p_token text, p_expense_id uuid, p_payload jsonb,
  p_as_member_id uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_auth jsonb; v_trip uuid;
begin
  select trip_id into v_trip from public.trip_expenses where id = p_expense_id and not deleted;
  if not found then raise exception 'expense not found'; end if;
  v_auth := public.trip__require_trip_as(p_token, v_trip, p_as_member_id);
  perform public.trip__check_unlocked(v_trip);
  perform public.trip__write_expense(v_auth, v_trip, p_expense_id, p_payload);
  return jsonb_build_object('ok', true);
end $$;

drop function if exists public.trip_delete_expense(text,uuid);
create or replace function public.trip_delete_expense(p_token text, p_expense_id uuid,
  p_as_member_id uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_auth jsonb; v_e record;
begin
  select * into v_e from public.trip_expenses where id = p_expense_id and not deleted;
  if not found then raise exception 'expense not found'; end if;
  v_auth := public.trip__require_trip_as(p_token, v_e.trip_id, p_as_member_id);
  perform public.trip__check_unlocked(v_e.trip_id);
  if v_auth->>'role' <> 'admin'
     and v_e.creator_id is distinct from nullif(v_auth->>'member_id','')::uuid then
    raise exception 'only creator or admin can delete';
  end if;
  update public.trip_expenses set deleted = true, updated_at = now() where id = p_expense_id;
  perform public.trip__history(v_e.trip_id, p_expense_id,
    coalesce(nullif(v_auth->>'actor_member_id','')::uuid,
             nullif(v_auth->>'member_id','')::uuid), 'delete_expense',
    jsonb_build_object('title', v_e.title, 'total', v_e.total,
      'on_behalf_of', case when coalesce((v_auth->>'on_behalf')::boolean,false)
                           then nullif(v_auth->>'member_id','')::uuid else null end));
  return jsonb_build_object('ok', true);
end $$;

drop function if exists public.trip_update_my_amount(text,uuid,int);
create or replace function public.trip_update_my_amount(p_token text, p_expense_id uuid, p_value int,
  p_as_member_id uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_auth jsonb; v_e record; v_me uuid; v_old int;
begin
  select * into v_e from public.trip_expenses where id = p_expense_id and not deleted;
  if not found then raise exception 'expense not found'; end if;
  -- member fills own amount; admin fills his own, or previewed member's (on_behalf)
  v_auth := public.trip__require_trip_as(p_token, v_e.trip_id, p_as_member_id);
  v_me := nullif(v_auth->>'member_id','')::uuid;
  if v_me is null then raise exception 'member only'; end if;
  perform public.trip__check_unlocked(v_e.trip_id);
  if p_value is null or p_value not between 0 and 10000000 then raise exception 'invalid amount'; end if;
  if v_e.mode = 'equal' then raise exception 'equal mode has no manual amount'; end if;
  if p_value > (case when v_e.mode = 'mixed'
                    then greatest(v_e.total - coalesce(v_e.shared_amount,0), 0)
                    else v_e.total end) then
    raise exception 'amount exceeds total';
  end if;
  if v_e.mode = 'individual' then
    select amount into v_old from public.trip_participants
     where expense_id = p_expense_id and member_id = v_me;
    if not found then raise exception 'not a participant'; end if;
    update public.trip_participants set amount = p_value, filled_at = now(), updated_by = v_me
     where expense_id = p_expense_id and member_id = v_me;
  else
    select extra_amount into v_old from public.trip_participants
     where expense_id = p_expense_id and member_id = v_me;
    if not found then raise exception 'not a participant'; end if;
    update public.trip_participants set extra_amount = p_value, filled_at = now(), updated_by = v_me
     where expense_id = p_expense_id and member_id = v_me;
  end if;
  perform public.trip__history(v_e.trip_id, p_expense_id,
    coalesce(nullif(v_auth->>'actor_member_id','')::uuid, v_me), 'update_my_amount',
    jsonb_build_object('member_id', v_me, 'mode', v_e.mode, 'old', v_old, 'new', p_value,
      'on_behalf_of', case when coalesce((v_auth->>'on_behalf')::boolean,false)
                           then v_me else null end));
  return jsonb_build_object('ok', true);
end $$;

-- v1.43 payer (or admin) fills everyone's amount at once. p_amounts maps
-- member_id -> amount (individual) or extra (mixed); omitted/null = leave as is.
-- In admin preview (p_as_member_id) permission is the previewed member's:
-- only if that member is the payer. History per changed member.
create or replace function public.trip_set_amounts(p_token text, p_expense_id uuid,
  p_amounts jsonb, p_as_member_id uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_auth jsonb; v_e record; v_me uuid; v_actor uuid; v_key text; v_val int;
        v_old int; v_max int; v_changed int := 0;
begin
  select * into v_e from public.trip_expenses where id = p_expense_id and not deleted;
  if not found then raise exception 'expense not found'; end if;
  v_auth := public.trip__require_trip_as(p_token, v_e.trip_id, p_as_member_id);
  v_me := nullif(v_auth->>'member_id','')::uuid;
  v_actor := coalesce(nullif(v_auth->>'actor_member_id','')::uuid, v_me);
  if v_auth->>'role' <> 'admin' and v_me is distinct from v_e.payer_id then
    raise exception 'only payer or admin can set amounts';
  end if;
  perform public.trip__check_unlocked(v_e.trip_id);
  if v_e.mode = 'equal' then raise exception 'equal mode has no manual amount'; end if;
  if p_amounts is null or jsonb_typeof(p_amounts) <> 'object' then
    raise exception 'invalid amounts';
  end if;
  v_max := case when v_e.mode = 'mixed'
                then greatest(v_e.total - coalesce(v_e.shared_amount,0), 0)
                else v_e.total end;
  for v_key in select jsonb_object_keys(p_amounts) loop
    if p_amounts->v_key = 'null'::jsonb then continue; end if;
    if (p_amounts->>v_key) !~ '^[0-9]+$' then raise exception 'invalid amount'; end if;
    v_val := (p_amounts->>v_key)::int;
    if v_val > v_max then raise exception 'amount exceeds total'; end if;
    if v_e.mode = 'individual' then
      select amount into v_old from public.trip_participants
       where expense_id = p_expense_id and member_id = v_key::uuid;
    else
      select extra_amount into v_old from public.trip_participants
       where expense_id = p_expense_id and member_id = v_key::uuid;
    end if;
    if not found then raise exception 'not a participant'; end if;
    if v_old is not distinct from v_val then continue; end if;
    if v_e.mode = 'individual' then
      update public.trip_participants set amount = v_val, filled_at = now(), updated_by = v_actor
       where expense_id = p_expense_id and member_id = v_key::uuid;
    else
      update public.trip_participants set extra_amount = v_val, filled_at = now(), updated_by = v_actor
       where expense_id = p_expense_id and member_id = v_key::uuid;
    end if;
    v_changed := v_changed + 1;
    perform public.trip__history(v_e.trip_id, p_expense_id, v_actor, 'set_amounts',
      jsonb_build_object('member_id', v_key::uuid, 'mode', v_e.mode,
        'old', v_old, 'new', v_val,
        'on_behalf_of', case when coalesce((v_auth->>'on_behalf')::boolean,false)
                             then v_me else null end));
  end loop;
  return jsonb_build_object('ok', true, 'changed', v_changed);
end $$;

drop function if exists public.trip_add_receipt(text,uuid,jsonb);
create or replace function public.trip_add_receipt(p_token text, p_expense_id uuid, p_payload jsonb,
  p_as_member_id uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_auth jsonb; v_e record; v_id uuid; v_data text := coalesce(p_payload->>'data_base64','');
begin
  select * into v_e from public.trip_expenses where id = p_expense_id and not deleted;
  if not found then raise exception 'expense not found'; end if;
  v_auth := public.trip__require_trip_as(p_token, v_e.trip_id, p_as_member_id);
  perform public.trip__check_unlocked(v_e.trip_id);
  if coalesce(p_payload->>'mime','') not in ('image/jpeg','image/png','image/webp') then
    raise exception 'invalid mime';
  end if;
  if char_length(v_data) not between 100 and 1200000 or v_data !~ '^[A-Za-z0-9+/=]+$' then
    raise exception 'invalid image data';
  end if;
  if (select count(*) from public.trip_receipts where expense_id = p_expense_id) >= 6 then
    raise exception 'receipt limit 6';
  end if;
  insert into public.trip_receipts (expense_id, mime, data_base64, width, height, size_bytes, uploaded_by)
  values (p_expense_id, p_payload->>'mime', v_data,
    public.trip__int(p_payload,'width'), public.trip__int(p_payload,'height'),
    public.trip__int(p_payload,'size_bytes'), nullif(v_auth->>'member_id','')::uuid)
  returning id into v_id;
  perform public.trip__history(v_e.trip_id, p_expense_id,
    coalesce(nullif(v_auth->>'actor_member_id','')::uuid,
             nullif(v_auth->>'member_id','')::uuid), 'add_receipt',
    jsonb_build_object('receipt_id', v_id,
      'on_behalf_of', case when coalesce((v_auth->>'on_behalf')::boolean,false)
                           then nullif(v_auth->>'member_id','')::uuid else null end));
  return jsonb_build_object('id', v_id);
end $$;


drop function if exists public.trip_set_nav_place(text,uuid,text);
create or replace function public.trip_set_nav_place(p_token text, p_expense_id uuid, p_place text,
  p_as_member_id uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_e record;
begin
  select * into v_e from public.trip_expenses where id = p_expense_id and not deleted;
  if not found then raise exception 'expense not found'; end if;
  perform public.trip__require_trip_as(p_token, v_e.trip_id, p_as_member_id);
  if p_place is not null and char_length(trim(p_place)) > 500 then
    raise exception 'invalid place';
  end if;
  update public.trip_expenses set nav_place = nullif(trim(coalesce(p_place,'')),'') where id = p_expense_id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.trip_get_receipt(p_token text, p_receipt_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_r record;
begin
  select r.*, e.trip_id into v_r from public.trip_receipts r
    join public.trip_expenses e on e.id = r.expense_id
   where r.id = p_receipt_id and not e.deleted;
  if not found then raise exception 'receipt not found'; end if;
  perform public.trip__require_trip(p_token, v_r.trip_id);
  return jsonb_build_object('id', v_r.id, 'mime', v_r.mime, 'data_base64', v_r.data_base64,
    'width', v_r.width, 'height', v_r.height);
end $$;

drop function if exists public.trip_delete_receipt(text,uuid);
create or replace function public.trip_delete_receipt(p_token text, p_receipt_id uuid,
  p_as_member_id uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_auth jsonb; v_r record;
begin
  select r.*, e.trip_id into v_r from public.trip_receipts r
    join public.trip_expenses e on e.id = r.expense_id where r.id = p_receipt_id;
  if not found then raise exception 'receipt not found'; end if;
  v_auth := public.trip__require_trip_as(p_token, v_r.trip_id, p_as_member_id);
  perform public.trip__check_unlocked(v_r.trip_id);
  if v_auth->>'role' <> 'admin'
     and v_r.uploaded_by is distinct from nullif(v_auth->>'member_id','')::uuid then
    raise exception 'only uploader or admin can delete receipt';
  end if;
  delete from public.trip_receipts where id = p_receipt_id;
  perform public.trip__history(v_r.trip_id, v_r.expense_id,
    coalesce(nullif(v_auth->>'actor_member_id','')::uuid,
             nullif(v_auth->>'member_id','')::uuid), 'delete_receipt',
    jsonb_build_object('receipt_id', p_receipt_id,
      'on_behalf_of', case when coalesce((v_auth->>'on_behalf')::boolean,false)
                           then nullif(v_auth->>'member_id','')::uuid else null end));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.trip_resolve_difference(p_token text, p_expense_id uuid,
  p_member_id uuid, p_note text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_e record; v_sum int; v_diff int; v_p record; v_new_amount int; v_new_extra int;
begin
  perform public.trip__require_admin(p_token);
  if char_length(trim(coalesce(p_note,''))) not between 1 and 500 then raise exception 'note required'; end if;
  select * into v_e from public.trip_expenses where id = p_expense_id and not deleted;
  if not found then raise exception 'expense not found'; end if;
  perform public.trip__check_unlocked(v_e.trip_id);
  select * into v_p from public.trip_participants
   where expense_id = p_expense_id and member_id = p_member_id;
  if not found then raise exception 'target not a participant'; end if;
  if exists (select 1 from public.trip_participants where expense_id = p_expense_id and (
      (v_e.mode = 'individual' and amount is null) or
      (v_e.mode = 'mixed' and extra_amount is null) or
      (v_e.mode = 'equal' and amount is null))) then
    raise exception 'not all participants filled';
  end if;
  select coalesce(sum(coalesce(amount,0) + coalesce(extra_amount,0)),0) into v_sum
    from public.trip_participants where expense_id = p_expense_id;
  v_diff := v_e.total - v_sum;
  if v_diff = 0 then raise exception 'no difference'; end if;
  v_new_amount := coalesce(v_p.amount,0);
  v_new_extra := v_p.extra_amount;
  if v_e.mode = 'mixed' then
    if v_diff > 0 then
      v_new_extra := coalesce(v_p.extra_amount,0) + v_diff;
    else
      -- reduce extra first, then shared amount; never below 0
      if coalesce(v_p.extra_amount,0) + v_diff >= 0 then
        v_new_extra := coalesce(v_p.extra_amount,0) + v_diff;
      else
        v_new_amount := v_new_amount + (coalesce(v_p.extra_amount,0) + v_diff);
        v_new_extra := 0;
      end if;
    end if;
  else
    v_new_amount := v_new_amount + v_diff;
  end if;
  if v_new_amount < 0 or coalesce(v_new_extra,0) < 0 then
    raise exception 'cannot resolve without going below 0';
  end if;
  update public.trip_participants
     set amount = v_new_amount, extra_amount = v_new_extra, filled_at = now(), updated_by = null
   where expense_id = p_expense_id and member_id = p_member_id;
  update public.trip_expenses set note = case when note = '' then trim(p_note)
    else note || E'\n[差額處理] ' || trim(p_note) end, updated_at = now()
   where id = p_expense_id;
  perform public.trip__history(v_e.trip_id, p_expense_id, null, 'resolve_difference',
    jsonb_build_object('member_id', p_member_id, 'diff', v_diff, 'note', trim(p_note),
      'old_amount', v_p.amount, 'new_amount', v_new_amount,
      'old_extra', v_p.extra_amount, 'new_extra', v_new_extra));
  return jsonb_build_object('ok', true, 'diff', v_diff);
end $$;

-- grants: EXECUTE only on public RPCs
drop function if exists public.trip_update_my_pay_info(text,uuid,text);
create or replace function public.trip_update_my_pay_info(p_token text, p_trip_id uuid, p_pay_info text,
  p_as_member_id uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_auth jsonb; v_me uuid;
begin
  v_auth := public.trip__require_trip_as(p_token, p_trip_id, p_as_member_id);
  v_me := nullif(v_auth->>'member_id','')::uuid;
  if v_me is null then raise exception 'not a member'; end if;
  if length(coalesce(p_pay_info,'')) > 200 then raise exception 'pay info too long'; end if;
  update public.trip_members set pay_info = nullif(trim(coalesce(p_pay_info,'')),'')
   where id = v_me and trip_id = p_trip_id;
  return jsonb_build_object('ok', true);
end $$;

-- v1.47 LIFF binding: member opens LIFF with own link once, LINE id bound;
-- afterwards opening the LIFF link in the group logs them in automatically.
create or replace function public.trip_line_bind(p_token text, p_line_user_id text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_auth jsonb; v_plain text;
begin
  if coalesce(p_line_user_id,'') !~ '^U[0-9a-f]{32}$' then raise exception 'invalid line id'; end if;
  v_auth := public.trip__auth(p_token);
  if v_auth->>'role' = 'admin' then
    select token_plain into v_plain from public.trip_members
     where is_admin and active and token_plain is not null limit 1;
    if v_plain is null then
      v_plain := 'adm' || encode(gen_random_bytes(24), 'hex');
    end if;
    update public.trip_members
       set line_user_id = p_line_user_id, token_plain = v_plain,
           token_hash = public.trip__hash(v_plain)
     where is_admin and active;
  else
    update public.trip_members set line_user_id = p_line_user_id
     where id = (v_auth->>'member_id')::uuid;
    insert into public.trip_line_bindings (line_user_id, member_name)
    values (p_line_user_id, v_auth->>'member_name')
    on conflict (line_user_id) do update set member_name = excluded.member_name;
    update public.trip_members set line_user_id = p_line_user_id
     where name = v_auth->>'member_name' and not is_admin and active;
  end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.trip_line_login(p_line_user_id text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_m record; v_plain text; v_out jsonb := '[]'::jsonb;
begin
  if coalesce(p_line_user_id,'') !~ '^U[0-9a-f]{32}$' then raise exception 'invalid line id'; end if;
  select m.id, m.token_plain into v_m from public.trip_members m
   where m.line_user_id = p_line_user_id and m.active and m.is_admin limit 1;
  if found then
    v_plain := v_m.token_plain;
    if v_plain is null then
      v_plain := 'adm' || encode(gen_random_bytes(24), 'hex');
      update public.trip_members set token_plain = v_plain,
        token_hash = public.trip__hash(v_plain)
       where line_user_id = p_line_user_id and is_admin and active;
    end if;
    return jsonb_build_object('ok', true, 'token', v_plain);
  end if;
  for v_m in
    select m.id, m.token_plain, tr.name as trip_name
      from public.trip_members m join public.trips tr on tr.id = m.trip_id
     where m.line_user_id = p_line_user_id and m.active and not m.is_admin
       and not tr.archived
     order by tr.start_date desc nulls last, tr.created_at desc
  loop
    v_plain := v_m.token_plain;
    if v_plain is null then
      v_plain := 'mem' || encode(gen_random_bytes(24), 'hex');
      update public.trip_members set token_plain = v_plain,
        token_hash = public.trip__hash(v_plain) where id = v_m.id;
    end if;
    v_out := v_out || jsonb_build_object('token', v_plain, 'trip_name', v_m.trip_name);
  end loop;
  if jsonb_array_length(v_out) = 0 then return jsonb_build_object('ok', false); end if;
  if jsonb_array_length(v_out) = 1 then
    return jsonb_build_object('ok', true, 'token', v_out->0->>'token');
  end if;
  return jsonb_build_object('ok', true, 'trips', v_out);
end $$;

revoke all on function
  public.trip_line_bind(text,text), public.trip_line_login(text),
  public.trip_whoami(text), public.trip_admin_list_trips(text),
  public.trip_admin_create_trip(text,text,date,date),
  public.trip_admin_update_trip(text,uuid,jsonb),
  public.trip_admin_delete_trip(text,uuid),
  public.trip_admin_add_member(text,uuid,text,text,text),
  public.trip_admin_add_self(text,uuid,text,uuid),
  public.trip_admin_regenerate_member(text,uuid,text,text),
  public.trip_admin_deactivate_member(text,uuid),
  public.trip_admin_get_member_link(text,uuid,text,text),
  public.trip_get_trip(text,uuid,uuid),
  public.trip_create_expense(text,uuid,jsonb,uuid),
  public.trip_update_expense(text,uuid,jsonb,uuid),
  public.trip_delete_expense(text,uuid,uuid),
  public.trip_update_my_amount(text,uuid,int,uuid),
  public.trip_set_amounts(text,uuid,jsonb,uuid),
  public.trip_add_receipt(text,uuid,jsonb,uuid),
  public.trip_get_receipt(text,uuid),
  public.trip_delete_receipt(text,uuid,uuid),
  public.trip_resolve_difference(text,uuid,uuid,text),
  public.trip_update_my_pay_info(text,uuid,text,uuid),
  public.trip_set_nav_place(text,uuid,text,uuid)
  from public;
grant execute on function
  public.trip_line_bind(text,text), public.trip_line_login(text),
  public.trip_whoami(text), public.trip_admin_list_trips(text),
  public.trip_admin_create_trip(text,text,date,date),
  public.trip_admin_update_trip(text,uuid,jsonb),
  public.trip_admin_delete_trip(text,uuid),
  public.trip_admin_add_member(text,uuid,text,text,text),
  public.trip_admin_add_self(text,uuid,text,uuid),
  public.trip_admin_regenerate_member(text,uuid,text,text),
  public.trip_admin_deactivate_member(text,uuid),
  public.trip_admin_get_member_link(text,uuid,text,text),
  public.trip_get_trip(text,uuid,uuid),
  public.trip_create_expense(text,uuid,jsonb,uuid),
  public.trip_update_expense(text,uuid,jsonb,uuid),
  public.trip_delete_expense(text,uuid,uuid),
  public.trip_update_my_amount(text,uuid,int,uuid),
  public.trip_set_amounts(text,uuid,jsonb,uuid),
  public.trip_add_receipt(text,uuid,jsonb,uuid),
  public.trip_get_receipt(text,uuid),
  public.trip_delete_receipt(text,uuid,uuid),
  public.trip_resolve_difference(text,uuid,uuid,text),
  public.trip_update_my_pay_info(text,uuid,text,uuid),
  public.trip_set_nav_place(text,uuid,text,uuid)
  to anon, authenticated;
