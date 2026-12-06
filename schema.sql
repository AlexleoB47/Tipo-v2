-- =====================================================================
-- Tipo - POS, inventory, receivables/payables for many shops
-- Supabase / Postgres schema. IDEMPOTENT: safe to run again and again.
-- Run the whole file in Supabase SQL Editor.
-- =====================================================================

-- ---------- 0. Schema grants (prevents "permission denied for schema public")
grant usage on schema public to postgres, anon, authenticated, service_role;
grant create on schema public to postgres;

-- ---------- 1. Tables -------------------------------------------------
create table if not exists stores (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  address     text not null default '',
  phone       text not null default '',
  email       text not null default '',
  bank        text not null default '',
  qris        text not null default '',          -- QRIS image (data URL) or text
  tax_id      text not null default '',
  vat_pct     numeric not null default 0,         -- default VAT % used by POS
  currency    text not null default 'Rp',
  date_fmt    text not null default 'DD/MM/YYYY',
  tz          text not null default 'Asia/Jakarta',
  settings    jsonb not null default '{}',        -- printer, footer, allow_negative, terms_days ...
  seq         jsonb not null default '{}',        -- document number counters
  owner_id    uuid,
  created_at  timestamptz not null default now()
);

create table if not exists members (
  store_id   uuid not null references stores(id) on delete cascade,
  user_id    uuid not null,
  email      text,
  name       text,
  role       text not null default 'staff' check (role in ('owner','staff')),
  perms      jsonb not null default '[]',
  pin_hash   text,
  active     boolean not null default true,
  created_at timestamptz not null default now(),
  primary key (store_id, user_id)
);
create index if not exists members_user_idx on members(user_id);

create table if not exists invites (
  code       text primary key,
  store_id   uuid not null references stores(id) on delete cascade,
  role       text not null default 'staff' check (role in ('owner','staff')),
  perms      jsonb not null default '[]',
  created_by uuid,
  created_at timestamptz not null default now(),
  expires_at timestamptz,
  used_by    uuid,
  used_at    timestamptz
);

create table if not exists invite_email (
  id         uuid primary key default gen_random_uuid(),
  store_id   uuid not null references stores(id) on delete cascade,
  email      text not null,
  name       text,
  role       text not null default 'staff' check (role in ('owner','staff')),
  perms      jsonb not null default '[]',
  created_by uuid,
  created_at timestamptz not null default now(),
  claimed_by uuid,
  claimed_at timestamptz,
  unique (store_id, email)
);

create table if not exists items (
  id         uuid primary key default gen_random_uuid(),
  store_id   uuid not null references stores(id) on delete cascade,
  code       text not null,
  name       text not null,
  category   text not null default '',
  unit       text not null default 'PCS',
  units      jsonb not null default '[]',   -- [{"unit":"BOX","factor":12,"price":120000}]
  buy        numeric not null default 0,    -- cost per base unit
  sell       numeric not null default 0,    -- price per base unit
  stock      numeric not null default 0,    -- in base unit
  min_stock  numeric not null default 0,
  active     boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (store_id, code)
);

create table if not exists barcodes (
  id       uuid primary key default gen_random_uuid(),
  store_id uuid not null references stores(id) on delete cascade,
  item_id  uuid not null references items(id) on delete cascade,
  code     text not null,
  unit     text,
  unique (store_id, code)
);

create table if not exists stock_in (
  id         uuid primary key default gen_random_uuid(),
  store_id   uuid not null references stores(id) on delete cascade,
  at         timestamptz not null default now(),
  item_id    uuid not null,
  qty        numeric not null,               -- base units, positive
  cost       numeric not null default 0,     -- per base unit
  source     text not null default 'manual', -- manual|opening|purchase|return|stocktake|import
  ref_id     uuid,
  ref_no     text,
  note       text not null default '',
  by_name    text,
  client_ref text,
  unique (store_id, client_ref)
);
create index if not exists stock_in_idx on stock_in(store_id, at);

create table if not exists stock_out (
  id         uuid primary key default gen_random_uuid(),
  store_id   uuid not null references stores(id) on delete cascade,
  at         timestamptz not null default now(),
  item_id    uuid not null,
  qty        numeric not null,               -- base units, positive
  cost       numeric not null default 0,
  source     text not null default 'manual', -- manual|sale|purchase_return|stocktake
  ref_id     uuid,
  ref_no     text,
  note       text not null default '',
  by_name    text,
  client_ref text,
  unique (store_id, client_ref)
);
create index if not exists stock_out_idx on stock_out(store_id, at);

create table if not exists stocktake (
  id             uuid primary key default gen_random_uuid(),
  store_id       uuid not null references stores(id) on delete cascade,
  no             text not null,
  at             timestamptz not null default now(),
  lines          jsonb not null default '[]',
  variance_value numeric not null default 0,
  note           text not null default '',
  by_name        text
);

create table if not exists customers (
  id         uuid primary key default gen_random_uuid(),
  store_id   uuid not null references stores(id) on delete cascade,
  name       text not null,
  phone      text not null default '',
  address    text not null default '',
  note       text not null default '',
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists suppliers (
  id         uuid primary key default gen_random_uuid(),
  store_id   uuid not null references stores(id) on delete cascade,
  name       text not null,
  phone      text not null default '',
  address    text not null default '',
  note       text not null default '',
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists sales (
  id               uuid primary key default gen_random_uuid(),
  store_id         uuid not null references stores(id) on delete cascade,
  no               text not null,
  client_ref       text,
  at               timestamptz not null default now(),
  customer_id      uuid,
  customer_name    text not null default '',
  customer_phone   text not null default '',
  customer_address text not null default '',
  items            jsonb not null default '[]',
  subtotal         numeric not null default 0,
  discount         numeric not null default 0,
  vat_pct          numeric not null default 0,
  vat              numeric not null default 0,
  shipping         numeric not null default 0,
  total            numeric not null default 0,
  method           text not null default 'cash' check (method in ('cash','transfer','credit')),
  paid             numeric not null default 0,   -- = sum(payments.amount)
  returned         numeric not null default 0,   -- value of returns
  tendered         numeric not null default 0,
  due_date         date,
  status           text not null default 'paid', -- paid|partial|unpaid|returned
  note             text not null default '',
  cashier_id       uuid,
  cashier_name     text,
  shift_id         uuid,
  doc_id           uuid,
  created_at       timestamptz not null default now(),
  unique (store_id, no),
  unique (store_id, client_ref)
);
create index if not exists sales_idx on sales(store_id, at);

create table if not exists payments (
  id         uuid primary key default gen_random_uuid(),
  store_id   uuid not null references stores(id) on delete cascade,
  sale_id    uuid not null references sales(id) on delete cascade,
  at         timestamptz not null default now(),
  amount     numeric not null,                 -- negative = refund
  method     text not null default 'cash',
  kind       text not null default 'payment',  -- initial|payment|refund
  note       text not null default '',
  by_id      uuid,
  by_name    text,
  client_ref text,
  unique (store_id, client_ref)
);
create index if not exists payments_idx on payments(store_id, at);

create table if not exists purchases (
  id            uuid primary key default gen_random_uuid(),
  store_id      uuid not null references stores(id) on delete cascade,
  no            text not null,
  client_ref    text,
  at            timestamptz not null default now(),
  supplier_id   uuid,
  supplier_name text not null default '',
  supplier_inv  text not null default '',
  items         jsonb not null default '[]',
  subtotal      numeric not null default 0,
  discount      numeric not null default 0,
  vat_pct       numeric not null default 0,
  vat           numeric not null default 0,
  shipping      numeric not null default 0,
  total         numeric not null default 0,
  method        text not null default 'cash' check (method in ('cash','transfer','credit')),
  paid          numeric not null default 0,
  returned      numeric not null default 0,
  due_date      date,
  status        text not null default 'paid',
  note          text not null default '',
  by_id         uuid,
  by_name       text,
  doc_id        uuid,
  created_at    timestamptz not null default now(),
  unique (store_id, no),
  unique (store_id, client_ref)
);
create index if not exists purchases_idx on purchases(store_id, at);

create table if not exists purchase_payments (
  id          uuid primary key default gen_random_uuid(),
  store_id    uuid not null references stores(id) on delete cascade,
  purchase_id uuid not null references purchases(id) on delete cascade,
  at          timestamptz not null default now(),
  amount      numeric not null,
  method      text not null default 'cash',
  kind        text not null default 'payment',
  note        text not null default '',
  by_id       uuid,
  by_name     text,
  client_ref  text,
  unique (store_id, client_ref)
);

create table if not exists returns (
  id       uuid primary key default gen_random_uuid(),
  store_id uuid not null references stores(id) on delete cascade,
  kind     text not null check (kind in ('sale','purchase')),
  ref_id   uuid not null,
  ref_no   text,
  no       text not null,
  at       timestamptz not null default now(),
  items    jsonb not null default '[]',
  value    numeric not null default 0,   -- incl. VAT
  net      numeric not null default 0,   -- excl. VAT
  cost     numeric not null default 0,   -- cost of goods returned
  refund   numeric not null default 0,   -- money paid back
  refund_method text not null default 'cash',
  note     text not null default '',
  by_id    uuid,
  by_name  text,
  shift_id uuid
);

create table if not exists expenses (
  id         uuid primary key default gen_random_uuid(),
  store_id   uuid not null references stores(id) on delete cascade,
  at         timestamptz not null default now(),
  category   text not null default 'Other',
  amount     numeric not null default 0,
  method     text not null default 'cash',
  note       text not null default '',
  by_id      uuid,
  by_name    text,
  shift_id   uuid,
  client_ref text,
  unique (store_id, client_ref)
);

create table if not exists shifts (
  id            uuid primary key default gen_random_uuid(),
  store_id      uuid not null references stores(id) on delete cascade,
  user_id       uuid not null,
  user_name     text,
  opened_at     timestamptz not null default now(),
  opening_cash  numeric not null default 0,
  closed_at     timestamptz,
  closing_cash  numeric,
  expected_cash numeric,
  note          text not null default ''
);

create table if not exists documents (
  id            uuid primary key default gen_random_uuid(),
  store_id      uuid not null references stores(id) on delete cascade,
  kind          text not null check (kind in ('quotation','po')),
  no            text not null,
  at            timestamptz not null default now(),
  party_id      uuid,
  party_name    text not null default '',
  items         jsonb not null default '[]',
  subtotal      numeric not null default 0,
  discount      numeric not null default 0,
  vat_pct       numeric not null default 0,
  vat           numeric not null default 0,
  shipping      numeric not null default 0,
  total         numeric not null default 0,
  valid_until   date,
  status        text not null default 'open',  -- open|converted|cancelled
  converted_ref text,
  note          text not null default '',
  by_name       text
);

create table if not exists audit (
  id        bigint generated always as identity primary key,
  store_id  uuid not null references stores(id) on delete cascade,
  at        timestamptz not null default now(),
  user_id   uuid,
  user_name text,
  act       text not null,
  detail    jsonb not null default '{}'
);
create index if not exists audit_idx on audit(store_id, at);

-- ---------- 2. RLS: enabled everywhere, no policies = no direct access ----
do $$
declare t text;
begin
  foreach t in array array['stores','members','invites','invite_email','items','barcodes',
    'stock_in','stock_out','stocktake','customers','suppliers','sales','payments','purchases',
    'purchase_payments','returns','expenses','shifts','documents','audit'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('alter table public.%I force row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
  end loop;
end $$;
revoke all on all sequences in schema public from anon, authenticated;

-- ---------- 3. Internal helpers (not callable by clients) ----------------
create or replace function _tipo_n(p jsonb, k text, d numeric default 0)
returns numeric language sql immutable as $$
  select coalesce(nullif(trim(p->>k), '')::numeric, d)
$$;

create or replace function _tipo_member(sid uuid) returns members
language plpgsql security definer set search_path = public as $$
declare m members;
begin
  if auth.uid() is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  select * into m from members where store_id = sid and user_id = auth.uid() and active;
  if not found then raise exception 'You are not a member of this shop' using errcode = '42501'; end if;
  return m;
end $$;

create or replace function _tipo_can(m members, perm text) returns boolean
language sql immutable as $$ select m.role = 'owner' or coalesce(m.perms ? perm, false) $$;

create or replace function _tipo_need(m members, perm text) returns void
language plpgsql as $$
begin
  if perm = 'owner' and m.role <> 'owner' then
    raise exception 'Only the shop owner can do this' using errcode = '42501';
  end if;
  if not _tipo_can(m, perm) then
    raise exception 'You do not have permission: %', perm using errcode = '42501';
  end if;
end $$;

create or replace function _tipo_log(sid uuid, m members, act text, detail jsonb default '{}')
returns void language sql security definer set search_path = public as $$
  insert into audit(store_id, user_id, user_name, act, detail)
  values (sid, m.user_id, coalesce(m.name, m.email), act, coalesce(detail, '{}'));
$$;

create or replace function _tipo_next(sid uuid, prefix text) returns text
language plpgsql security definer set search_path = public as $$
declare tz text; ym text; k text; n int;
begin
  select s.tz into tz from stores s where s.id = sid;
  ym := to_char(now() at time zone coalesce(tz, 'Asia/Jakarta'), 'YYMM');
  k := prefix || ym;
  update stores set seq = jsonb_set(seq, array[k], to_jsonb(coalesce((seq->>k)::int, 0) + 1))
   where id = sid returning (seq->>k)::int into n;
  return prefix || '-' || ym || '-' || lpad(n::text, 4, '0');
end $$;

create or replace function _tipo_dec(sid uuid) returns int
language sql stable security definer set search_path = public as $$
  select coalesce((settings->>'decimals')::int, case when currency = 'Rp' then 0 else 2 end) from stores where id = sid
$$;

create or replace function _tipo_status(total numeric, paid numeric, returned numeric) returns text
language sql immutable as $$
  select case when returned >= total and total > 0 then 'returned'
              when total - returned - paid <= 0.005 then 'paid'
              when paid > 0 then 'partial' else 'unpaid' end
$$;

create or replace function _tipo_factor(it items, u text) returns numeric
language plpgsql immutable as $$
declare e jsonb;
begin
  if u is null or u = '' or upper(u) = upper(it.unit) then return 1; end if;
  for e in select * from jsonb_array_elements(coalesce(it.units, '[]')) loop
    if upper(e->>'unit') = upper(u) then return greatest(coalesce((e->>'factor')::numeric, 1), 0.000001); end if;
  end loop;
  raise exception 'Unit % is not defined for item %', u, it.name;
end $$;

-- move stock (delta in base units, + = in, - = out) and write the ledger
create or replace function _tipo_move(sid uuid, iid uuid, delta numeric, src text, ref uuid, refno text,
  cost numeric, note text, m members, cref text default null, at_ timestamptz default now())
returns void language plpgsql security definer set search_path = public as $$
declare it items; allow boolean;
begin
  if delta = 0 then return; end if;
  update items set stock = stock + delta, updated_at = now()
   where id = iid and store_id = sid returning * into it;
  if not found then raise exception 'Item not found'; end if;
  if delta < 0 and it.stock < 0 and src in ('sale','manual','purchase_return') then
    select coalesce((settings->>'allow_negative')::boolean, false) into allow from stores where id = sid;
    if not allow then
      raise exception 'Not enough stock for % (left: %)', it.name, it.stock - delta;
    end if;
  end if;
  if delta > 0 then
    insert into stock_in(store_id, at, item_id, qty, cost, source, ref_id, ref_no, note, by_name, client_ref)
    values (sid, at_, iid, delta, coalesce(cost, it.buy), src, ref, refno, coalesce(note, ''), coalesce(m.name, m.email), cref);
  else
    insert into stock_out(store_id, at, item_id, qty, cost, source, ref_id, ref_no, note, by_name, client_ref)
    values (sid, at_, iid, -delta, coalesce(cost, it.buy), src, ref, refno, coalesce(note, ''), coalesce(m.name, m.email), cref);
  end if;
end $$;

-- normalise cart lines: mode 'sell' or 'buy'
create or replace function _tipo_lines(sid uuid, lines jsonb, mode text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare l jsonb; it items; f numeric; q numeric; pr numeric; d numeric; st numeric;
        res jsonb := '[]'; sub numeric := 0; un text;
begin
  if lines is null or jsonb_typeof(lines) <> 'array' or jsonb_array_length(lines) = 0 then
    raise exception 'Add at least one item';
  end if;
  for l in select * from jsonb_array_elements(lines) loop
    select * into it from items where id = (l->>'item_id')::uuid and store_id = sid;
    if not found then raise exception 'Item not found'; end if;
    un := coalesce(nullif(l->>'unit', ''), it.unit);
    f := _tipo_factor(it, un);
    q := _tipo_n(l, 'qty');
    if q <= 0 then raise exception 'Quantity must be more than 0 (%)', it.name; end if;
    pr := _tipo_n(l, 'price', case when mode = 'buy' then it.buy * f else coalesce(
            (select nullif(e->>'price', '')::numeric from jsonb_array_elements(it.units) e where upper(e->>'unit') = upper(un) limit 1),
            it.sell * f) end);
    if pr < 0 then raise exception 'Price cannot be negative (%)', it.name; end if;
    d := _tipo_n(l, 'disc');
    st := round(q * pr - d, 2);
    res := res || jsonb_build_object('item_id', it.id, 'code', it.code, 'name', it.name, 'unit', un,
      'factor', f, 'qty', q, 'price', pr, 'disc', d, 'subtotal', st,
      'cost', case when mode = 'buy' then round(st / q, 4) else round(it.buy * f, 4) end,
      'ret', 0, 'note', coalesce(l->>'note', ''));
    sub := sub + st;
  end loop;
  return jsonb_build_object('lines', res, 'subtotal', sub);
end $$;

create or replace function _tipo_range(sid uuid, p jsonb, out f date, out t date, out tz text)
language plpgsql security definer set search_path = public as $$
begin
  select s.tz into tz from stores s where s.id = sid;
  f := coalesce(nullif(p->>'from', '')::date, (now() at time zone tz)::date - 30);
  t := coalesce(nullif(p->>'to', '')::date, (now() at time zone tz)::date);
end $$;

-- ---------- 4. Domain handlers ------------------------------------------

-- 4a. Shop, staff, members ---------------------------------------------------
create or replace function _tipo_admin(sid uuid, m members, act text, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s stores; r jsonb; v_code text; tm members; ie invite_email;
begin
  case act
  when 'boot' then
    select * into s from stores where id = sid;
    return jsonb_build_object(
      'store', to_jsonb(s) - 'seq',
      'me', jsonb_build_object('user_id', m.user_id, 'email', m.email, 'name', m.name, 'role', m.role,
              'perms', m.perms, 'has_pin', m.pin_hash is not null),
      'checklist', jsonb_build_object(
         'profile', coalesce(s.address, '') <> '' and coalesce(s.phone, '') <> '',
         'items', exists(select 1 from items where store_id = sid),
         'sale', exists(select 1 from sales where store_id = sid)),
      'shift', (select to_jsonb(x) from shifts x where store_id = sid and user_id = m.user_id and closed_at is null
                order by opened_at desc limit 1));

  when 'store.update' then
    perform _tipo_need(m, 'settings');
    update stores set
      name     = coalesce(nullif(trim(p->>'name'), ''), name),
      address  = coalesce(p->>'address', address),
      phone    = coalesce(p->>'phone', phone),
      email    = coalesce(p->>'email', email),
      bank     = coalesce(p->>'bank', bank),
      qris     = coalesce(p->>'qris', qris),
      tax_id   = coalesce(p->>'tax_id', tax_id),
      vat_pct  = coalesce(nullif(p->>'vat_pct', '')::numeric, vat_pct),
      currency = coalesce(nullif(p->>'currency', ''), currency),
      date_fmt = coalesce(nullif(p->>'date_fmt', ''), date_fmt),
      tz       = coalesce(nullif(p->>'tz', ''), tz),
      settings = case when p ? 'settings' then settings || (p->'settings') else settings end
    where id = sid returning * into s;
    perform _tipo_log(sid, m, 'store.update', p - 'qris');
    return to_jsonb(s) - 'seq';

  when 'members.list' then
    perform _tipo_need(m, 'owner');
    return jsonb_build_object(
      'members', coalesce((select jsonb_agg((to_jsonb(x) - 'pin_hash') || jsonb_build_object('has_pin', x.pin_hash is not null) order by x.role, x.name) from members x where store_id = sid), '[]'),
      'invites', coalesce((select jsonb_agg(to_jsonb(x) order by created_at desc) from invites x where store_id = sid and used_by is null), '[]'),
      'invite_email', coalesce((select jsonb_agg(to_jsonb(x) order by created_at desc) from invite_email x where store_id = sid), '[]'));

  when 'member.update' then
    perform _tipo_need(m, 'owner');
    select * into tm from members where store_id = sid and user_id = (p->>'user_id')::uuid;
    if not found then raise exception 'Member not found'; end if;
    if tm.role = 'owner' and (coalesce(p->>'role', 'owner') <> 'owner' or coalesce((p->>'active')::boolean, true) = false)
       and (select count(*) from members where store_id = sid and role = 'owner' and active) <= 1 then
      raise exception 'A shop needs at least one active owner';
    end if;
    update members set role = coalesce(p->>'role', role),
                       perms = coalesce(p->'perms', perms),
                       name = coalesce(nullif(p->>'name', ''), name),
                       active = coalesce((p->>'active')::boolean, active)
     where store_id = sid and user_id = tm.user_id;
    perform _tipo_log(sid, m, 'member.update', p);
    return jsonb_build_object('ok', true);

  when 'member.pin' then
    if coalesce(p->>'user_id', m.user_id::text) <> m.user_id::text then perform _tipo_need(m, 'owner'); end if;
    if coalesce(p->>'pin', '') !~ '^[0-9]{4,6}$' then raise exception 'PIN must be 4 to 6 digits'; end if;
    update members set pin_hash = encode(sha256(convert_to(user_id::text || ':' || (p->>'pin'), 'UTF8')), 'hex')
     where store_id = sid and user_id = coalesce((p->>'user_id')::uuid, m.user_id);
    perform _tipo_log(sid, m, 'member.pin', jsonb_build_object('user_id', coalesce(p->>'user_id', m.user_id::text)));
    return jsonb_build_object('ok', true);

  when 'pin.verify' then
    return jsonb_build_object('ok', m.pin_hash is not null and
      m.pin_hash = encode(sha256(convert_to(m.user_id::text || ':' || coalesce(p->>'pin', ''), 'UTF8')), 'hex'));

  when 'invite.create' then
    perform _tipo_need(m, 'owner');
    v_code := upper(substr(md5(random()::text || clock_timestamp()::text || sid::text), 1, 8));
    insert into invites(code, store_id, role, perms, created_by, expires_at)
    values (v_code, sid, coalesce(p->>'role', 'staff'), coalesce(p->'perms', '[]'), m.user_id,
            now() + make_interval(days => coalesce((p->>'days')::int, 7)));
    perform _tipo_log(sid, m, 'invite.create', jsonb_build_object('code', v_code, 'role', coalesce(p->>'role', 'staff')));
    return jsonb_build_object('code', v_code);

  when 'invite_email.create' then
    perform _tipo_need(m, 'owner');
    if coalesce(p->>'email', '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Invalid email address'; end if;
    insert into invite_email(store_id, email, name, role, perms, created_by)
    values (sid, lower(trim(p->>'email')), p->>'name', coalesce(p->>'role', 'staff'), coalesce(p->'perms', '[]'), m.user_id)
    on conflict (store_id, email) do update set role = excluded.role, perms = excluded.perms, name = excluded.name,
      claimed_by = null, claimed_at = null
    returning * into ie;
    perform _tipo_log(sid, m, 'invite_email.create', jsonb_build_object('email', ie.email, 'role', ie.role));
    return to_jsonb(ie);

  when 'invite.delete' then
    perform _tipo_need(m, 'owner');
    delete from invites where store_id = sid and code = p->>'code';
    delete from invite_email where store_id = sid and id::text = coalesce(p->>'id', '');
    perform _tipo_log(sid, m, 'invite.delete', p);
    return jsonb_build_object('ok', true);

  when 'audit.list' then
    perform _tipo_need(m, 'audit');
    select coalesce(jsonb_agg(to_jsonb(a) order by a.at desc), '[]') into r from (
      select * from audit where store_id = sid
        and (at at time zone (select tz from stores where id = sid))::date
            between (_tipo_range(sid, p)).f and (_tipo_range(sid, p)).t
      order by at desc limit 3000) a;
    return r;
  else
    return null;
  end case;
end $$;

-- 4b. Items, warehouse, master data -----------------------------------------
create or replace function _tipo_items(sid uuid, m members, act text, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare it items; r jsonb; l jsonb; b jsonb; n_new int := 0; n_upd int := 0; f numeric; q numeric;
        st stocktake; stl jsonb := '[]'; vv numeric := 0; cref text; i int := 0; c customers; sp suppliers;
        tbl text; rng record;
begin
  case act
  when 'items.list' then
    return coalesce((select jsonb_agg(to_jsonb(x) || jsonb_build_object('barcodes',
              coalesce((select jsonb_agg(jsonb_build_object('code', b2.code, 'unit', b2.unit)) from barcodes b2 where b2.item_id = x.id), '[]'))
              order by x.name)
       from items x where store_id = sid and (active or coalesce((p->>'all')::boolean, false))), '[]');

  when 'item.save' then
    perform _tipo_need(m, 'items');
    if coalesce(trim(p->>'code'), '') = '' or coalesce(trim(p->>'name'), '') = '' then
      raise exception 'Code and name are required';
    end if;
    if nullif(p->>'id', '') is not null then
      update items set code = trim(p->>'code'), name = trim(p->>'name'), category = coalesce(p->>'category', category),
        unit = upper(coalesce(nullif(trim(p->>'unit'), ''), unit)), units = coalesce(p->'units', units),
        buy = _tipo_n(p, 'buy', buy), sell = _tipo_n(p, 'sell', sell), min_stock = _tipo_n(p, 'min_stock', min_stock),
        active = coalesce((p->>'active')::boolean, active), updated_at = now()
       where id = (p->>'id')::uuid and store_id = sid returning * into it;
      if not found then raise exception 'Item not found'; end if;
    else
      if exists(select 1 from items where store_id = sid and code = trim(p->>'code')) then
        raise exception 'Item code % already exists', trim(p->>'code');
      end if;
      insert into items(store_id, code, name, category, unit, units, buy, sell, min_stock)
      values (sid, trim(p->>'code'), trim(p->>'name'), coalesce(p->>'category', ''),
              upper(coalesce(nullif(trim(p->>'unit'), ''), 'PCS')), coalesce(p->'units', '[]'),
              _tipo_n(p, 'buy'), _tipo_n(p, 'sell'), _tipo_n(p, 'min_stock'))
      returning * into it;
      if _tipo_n(p, 'opening') <> 0 then
        perform _tipo_move(sid, it.id, _tipo_n(p, 'opening'), 'opening', null, null, it.buy, 'Opening stock', m);
      end if;
    end if;
    if p ? 'barcodes' then
      delete from barcodes where item_id = it.id;
      for b in select * from jsonb_array_elements(coalesce(p->'barcodes', '[]')) loop
        if coalesce(trim(b->>'code'), '') <> '' then
          if exists(select 1 from barcodes where store_id = sid and code = trim(b->>'code')) then
            raise exception 'Barcode % is already used by another item', trim(b->>'code');
          end if;
          insert into barcodes(store_id, item_id, code, unit) values (sid, it.id, trim(b->>'code'), nullif(b->>'unit', ''));
        end if;
      end loop;
    end if;
    perform _tipo_log(sid, m, 'item.save', jsonb_build_object('code', it.code, 'name', it.name, 'new', nullif(p->>'id', '') is null));
    select to_jsonb(x) into r from items x where id = it.id;
    return r;

  when 'item.delete' then
    perform _tipo_need(m, 'items');
    update items set active = false, updated_at = now() where id = (p->>'id')::uuid and store_id = sid returning * into it;
    if not found then raise exception 'Item not found'; end if;
    delete from barcodes where item_id = it.id;
    perform _tipo_log(sid, m, 'item.delete', jsonb_build_object('code', it.code, 'name', it.name));
    return jsonb_build_object('ok', true);

  when 'items.import' then
    perform _tipo_need(m, 'items');
    for l in select * from jsonb_array_elements(coalesce(p->'rows', '[]')) loop
      i := i + 1;
      if coalesce(trim(l->>'code'), '') = '' or coalesce(trim(l->>'name'), '') = '' then
        raise exception 'Row %: code and name are required', i;
      end if;
      select * into it from items where store_id = sid and code = trim(l->>'code');
      if found then
        update items set name = trim(l->>'name'), category = coalesce(l->>'category', category),
          unit = upper(coalesce(nullif(trim(l->>'unit'), ''), unit)),
          buy = _tipo_n(l, 'buy', buy), sell = _tipo_n(l, 'sell', sell), min_stock = _tipo_n(l, 'min_stock', min_stock),
          units = coalesce(l->'units', units), active = true, updated_at = now()
         where id = it.id;
        n_upd := n_upd + 1;
      else
        insert into items(store_id, code, name, category, unit, units, buy, sell, min_stock)
        values (sid, trim(l->>'code'), trim(l->>'name'), coalesce(l->>'category', ''),
                upper(coalesce(nullif(trim(l->>'unit'), ''), 'PCS')), coalesce(l->'units', '[]'),
                _tipo_n(l, 'buy'), _tipo_n(l, 'sell'), _tipo_n(l, 'min_stock')) returning * into it;
        if _tipo_n(l, 'stock') <> 0 then
          perform _tipo_move(sid, it.id, _tipo_n(l, 'stock'), 'opening', null, null, it.buy, 'Import', m);
        end if;
        n_new := n_new + 1;
      end if;
      if coalesce(trim(l->>'barcode'), '') <> '' then
        insert into barcodes(store_id, item_id, code) values (sid, it.id, trim(l->>'barcode'))
        on conflict (store_id, code) do update set item_id = excluded.item_id;
      end if;
    end loop;
    perform _tipo_log(sid, m, 'items.import', jsonb_build_object('new', n_new, 'updated', n_upd));
    return jsonb_build_object('new', n_new, 'updated', n_upd);

  when 'stock.in', 'stock.out' then
    perform _tipo_need(m, replace(act, '.', '_'));
    cref := nullif(p->>'client_ref', '');
    if cref is not null and exists(select 1 from stock_in where store_id = sid and client_ref like cref || ':%'
                                   union all select 1 from stock_out where store_id = sid and client_ref like cref || ':%') then
      return jsonb_build_object('ok', true, 'duplicate', true);
    end if;
    if jsonb_array_length(coalesce(p->'lines', '[]')) = 0 then raise exception 'Add at least one item'; end if;
    for l in select * from jsonb_array_elements(p->'lines') loop
      i := i + 1;
      select * into it from items where id = (l->>'item_id')::uuid and store_id = sid;
      if not found then raise exception 'Item not found'; end if;
      f := _tipo_factor(it, l->>'unit'); q := _tipo_n(l, 'qty');
      if q <= 0 then raise exception 'Quantity must be more than 0 (%)', it.name; end if;
      perform _tipo_move(sid, it.id, case when act = 'stock.in' then q * f else -q * f end, 'manual', null,
        nullif(p->>'ref_no', ''), case when l ? 'cost' then _tipo_n(l, 'cost') / f else it.buy end,
        coalesce(p->>'note', ''), m, case when cref is null then null else cref || ':' || i end);
    end loop;
    perform _tipo_log(sid, m, act, jsonb_build_object('lines', i, 'note', p->>'note'));
    return jsonb_build_object('ok', true);

  when 'moves.list' then
    perform _tipo_need(m, case when p->>'kind' = 'out' then 'stock_out' else 'stock_in' end);
    rng := _tipo_range(sid, p);
    tbl := case when p->>'kind' = 'out' then 'stock_out' else 'stock_in' end;
    execute format($q$ select coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object('code', i.code, 'name', i.name, 'unit', i.unit) order by x.at desc), '[]')
      from %I x left join items i on i.id = x.item_id
      where x.store_id = $1 and (x.at at time zone $2)::date between $3 and $4
        and ($5 is null or x.item_id = $5::uuid) $q$, tbl)
      into r using sid, rng.tz, rng.f, rng.t, nullif(p->>'item_id', '');
    return r;

  when 'stocktake.save' then
    perform _tipo_need(m, 'stocktake');
    if jsonb_array_length(coalesce(p->'lines', '[]')) = 0 then raise exception 'Add at least one item'; end if;
    insert into stocktake(store_id, no, note, by_name) values (sid, _tipo_next(sid, 'ST'), coalesce(p->>'note', ''), coalesce(m.name, m.email))
      returning * into st;
    for l in select * from jsonb_array_elements(p->'lines') loop
      select * into it from items where id = (l->>'item_id')::uuid and store_id = sid for update;
      if not found then raise exception 'Item not found'; end if;
      q := _tipo_n(l, 'counted');
      stl := stl || jsonb_build_object('item_id', it.id, 'code', it.code, 'name', it.name, 'unit', it.unit,
                 'system', it.stock, 'counted', q, 'variance', q - it.stock, 'cost', it.buy, 'value', round((q - it.stock) * it.buy, 2));
      vv := vv + (q - it.stock) * it.buy;
      perform _tipo_move(sid, it.id, q - it.stock, 'stocktake', st.id, st.no, it.buy, 'Stocktake', m);
    end loop;
    update stocktake set lines = stl, variance_value = round(vv, 2) where id = st.id returning * into st;
    perform _tipo_log(sid, m, 'stocktake.save', jsonb_build_object('no', st.no, 'variance_value', st.variance_value));
    return to_jsonb(st);

  when 'stocktake.list' then
    perform _tipo_need(m, 'stocktake');
    rng := _tipo_range(sid, p);
    return coalesce((select jsonb_agg(to_jsonb(x) order by at desc) from stocktake x where store_id = sid
             and (at at time zone rng.tz)::date between rng.f and rng.t), '[]');

  when 'customers.list', 'suppliers.list' then
    tbl := split_part(act, '.', 1);
    execute format('select coalesce(jsonb_agg(to_jsonb(x) order by name), ''[]'') from %I x where store_id = $1 and active', tbl)
      into r using sid;
    return r;

  when 'customer.save', 'supplier.save' then
    perform _tipo_need(m, case when act = 'customer.save' then 'customers' else 'suppliers' end);
    if coalesce(trim(p->>'name'), '') = '' then raise exception 'Name is required'; end if;
    tbl := case when act = 'customer.save' then 'customers' else 'suppliers' end;
    if nullif(p->>'id', '') is not null then
      execute format('update %I set name = $2, phone = $3, address = $4, note = $5 where id = $1::uuid and store_id = $6 returning to_jsonb(%I.*)', tbl, tbl)
        into r using p->>'id', trim(p->>'name'), coalesce(p->>'phone', ''), coalesce(p->>'address', ''), coalesce(p->>'note', ''), sid;
      if r is null then raise exception 'Not found'; end if;
    else
      execute format('insert into %I(store_id, name, phone, address, note) values ($1, $2, $3, $4, $5) returning to_jsonb(%I.*)', tbl, tbl)
        into r using sid, trim(p->>'name'), coalesce(p->>'phone', ''), coalesce(p->>'address', ''), coalesce(p->>'note', '');
    end if;
    perform _tipo_log(sid, m, act, jsonb_build_object('name', p->>'name'));
    return r;

  when 'customer.delete', 'supplier.delete' then
    perform _tipo_need(m, case when act = 'customer.delete' then 'customers' else 'suppliers' end);
    tbl := case when act = 'customer.delete' then 'customers' else 'suppliers' end;
    execute format('update %I set active = false where id = $1::uuid and store_id = $2', tbl) using p->>'id', sid;
    perform _tipo_log(sid, m, act, jsonb_build_object('id', p->>'id'));
    return jsonb_build_object('ok', true);
  else
    return null;
  end case;
end $$;

-- 4c. Sales, returns, receivables, documents ----------------------------------
create or replace function _tipo_sales(sid uuid, m members, act text, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s sales; st stores; c customers; r jsonb; ln jsonb; l jsonb; lines jsonb;
        sub numeric; disc numeric; vp numeric; v_vat numeric; ship numeric; tot numeric; v_paid numeric;
        meth text; at_ timestamptz; due date; shid uuid; idx int; q numeric; avail numeric;
        ratio numeric; vnet numeric; net numeric := 0; cst numeric := 0; val numeric; refund numeric;
        outl jsonb := '[]'; rt returns; amt numeric; bal numeric; d documents; rng record; pay payments;
begin
  case act
  when 'sale.create' then
    perform _tipo_need(m, 'pos');
    if nullif(p->>'client_ref', '') is not null then
      select * into s from sales where store_id = sid and client_ref = p->>'client_ref';
      if found then return to_jsonb(s) || jsonb_build_object('duplicate', true); end if;
    end if;
    select * into st from stores where id = sid;
    r := _tipo_lines(sid, p->'lines', 'sell');
    sub := (r->>'subtotal')::numeric;
    disc := greatest(_tipo_n(p, 'discount'), 0);
    if disc > sub then raise exception 'Discount is larger than subtotal'; end if;
    vp := _tipo_n(p, 'vat_pct', 0);
    v_vat := round((sub - disc) * vp / 100, _tipo_dec(sid));
    ship := greatest(_tipo_n(p, 'shipping'), 0);
    tot := sub - disc + v_vat + ship;
    meth := coalesce(nullif(p->>'method', ''), 'cash');
    if meth not in ('cash','transfer','credit') then raise exception 'Unknown payment method'; end if;
    if nullif(p->>'customer_id', '') is not null then
      select * into c from customers where id = (p->>'customer_id')::uuid and store_id = sid;
      if not found then raise exception 'Customer not found'; end if;
    end if;
    if meth = 'credit' and c.id is null then raise exception 'Credit sales need a customer'; end if;
    v_paid := case when meth = 'credit' then least(greatest(_tipo_n(p, 'paid'), 0), tot) else tot end;
    at_ := least(coalesce(nullif(p->>'at', '')::timestamptz, now()), now());
    due := case when meth = 'credit' then coalesce(nullif(p->>'due_date', '')::date,
             (at_ at time zone st.tz)::date + coalesce((st.settings->>'terms_days')::int, 30)) end;
    select id into shid from shifts where store_id = sid and user_id = m.user_id and closed_at is null order by opened_at desc limit 1;
    insert into sales(store_id, no, client_ref, at, customer_id, customer_name, customer_phone, customer_address,
      items, subtotal, discount, vat_pct, vat, shipping, total, method, paid, tendered, due_date, status, note,
      cashier_id, cashier_name, shift_id, doc_id)
    values (sid, _tipo_next(sid, 'INV'), nullif(p->>'client_ref', ''), at_, c.id,
      coalesce(c.name, nullif(trim(p->>'customer_name'), ''), ''), coalesce(c.phone, p->>'customer_phone', ''),
      coalesce(c.address, p->>'customer_address', ''),
      r->'lines', sub, disc, vp, v_vat, ship, tot, meth, v_paid, greatest(_tipo_n(p, 'tendered'), 0), due,
      _tipo_status(tot, v_paid, 0), coalesce(p->>'note', ''), m.user_id, coalesce(m.name, m.email), shid,
      nullif(p->>'doc_id', '')::uuid)
    returning * into s;
    for l in select * from jsonb_array_elements(s.items) loop
      perform _tipo_move(sid, (l->>'item_id')::uuid, -((l->>'qty')::numeric * (l->>'factor')::numeric), 'sale',
        s.id, s.no, (l->>'cost')::numeric / (l->>'factor')::numeric, '', m, null, at_);
    end loop;
    if v_paid > 0 then
      insert into payments(store_id, sale_id, at, amount, method, kind, note, by_id, by_name)
      values (sid, s.id, at_, v_paid, case when meth = 'credit' then coalesce(nullif(p->>'dp_method', ''), 'cash') else meth end,
              'initial', case when meth = 'credit' then 'Down payment' else 'Paid at sale' end, m.user_id, coalesce(m.name, m.email));
    end if;
    if s.doc_id is not null then
      update documents set status = 'converted', converted_ref = s.no where id = s.doc_id and store_id = sid;
    end if;
    perform _tipo_log(sid, m, 'sale.create', jsonb_build_object('no', s.no, 'total', s.total, 'method', s.method, 'customer', s.customer_name));
    return to_jsonb(s);

  when 'sales.list' then
    if not (_tipo_can(m, 'sales') or _tipo_can(m, 'pos')) then perform _tipo_need(m, 'sales'); end if;
    rng := _tipo_range(sid, p);
    return coalesce((select jsonb_agg(to_jsonb(x) - 'items' || jsonb_build_object('lines', jsonb_array_length(x.items),
               'balance', x.total - x.returned - x.paid) order by x.at desc)
      from sales x where store_id = sid and (at at time zone rng.tz)::date between rng.f and rng.t
       and (_tipo_can(m, 'sales') or x.cashier_id = m.user_id)), '[]');

  when 'sale.get' then
    select * into s from sales where id = (p->>'id')::uuid and store_id = sid;
    if not found then raise exception 'Receipt not found'; end if;
    if not (_tipo_can(m, 'sales') or (_tipo_can(m, 'pos') and s.cashier_id = m.user_id) or _tipo_can(m, 'receivables')) then
      perform _tipo_need(m, 'sales');
    end if;
    return to_jsonb(s) || jsonb_build_object('balance', s.total - s.returned - s.paid,
      'payments', coalesce((select jsonb_agg(to_jsonb(x) order by at) from payments x where sale_id = s.id), '[]'),
      'returns', coalesce((select jsonb_agg(to_jsonb(x) order by at) from returns x where ref_id = s.id and kind = 'sale'), '[]'));

  when 'sale.return' then
    perform _tipo_need(m, 'returns');
    select * into s from sales where id = (p->>'sale_id')::uuid and store_id = sid for update;
    if not found then raise exception 'Receipt not found'; end if;
    lines := s.items;
    ratio := case when s.subtotal > 0 then (s.subtotal - s.discount) / s.subtotal else 0 end;
    for l in select * from jsonb_array_elements(coalesce(p->'lines', '[]')) loop
      idx := (l->>'idx')::int; q := _tipo_n(l, 'qty');
      continue when q <= 0;
      ln := lines->idx;
      if ln is null then raise exception 'Invalid line'; end if;
      avail := (ln->>'qty')::numeric - coalesce((ln->>'ret')::numeric, 0);
      if q > avail then raise exception 'Return quantity for % is more than sold (max %)', ln->>'name', avail; end if;
      vnet := q * ((ln->>'subtotal')::numeric / (ln->>'qty')::numeric) * ratio;
      net := net + vnet; cst := cst + q * (ln->>'cost')::numeric;
      lines := jsonb_set(lines, array[idx::text, 'ret'], to_jsonb(coalesce((ln->>'ret')::numeric, 0) + q));
      outl := outl || jsonb_build_object('idx', idx, 'item_id', ln->>'item_id', 'code', ln->>'code', 'name', ln->>'name',
               'unit', ln->>'unit', 'qty', q, 'value', round(vnet * (1 + s.vat_pct / 100), _tipo_dec(sid)));
      perform _tipo_move(sid, (ln->>'item_id')::uuid, q * (ln->>'factor')::numeric, 'return', s.id, s.no,
        (ln->>'cost')::numeric / (ln->>'factor')::numeric, 'Sales return', m);
    end loop;
    if jsonb_array_length(outl) = 0 then raise exception 'Nothing to return'; end if;
    val := round(net * (1 + s.vat_pct / 100), _tipo_dec(sid));
    refund := greatest(0, s.paid - (s.total - (s.returned + val)));
    update sales set items = lines, returned = returned + val, paid = paid - refund,
           status = _tipo_status(total, paid - refund, returned + val)
     where id = s.id returning * into s;
    insert into returns(store_id, kind, ref_id, ref_no, no, items, value, net, cost, refund, refund_method, note, by_id, by_name, shift_id)
    values (sid, 'sale', s.id, s.no, _tipo_next(sid, 'RET'), outl, val, round(net, 2), round(cst, 2), refund,
            coalesce(nullif(p->>'refund_method', ''), 'cash'), coalesce(p->>'note', ''), m.user_id, coalesce(m.name, m.email),
            (select id from shifts where store_id = sid and user_id = m.user_id and closed_at is null limit 1))
    returning * into rt;
    if refund > 0 then
      insert into payments(store_id, sale_id, amount, method, kind, note, by_id, by_name)
      values (sid, s.id, -refund, rt.refund_method, 'refund', 'Refund ' || rt.no, m.user_id, coalesce(m.name, m.email));
    end if;
    perform _tipo_log(sid, m, 'sale.return', jsonb_build_object('no', rt.no, 'receipt', s.no, 'value', val, 'refund', refund));
    return to_jsonb(rt) || jsonb_build_object('sale', to_jsonb(s));

  when 'returns.list' then
    if coalesce(p->>'kind', 'sale') = 'sale' then perform _tipo_need(m, 'returns'); else perform _tipo_need(m, 'purchases'); end if;
    rng := _tipo_range(sid, p);
    return coalesce((select jsonb_agg(to_jsonb(x) order by at desc) from returns x where store_id = sid
      and kind = coalesce(p->>'kind', 'sale') and (at at time zone rng.tz)::date between rng.f and rng.t), '[]');

  when 'recv.list' then
    perform _tipo_need(m, 'receivables');
    return coalesce((select jsonb_agg(to_jsonb(x) - 'items' || jsonb_build_object('balance', x.total - x.returned - x.paid,
               'overdue', x.due_date < (now() at time zone (select tz from stores where id = sid))::date) order by x.due_date nulls last, x.at)
      from sales x where store_id = sid and x.total - x.returned - x.paid > 0.005), '[]');

  when 'payment.create' then
    perform _tipo_need(m, 'receivables');
    if nullif(p->>'client_ref', '') is not null then
      select * into pay from payments where store_id = sid and client_ref = p->>'client_ref';
      if found then return to_jsonb(pay) || jsonb_build_object('duplicate', true); end if;
    end if;
    select * into s from sales where id = (p->>'sale_id')::uuid and store_id = sid for update;
    if not found then raise exception 'Receipt not found'; end if;
    amt := _tipo_n(p, 'amount'); bal := s.total - s.returned - s.paid;
    if amt <= 0 then raise exception 'Amount must be more than 0'; end if;
    if amt > bal + 0.005 then raise exception 'Amount is more than the balance (%)', bal; end if;
    insert into payments(store_id, sale_id, at, amount, method, kind, note, by_id, by_name, client_ref)
    values (sid, s.id, least(coalesce(nullif(p->>'at', '')::timestamptz, now()), now()), amt,
            coalesce(nullif(p->>'method', ''), 'cash'), 'payment', coalesce(p->>'note', ''), m.user_id, coalesce(m.name, m.email),
            nullif(p->>'client_ref', ''))
    returning * into pay;
    update sales set paid = paid + amt, status = _tipo_status(total, paid + amt, returned) where id = s.id;
    perform _tipo_log(sid, m, 'payment.create', jsonb_build_object('receipt', s.no, 'amount', amt, 'method', pay.method));
    return to_jsonb(pay);

  when 'payments.list' then
    perform _tipo_need(m, 'receivables');
    rng := _tipo_range(sid, p);
    return coalesce((select jsonb_agg(to_jsonb(x) || jsonb_build_object('sale_no', s2.no, 'customer_name', s2.customer_name) order by x.at desc)
      from payments x join sales s2 on s2.id = x.sale_id where x.store_id = sid and x.kind <> 'initial'
       and (x.at at time zone rng.tz)::date between rng.f and rng.t), '[]');

  when 'doc.save' then
    perform _tipo_need(m, 'docs');
    if coalesce(p->>'kind', '') not in ('quotation','po') then raise exception 'Unknown document type'; end if;
    r := _tipo_lines(sid, p->'lines', case when p->>'kind' = 'po' then 'buy' else 'sell' end);
    sub := (r->>'subtotal')::numeric; disc := greatest(_tipo_n(p, 'discount'), 0); vp := _tipo_n(p, 'vat_pct');
    v_vat := round((sub - disc) * vp / 100, _tipo_dec(sid)); ship := greatest(_tipo_n(p, 'shipping'), 0); tot := sub - disc + v_vat + ship;
    if nullif(p->>'id', '') is not null then
      update documents set party_id = nullif(p->>'party_id', '')::uuid, party_name = coalesce(p->>'party_name', ''),
        items = r->'lines', subtotal = sub, discount = disc, vat_pct = vp, vat = v_vat, shipping = ship, total = tot,
        valid_until = nullif(p->>'valid_until', '')::date, note = coalesce(p->>'note', ''),
        status = coalesce(nullif(p->>'status', ''), status)
       where id = (p->>'id')::uuid and store_id = sid returning * into d;
      if not found then raise exception 'Document not found'; end if;
    else
      insert into documents(store_id, kind, no, party_id, party_name, items, subtotal, discount, vat_pct, vat, shipping, total, valid_until, note, by_name)
      values (sid, p->>'kind', _tipo_next(sid, case when p->>'kind' = 'po' then 'PO' else 'QUO' end),
              nullif(p->>'party_id', '')::uuid, coalesce(p->>'party_name', ''), r->'lines', sub, disc, vp, v_vat, ship, tot,
              nullif(p->>'valid_until', '')::date, coalesce(p->>'note', ''), coalesce(m.name, m.email))
      returning * into d;
    end if;
    perform _tipo_log(sid, m, 'doc.save', jsonb_build_object('no', d.no, 'kind', d.kind, 'total', d.total));
    return to_jsonb(d);

  when 'doc.status' then
    perform _tipo_need(m, 'docs');
    update documents set status = p->>'status' where id = (p->>'id')::uuid and store_id = sid returning * into d;
    perform _tipo_log(sid, m, 'doc.status', jsonb_build_object('no', d.no, 'status', d.status));
    return to_jsonb(d);

  when 'docs.list' then
    perform _tipo_need(m, 'docs');
    rng := _tipo_range(sid, p);
    return coalesce((select jsonb_agg(to_jsonb(x) order by at desc) from documents x where store_id = sid
      and (p->>'kind' is null or kind = p->>'kind') and (at at time zone rng.tz)::date between rng.f and rng.t), '[]');
  else
    return null;
  end case;
end $$;

-- 4d. Purchasing, payables, expenses, shifts -----------------------------------
create or replace function _tipo_buy(sid uuid, m members, act text, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pu purchases; st stores; sp suppliers; r jsonb; l jsonb; ln jsonb; lines jsonb;
        sub numeric; disc numeric; vp numeric; v_vat numeric; ship numeric; tot numeric; v_paid numeric;
        meth text; at_ timestamptz; due date; idx int; q numeric; avail numeric; ratio numeric; vnet numeric;
        net numeric := 0; val numeric; refund numeric; outl jsonb := '[]'; rt returns; amt numeric; bal numeric;
        pp purchase_payments; e expenses; sh shifts; rng record; exp_cash numeric;
begin
  case act
  when 'purchase.create' then
    perform _tipo_need(m, 'purchases');
    if nullif(p->>'client_ref', '') is not null then
      select * into pu from purchases where store_id = sid and client_ref = p->>'client_ref';
      if found then return to_jsonb(pu) || jsonb_build_object('duplicate', true); end if;
    end if;
    select * into st from stores where id = sid;
    r := _tipo_lines(sid, p->'lines', 'buy');
    sub := (r->>'subtotal')::numeric; disc := greatest(_tipo_n(p, 'discount'), 0);
    if disc > sub then raise exception 'Discount is larger than subtotal'; end if;
    vp := _tipo_n(p, 'vat_pct'); v_vat := round((sub - disc) * vp / 100, _tipo_dec(sid)); ship := greatest(_tipo_n(p, 'shipping'), 0);
    tot := sub - disc + v_vat + ship;
    meth := coalesce(nullif(p->>'method', ''), 'cash');
    if meth not in ('cash','transfer','credit') then raise exception 'Unknown payment method'; end if;
    if nullif(p->>'supplier_id', '') is not null then
      select * into sp from suppliers where id = (p->>'supplier_id')::uuid and store_id = sid;
      if not found then raise exception 'Supplier not found'; end if;
    end if;
    if meth = 'credit' and sp.id is null then raise exception 'Credit purchases need a supplier'; end if;
    v_paid := case when meth = 'credit' then least(greatest(_tipo_n(p, 'paid'), 0), tot) else tot end;
    at_ := least(coalesce(nullif(p->>'at', '')::timestamptz, now()), now());
    due := case when meth = 'credit' then coalesce(nullif(p->>'due_date', '')::date,
             (at_ at time zone st.tz)::date + coalesce((st.settings->>'terms_days')::int, 30)) end;
    insert into purchases(store_id, no, client_ref, at, supplier_id, supplier_name, supplier_inv, items, subtotal, discount,
      vat_pct, vat, shipping, total, method, paid, due_date, status, note, by_id, by_name, doc_id)
    values (sid, _tipo_next(sid, 'PUR'), nullif(p->>'client_ref', ''), at_, sp.id, coalesce(sp.name, p->>'supplier_name', ''),
      coalesce(p->>'supplier_inv', ''), r->'lines', sub, disc, vp, v_vat, ship, tot, meth, v_paid, due,
      _tipo_status(tot, v_paid, 0), coalesce(p->>'note', ''), m.user_id, coalesce(m.name, m.email), nullif(p->>'doc_id', '')::uuid)
    returning * into pu;
    for l in select * from jsonb_array_elements(pu.items) loop
      perform _tipo_move(sid, (l->>'item_id')::uuid, (l->>'qty')::numeric * (l->>'factor')::numeric, 'purchase', pu.id, pu.no,
        (l->>'cost')::numeric / (l->>'factor')::numeric, '', m, null, at_);
      if coalesce((p->>'update_cost')::boolean, true) then
        update items set buy = round((l->>'cost')::numeric / (l->>'factor')::numeric, 4) where id = (l->>'item_id')::uuid;
      end if;
    end loop;
    if v_paid > 0 then
      insert into purchase_payments(store_id, purchase_id, at, amount, method, kind, note, by_id, by_name)
      values (sid, pu.id, at_, v_paid, case when meth = 'credit' then coalesce(nullif(p->>'dp_method', ''), 'cash') else meth end,
              'initial', 'Paid at purchase', m.user_id, coalesce(m.name, m.email));
    end if;
    if pu.doc_id is not null then update documents set status = 'converted', converted_ref = pu.no where id = pu.doc_id and store_id = sid; end if;
    perform _tipo_log(sid, m, 'purchase.create', jsonb_build_object('no', pu.no, 'total', pu.total, 'supplier', pu.supplier_name));
    return to_jsonb(pu);

  when 'purchases.list' then
    perform _tipo_need(m, 'purchases');
    rng := _tipo_range(sid, p);
    return coalesce((select jsonb_agg(to_jsonb(x) - 'items' || jsonb_build_object('lines', jsonb_array_length(x.items),
               'balance', x.total - x.returned - x.paid) order by x.at desc)
      from purchases x where store_id = sid and (at at time zone rng.tz)::date between rng.f and rng.t), '[]');

  when 'purchase.get' then
    if not (_tipo_can(m, 'purchases') or _tipo_can(m, 'payables')) then perform _tipo_need(m, 'purchases'); end if;
    select * into pu from purchases where id = (p->>'id')::uuid and store_id = sid;
    if not found then raise exception 'Purchase not found'; end if;
    return to_jsonb(pu) || jsonb_build_object('balance', pu.total - pu.returned - pu.paid,
      'payments', coalesce((select jsonb_agg(to_jsonb(x) order by at) from purchase_payments x where purchase_id = pu.id), '[]'),
      'returns', coalesce((select jsonb_agg(to_jsonb(x) order by at) from returns x where ref_id = pu.id and kind = 'purchase'), '[]'));

  when 'purchase.return' then
    perform _tipo_need(m, 'purchases');
    select * into pu from purchases where id = (p->>'purchase_id')::uuid and store_id = sid for update;
    if not found then raise exception 'Purchase not found'; end if;
    lines := pu.items;
    ratio := case when pu.subtotal > 0 then (pu.subtotal - pu.discount) / pu.subtotal else 0 end;
    for l in select * from jsonb_array_elements(coalesce(p->'lines', '[]')) loop
      idx := (l->>'idx')::int; q := _tipo_n(l, 'qty');
      continue when q <= 0;
      ln := lines->idx;
      if ln is null then raise exception 'Invalid line'; end if;
      avail := (ln->>'qty')::numeric - coalesce((ln->>'ret')::numeric, 0);
      if q > avail then raise exception 'Return quantity for % is more than purchased (max %)', ln->>'name', avail; end if;
      vnet := q * ((ln->>'subtotal')::numeric / (ln->>'qty')::numeric) * ratio;
      net := net + vnet;
      lines := jsonb_set(lines, array[idx::text, 'ret'], to_jsonb(coalesce((ln->>'ret')::numeric, 0) + q));
      outl := outl || jsonb_build_object('idx', idx, 'item_id', ln->>'item_id', 'code', ln->>'code', 'name', ln->>'name',
               'unit', ln->>'unit', 'qty', q, 'value', round(vnet * (1 + pu.vat_pct / 100), _tipo_dec(sid)));
      perform _tipo_move(sid, (ln->>'item_id')::uuid, -q * (ln->>'factor')::numeric, 'purchase_return', pu.id, pu.no,
        (ln->>'cost')::numeric / (ln->>'factor')::numeric, 'Purchase return', m);
    end loop;
    if jsonb_array_length(outl) = 0 then raise exception 'Nothing to return'; end if;
    val := round(net * (1 + pu.vat_pct / 100), _tipo_dec(sid));
    refund := greatest(0, pu.paid - (pu.total - (pu.returned + val)));
    update purchases set items = lines, returned = returned + val, paid = paid - refund,
           status = _tipo_status(total, paid - refund, returned + val)
     where id = pu.id returning * into pu;
    insert into returns(store_id, kind, ref_id, ref_no, no, items, value, net, cost, refund, refund_method, note, by_id, by_name)
    values (sid, 'purchase', pu.id, pu.no, _tipo_next(sid, 'PRT'), outl, val, round(net, 2), round(net, 2), refund,
            coalesce(nullif(p->>'refund_method', ''), 'cash'), coalesce(p->>'note', ''), m.user_id, coalesce(m.name, m.email))
    returning * into rt;
    if refund > 0 then
      insert into purchase_payments(store_id, purchase_id, amount, method, kind, note, by_id, by_name)
      values (sid, pu.id, -refund, rt.refund_method, 'refund', 'Refund ' || rt.no, m.user_id, coalesce(m.name, m.email));
    end if;
    perform _tipo_log(sid, m, 'purchase.return', jsonb_build_object('no', rt.no, 'purchase', pu.no, 'value', val));
    return to_jsonb(rt) || jsonb_build_object('purchase', to_jsonb(pu));

  when 'pay.list' then
    perform _tipo_need(m, 'payables');
    return coalesce((select jsonb_agg(to_jsonb(x) - 'items' || jsonb_build_object('balance', x.total - x.returned - x.paid,
               'overdue', x.due_date < (now() at time zone (select tz from stores where id = sid))::date) order by x.due_date nulls last, x.at)
      from purchases x where store_id = sid and x.total - x.returned - x.paid > 0.005), '[]');

  when 'ppay.create' then
    perform _tipo_need(m, 'payables');
    if nullif(p->>'client_ref', '') is not null then
      select * into pp from purchase_payments where store_id = sid and client_ref = p->>'client_ref';
      if found then return to_jsonb(pp) || jsonb_build_object('duplicate', true); end if;
    end if;
    select * into pu from purchases where id = (p->>'purchase_id')::uuid and store_id = sid for update;
    if not found then raise exception 'Purchase not found'; end if;
    amt := _tipo_n(p, 'amount'); bal := pu.total - pu.returned - pu.paid;
    if amt <= 0 then raise exception 'Amount must be more than 0'; end if;
    if amt > bal + 0.005 then raise exception 'Amount is more than the balance (%)', bal; end if;
    insert into purchase_payments(store_id, purchase_id, amount, method, kind, note, by_id, by_name, client_ref)
    values (sid, pu.id, amt, coalesce(nullif(p->>'method', ''), 'cash'), 'payment', coalesce(p->>'note', ''), m.user_id,
            coalesce(m.name, m.email), nullif(p->>'client_ref', ''))
    returning * into pp;
    update purchases set paid = paid + amt, status = _tipo_status(total, paid + amt, returned) where id = pu.id;
    perform _tipo_log(sid, m, 'ppay.create', jsonb_build_object('purchase', pu.no, 'amount', amt));
    return to_jsonb(pp);

  when 'expense.save' then
    perform _tipo_need(m, 'expenses');
    if nullif(p->>'client_ref', '') is not null then
      select * into e from expenses where store_id = sid and client_ref = p->>'client_ref';
      if found then return to_jsonb(e) || jsonb_build_object('duplicate', true); end if;
    end if;
    if _tipo_n(p, 'amount') <= 0 then raise exception 'Amount must be more than 0'; end if;
    if nullif(p->>'id', '') is not null then
      update expenses set at = coalesce(nullif(p->>'at', '')::timestamptz, at), category = coalesce(nullif(p->>'category', ''), category),
        amount = _tipo_n(p, 'amount'), method = coalesce(nullif(p->>'method', ''), method), note = coalesce(p->>'note', note)
       where id = (p->>'id')::uuid and store_id = sid returning * into e;
      if not found then raise exception 'Expense not found'; end if;
    else
      insert into expenses(store_id, at, category, amount, method, note, by_id, by_name, shift_id, client_ref)
      values (sid, least(coalesce(nullif(p->>'at', '')::timestamptz, now()), now()), coalesce(nullif(p->>'category', ''), 'Other'),
              _tipo_n(p, 'amount'), coalesce(nullif(p->>'method', ''), 'cash'), coalesce(p->>'note', ''), m.user_id, coalesce(m.name, m.email),
              (select id from shifts where store_id = sid and user_id = m.user_id and closed_at is null limit 1), nullif(p->>'client_ref', ''))
      returning * into e;
    end if;
    perform _tipo_log(sid, m, 'expense.save', jsonb_build_object('category', e.category, 'amount', e.amount));
    return to_jsonb(e);

  when 'expense.delete' then
    perform _tipo_need(m, 'expenses');
    delete from expenses where id = (p->>'id')::uuid and store_id = sid returning * into e;
    perform _tipo_log(sid, m, 'expense.delete', jsonb_build_object('category', e.category, 'amount', e.amount));
    return jsonb_build_object('ok', true);

  when 'expenses.list' then
    perform _tipo_need(m, 'expenses');
    rng := _tipo_range(sid, p);
    return coalesce((select jsonb_agg(to_jsonb(x) order by at desc) from expenses x where store_id = sid
      and (at at time zone rng.tz)::date between rng.f and rng.t), '[]');

  when 'shift.open' then
    if exists(select 1 from shifts where store_id = sid and user_id = m.user_id and closed_at is null) then
      raise exception 'You already have an open shift';
    end if;
    insert into shifts(store_id, user_id, user_name, opening_cash, note)
    values (sid, m.user_id, coalesce(m.name, m.email), greatest(_tipo_n(p, 'opening_cash'), 0), coalesce(p->>'note', ''))
    returning * into sh;
    perform _tipo_log(sid, m, 'shift.open', jsonb_build_object('opening_cash', sh.opening_cash));
    return to_jsonb(sh);

  when 'shift.close' then
    select * into sh from shifts where store_id = sid and user_id = m.user_id and closed_at is null for update;
    if not found then raise exception 'No open shift'; end if;
    select coalesce(sum(x.amount), 0) into amt from payments x
     where x.store_id = sid and x.by_id = m.user_id and x.method = 'cash' and x.at >= sh.opened_at;
    select coalesce(sum(x.amount), 0) into exp_cash from expenses x
     where x.store_id = sid and x.by_id = m.user_id and x.method = 'cash' and x.at >= sh.opened_at;
    update shifts set closed_at = now(), closing_cash = greatest(_tipo_n(p, 'closing_cash'), 0),
           expected_cash = opening_cash + amt - exp_cash, note = coalesce(nullif(p->>'note', ''), note)
     where id = sh.id returning * into sh;
    perform _tipo_log(sid, m, 'shift.close', jsonb_build_object('expected', sh.expected_cash, 'counted', sh.closing_cash));
    return to_jsonb(sh);

  when 'shifts.list' then
    rng := _tipo_range(sid, p);
    return coalesce((select jsonb_agg(to_jsonb(x) order by opened_at desc) from shifts x where store_id = sid
      and (_tipo_can(m, 'shifts') and m.role = 'owner' or x.user_id = m.user_id or _tipo_can(m, 'audit'))
      and (opened_at at time zone rng.tz)::date between rng.f and rng.t), '[]');
  else
    return null;
  end case;
end $$;

-- 4e. Reports, dashboard, backup ------------------------------------------------
create or replace function _tipo_report(sid uuid, m members, act text, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare rng record; r jsonb; t text; data jsonb; tz text;
        tabs text[] := array['items','barcodes','customers','suppliers','sales','payments','purchases','purchase_payments',
                             'returns','stock_in','stock_out','stocktake','documents','expenses','shifts'];
begin
  case act
  when 'report' then
    perform _tipo_need(m, 'reports');
    rng := _tipo_range(sid, p);
    with s as (select * from sales where store_id = sid and (at at time zone rng.tz)::date between rng.f and rng.t),
         rr as (select * from returns where store_id = sid and kind = 'sale' and (at at time zone rng.tz)::date between rng.f and rng.t),
         ln as (select s.id, l from s, jsonb_array_elements(s.items) l),
         ex as (select * from expenses where store_id = sid and (at at time zone rng.tz)::date between rng.f and rng.t),
         pa as (select * from payments where store_id = sid and (at at time zone rng.tz)::date between rng.f and rng.t),
         pu as (select * from purchases where store_id = sid and (at at time zone rng.tz)::date between rng.f and rng.t),
         agg as (select
           (select count(*) from s) as cnt,
           (select coalesce(sum(subtotal), 0) from s) as gross,
           (select coalesce(sum(discount), 0) from s) as discount,
           (select coalesce(sum(vat), 0) from s) as vat,
           (select coalesce(sum(shipping), 0) from s) as shipping,
           (select coalesce(sum(total), 0) from s) as total,
           (select coalesce(sum(subtotal - discount), 0) from s) as net_before_ret,
           (select coalesce(sum((l->>'qty')::numeric * (l->>'cost')::numeric), 0) from ln) as cogs,
           (select coalesce(sum(value), 0) from rr) as ret_value,
           (select coalesce(sum(net), 0) from rr) as ret_net,
           (select coalesce(sum(cost), 0) from rr) as ret_cost,
           (select coalesce(sum(amount), 0) from ex) as expenses)
    select jsonb_build_object(
      'from', rng.f, 'to', rng.t,
      'sales', jsonb_build_object('count', a.cnt, 'gross', a.gross, 'discount', a.discount, 'vat', a.vat, 'shipping', a.shipping,
                 'total', a.total, 'returns', a.ret_value, 'net_total', a.total - a.ret_value,
                 'cash', (select coalesce(sum(total), 0) from s where method = 'cash'),
                 'transfer', (select coalesce(sum(total), 0) from s where method = 'transfer'),
                 'credit', (select coalesce(sum(total), 0) from s where method = 'credit')),
      'profit', jsonb_build_object('net_sales', a.net_before_ret - a.ret_net, 'cogs', a.cogs - a.ret_cost,
                 'gross_profit', (a.net_before_ret - a.ret_net) - (a.cogs - a.ret_cost),
                 'expenses', a.expenses,
                 'net_profit', (a.net_before_ret - a.ret_net) - (a.cogs - a.ret_cost) - a.expenses),
      'payments_by_method', coalesce((select jsonb_object_agg(method, amt) from (select method, sum(amount) amt from pa group by method) z), '{}'),
      'daily', coalesce((select jsonb_agg(jsonb_build_object('date', d, 'total', tot, 'count', n) order by d)
                from (select (at at time zone rng.tz)::date d, sum(total) tot, count(*) n from s group by 1) z), '[]'),
      'top_items', coalesce((select jsonb_agg(z order by z.value desc) from (
                select l->>'code' code, l->>'name' name, sum((l->>'qty')::numeric * (l->>'factor')::numeric) qty,
                       sum((l->>'subtotal')::numeric) value,
                       sum((l->>'subtotal')::numeric - (l->>'qty')::numeric * (l->>'cost')::numeric) profit
                from ln group by 1, 2 order by value desc limit 50) z), '[]'),
      'expenses', coalesce((select jsonb_agg(jsonb_build_object('category', category, 'amount', amt) order by amt desc)
                from (select category, sum(amount) amt from ex group by 1) z), '[]'),
      'purchases', jsonb_build_object('count', (select count(*) from pu), 'total', (select coalesce(sum(total), 0) from pu)),
      'stock', jsonb_build_object(
                 'value', (select coalesce(sum(stock * buy), 0) from items where store_id = sid and active and stock > 0),
                 'retail', (select coalesce(sum(stock * sell), 0) from items where store_id = sid and active and stock > 0),
                 'items', (select count(*) from items where store_id = sid and active),
                 'low', (select count(*) from items where store_id = sid and active and stock <= min_stock and min_stock > 0)),
      'receivables', (select jsonb_build_object('total', coalesce(sum(total - returned - paid), 0), 'count', count(*),
                 'overdue', coalesce(sum(total - returned - paid) filter (where due_date < (now() at time zone rng.tz)::date), 0))
                 from sales where store_id = sid and total - returned - paid > 0.005),
      'payables', (select jsonb_build_object('total', coalesce(sum(total - returned - paid), 0), 'count', count(*),
                 'overdue', coalesce(sum(total - returned - paid) filter (where due_date < (now() at time zone rng.tz)::date), 0))
                 from purchases where store_id = sid and total - returned - paid > 0.005))
    into r from agg a;
    return r;

  when 'dash' then
    select s.tz into tz from stores s where s.id = sid;
    r := jsonb_build_object(
      'low', coalesce((select jsonb_agg(jsonb_build_object('code', code, 'name', name, 'stock', stock, 'min', min_stock, 'unit', unit) order by stock - min_stock)
                       from (select * from items where store_id = sid and active and min_stock > 0 and stock <= min_stock limit 20) z), '[]'),
      'today_count', (select count(*) from sales where store_id = sid and (at at time zone tz)::date = (now() at time zone tz)::date
                        and (_tipo_can(m, 'reports') or cashier_id = m.user_id)));
    if _tipo_can(m, 'reports') then
      r := r || jsonb_build_object(
        'today_total', (select coalesce(sum(total - returned), 0) from sales where store_id = sid and (at at time zone tz)::date = (now() at time zone tz)::date),
        'month_total', (select coalesce(sum(total - returned), 0) from sales where store_id = sid
                          and date_trunc('month', at at time zone tz) = date_trunc('month', now() at time zone tz)),
        'receivables', (select coalesce(sum(total - returned - paid), 0) from sales where store_id = sid and total - returned - paid > 0.005),
        'payables', (select coalesce(sum(total - returned - paid), 0) from purchases where store_id = sid and total - returned - paid > 0.005),
        'last7', coalesce((select jsonb_agg(jsonb_build_object('date', d, 'total', coalesce(t2.tot, 0)) order by d)
                  from generate_series((now() at time zone tz)::date - 6, (now() at time zone tz)::date, '1 day') d
                  left join (select (at at time zone tz)::date dd, sum(total - returned) tot from sales where store_id = sid
                             and at > now() - interval '8 days' group by 1) t2 on t2.dd = d::date), '[]'));
    else
      r := r || jsonb_build_object('today_total', (select coalesce(sum(total - returned), 0) from sales where store_id = sid
               and cashier_id = m.user_id and (at at time zone tz)::date = (now() at time zone tz)::date));
    end if;
    return r;

  when 'backup.export' then
    perform _tipo_need(m, 'backup');
    data := jsonb_build_object('app', 'tipo', 'version', 1, 'exported_at', now(),
              'store', (select to_jsonb(s) - 'seq' - 'id' - 'owner_id' from stores s where id = sid));
    foreach t in array tabs loop
      execute format('select coalesce(jsonb_agg(to_jsonb(x) - ''store_id''), ''[]'') from %I x where store_id = $1', t) into r using sid;
      data := data || jsonb_build_object(t, r);
    end loop;
    perform _tipo_log(sid, m, 'backup.export', '{}');
    return data;

  when 'backup.restore' then
    perform _tipo_need(m, 'owner');
    data := p->'data';
    if data is null or data->>'app' <> 'tipo' then raise exception 'This is not a Tipo backup file'; end if;
    -- delete in dependency order
    foreach t in array array['payments','purchase_payments','returns','barcodes','stock_in','stock_out','stocktake',
                             'documents','expenses','shifts','sales','purchases','customers','suppliers','items'] loop
      execute format('delete from %I where store_id = $1', t) using sid;
    end loop;
    foreach t in array tabs loop
      execute format('insert into %I select * from jsonb_populate_recordset(null::%I,
          (select coalesce(jsonb_agg(e || jsonb_build_object(''store_id'', $1)), ''[]'') from jsonb_array_elements(coalesce($2, ''[]'')) e))', t, t)
        using sid, data->t;
    end loop;
    if data ? 'store' then
      update stores x set name = coalesce(data->'store'->>'name', x.name), address = coalesce(data->'store'->>'address', x.address),
        phone = coalesce(data->'store'->>'phone', x.phone), bank = coalesce(data->'store'->>'bank', x.bank),
        qris = coalesce(data->'store'->>'qris', x.qris), vat_pct = coalesce((data->'store'->>'vat_pct')::numeric, x.vat_pct),
        settings = coalesce(data->'store'->'settings', x.settings)
       where id = sid;
    end if;
    perform _tipo_log(sid, m, 'backup.restore', jsonb_build_object('exported_at', data->>'exported_at'));
    return jsonb_build_object('ok', true);
  else
    return null;
  end case;
end $$;

-- ---------- 5. Public API (the ONLY functions clients may call) ---------------
create or replace function tipo_api(sid uuid, act text, p jsonb default '{}')
returns jsonb language plpgsql security definer set search_path = public as $$
declare m members; r jsonb;
  reads text[] := array['boot','members.list','pin.verify','audit.list','items.list','moves.list','stocktake.list',
    'customers.list','suppliers.list','sales.list','sale.get','returns.list','recv.list','payments.list','docs.list',
    'purchases.list','purchase.get','pay.list','expenses.list','shifts.list','report','dash','backup.export'];
begin
  p := coalesce(p, '{}');
  m := _tipo_member(sid);
  if not (act = any(reads)) then
    perform pg_advisory_xact_lock(7713, hashtext(sid::text));   -- one writer per shop at a time
  end if;
  r := _tipo_admin(sid, m, act, p);
  if r is null then r := _tipo_items(sid, m, act, p); end if;
  if r is null then r := _tipo_sales(sid, m, act, p); end if;
  if r is null then r := _tipo_buy(sid, m, act, p); end if;
  if r is null then r := _tipo_report(sid, m, act, p); end if;
  if r is null then raise exception 'Unknown action: %', act; end if;
  return r;
end $$;

-- list my shops; claims pending email invites for my (confirmed) email
create or replace function tipo_toko_saya() returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); em text; conf timestamptz; nm text; ie invite_email;
begin
  if uid is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  select u.email, u.email_confirmed_at, u.raw_user_meta_data->>'name' into em, conf, nm from auth.users u where u.id = uid;
  if em is not null and conf is not null then
    for ie in select * from invite_email where lower(email) = lower(em) and claimed_by is null loop
      perform pg_advisory_xact_lock(7713, hashtext(ie.store_id::text));
      insert into members(store_id, user_id, email, name, role, perms)
      values (ie.store_id, uid, lower(em), coalesce(nullif(ie.name, ''), nullif(nm, ''), split_part(em, '@', 1)), ie.role, ie.perms)
      on conflict (store_id, user_id) do update set active = true, role = excluded.role, perms = excluded.perms;
      update invite_email set claimed_by = uid, claimed_at = now() where id = ie.id;
      insert into audit(store_id, user_id, user_name, act, detail)
      values (ie.store_id, uid, lower(em), 'invite.claimed', jsonb_build_object('email', lower(em), 'role', ie.role));
    end loop;
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'role', mm.role) order by s.name)
                   from members mm join stores s on s.id = mm.store_id where mm.user_id = uid and mm.active), '[]');
end $$;

create or replace function tipo_buat_toko(nama text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); em text; nm text; s stores;
begin
  if uid is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  if coalesce(trim(nama), '') = '' then raise exception 'Shop name is required'; end if;
  if (select count(*) from members where user_id = uid and role = 'owner') >= 20 then
    raise exception 'Shop limit reached';
  end if;
  select u.email, u.raw_user_meta_data->>'name' into em, nm from auth.users u where u.id = uid;
  insert into stores(name, owner_id, email, settings)
  values (trim(nama), uid, coalesce(em, ''), jsonb_build_object('terms_days', 30, 'allow_negative', false,
          'footer', 'Thank you for your purchase', 'printer_width', 'form'))
  returning * into s;
  insert into members(store_id, user_id, email, name, role, perms)
  values (s.id, uid, em, coalesce(nullif(nm, ''), split_part(coalesce(em, 'owner'), '@', 1)), 'owner', '[]');
  insert into audit(store_id, user_id, user_name, act, detail) values (s.id, uid, em, 'store.create', jsonb_build_object('name', s.name));
  return to_jsonb(s) - 'seq';
end $$;

create or replace function tipo_gabung(kode text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); em text; nm text; iv invites; s stores;
begin
  if uid is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  select * into iv from invites where code = upper(trim(kode));
  if not found or iv.used_by is not null or (iv.expires_at is not null and iv.expires_at < now()) then
    raise exception 'Invite code is invalid or has expired';
  end if;
  perform pg_advisory_xact_lock(7713, hashtext(iv.store_id::text));
  select u.email, u.raw_user_meta_data->>'name' into em, nm from auth.users u where u.id = uid;
  insert into members(store_id, user_id, email, name, role, perms)
  values (iv.store_id, uid, em, coalesce(nullif(nm, ''), split_part(coalesce(em, 'staff'), '@', 1)), iv.role, iv.perms)
  on conflict (store_id, user_id) do update set active = true, role = excluded.role, perms = excluded.perms;
  update invites set used_by = uid, used_at = now() where code = iv.code;
  insert into audit(store_id, user_id, user_name, act, detail) values (iv.store_id, uid, em, 'invite.used', jsonb_build_object('code', iv.code));
  select * into s from stores where id = iv.store_id;
  return jsonb_build_object('id', s.id, 'name', s.name, 'role', iv.role);
end $$;

-- ---------- 6. Function privileges ------------------------------------------------
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and (p.proname like 'tipo\_%' or p.proname like '\_tipo\_%') loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;
grant execute on function tipo_api(uuid, text, jsonb) to authenticated;
grant execute on function tipo_toko_saya() to authenticated;
grant execute on function tipo_buat_toko(text) to authenticated;
grant execute on function tipo_gabung(text) to authenticated;

-- Tell PostgREST to reload its schema cache (harmless elsewhere)
notify pgrst, 'reload schema';
