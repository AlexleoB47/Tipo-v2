// Shared PGlite environment that emulates the parts of Supabase Tipo relies on:
// roles anon/authenticated/service_role, auth.users and auth.uid().
import { PGlite } from '@electric-sql/pglite';
import { readFileSync } from 'node:fs';
import { randomUUID } from 'node:crypto';

export const SCHEMA = readFileSync(new URL('../schema.sql', import.meta.url), 'utf8');

const AUTH_STUB = `
do $$ begin
  if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname='service_role') then create role service_role nologin; end if;
end $$;
create schema if not exists auth;
create table if not exists auth.users(
  id uuid primary key, email text unique, encrypted_password text,
  email_confirmed_at timestamptz, raw_user_meta_data jsonb default '{}');
create or replace function auth.uid() returns uuid language sql stable as
  $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated;
grant execute on function auth.uid() to anon, authenticated;
`;

export async function makeDb({ runSchemaTimes = 1 } = {}) {
  const db = new PGlite();
  await db.exec(AUTH_STUB);
  for (let i = 0; i < runSchemaTimes; i++) await db.exec(SCHEMA);
  return db;
}

export async function addUser(db, email, { confirmed = true, name = null, password = null } = {}) {
  const id = randomUUID();
  await db.query('insert into auth.users(id,email,encrypted_password,email_confirmed_at,raw_user_meta_data) values ($1,$2,$3,$4,$5)',
    [id, email, password, confirmed ? new Date().toISOString() : null, JSON.stringify(name ? { name } : {})]);
  return id;
}

// Run SQL as an authenticated client (same privileges as PostgREST "authenticated")
export async function asUser(db, uid, sql, params = []) {
  return db.transaction(async (tx) => {
    await tx.query("select set_config('request.jwt.claim.sub', $1, true)", [uid || '']);
    await tx.exec('set local role authenticated');
    const r = await tx.query(sql, params);
    return r.rows;
  });
}

export function client(db, uid) {
  const one = async (sql, params) => Object.values((await asUser(db, uid, sql, params))[0])[0];
  return {
    api: (sid, act, p = {}) => one('select tipo_api($1::uuid, $2, $3::jsonb) as r', [sid, act, JSON.stringify(p)]),
    myShops: () => one('select tipo_toko_saya() as r'),
    createShop: (name) => one('select tipo_buat_toko($1) as r', [name]),
    join: (code) => one('select tipo_gabung($1) as r', [code]),
    raw: (sql, params) => asUser(db, uid, sql, params),
  };
}
