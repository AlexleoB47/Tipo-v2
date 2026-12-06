// Local test server: serves the app and emulates Supabase Auth (GoTrue) and
// PostgREST RPC on top of PGlite running the real schema.sql.
// Usage: node test/server.mjs [port]
import http from 'node:http';
import { readFile } from 'node:fs/promises';
import { extname, join, normalize } from 'node:path';
import { randomUUID, createHash } from 'node:crypto';
import { makeDb, asUser } from './pgenv.mjs';

const ROOT = new URL('..', import.meta.url).pathname;
const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.json': 'application/json', '.webmanifest': 'application/manifest+json',
  '.png': 'image/png', '.svg': 'image/svg+xml', '.css': 'text/css', '.ico': 'image/x-icon' };

export async function startServer(port = 8787) {
  const db = await makeDb();
  const tokens = new Map();      // access token -> uid
  const refresh = new Map();     // refresh token -> uid
  const hash = (s) => createHash('sha256').update(s).digest('hex');
  let queue = Promise.resolve(); // serialise DB access
  const serial = (fn) => (queue = queue.then(fn, fn));

  const session = async (uid) => {
    const at = randomUUID(), rt = randomUUID();
    tokens.set(at, uid); refresh.set(rt, uid);
    const u = (await db.query('select id, email, raw_user_meta_data as user_metadata from auth.users where id=$1', [uid])).rows[0];
    return { access_token: at, refresh_token: rt, token_type: 'bearer', expires_in: 3600, expires_at: Math.floor(Date.now() / 1000) + 3600, user: u };
  };
  const send = (res, code, body, type = 'application/json') => {
    res.writeHead(code, { 'content-type': type, 'access-control-allow-origin': '*', 'access-control-allow-headers': '*', 'access-control-allow-methods': '*' });
    res.end(type === 'application/json' ? JSON.stringify(body) : body);
  };
  const body = (req) => new Promise((ok) => { let d = ''; req.on('data', (c) => (d += c)); req.on('end', () => ok(d ? JSON.parse(d) : {})); });
  const uidOf = (req) => tokens.get((req.headers.authorization || '').replace(/^Bearer /, ''));

  const server = http.createServer(async (req, res) => {
    try {
      const url = new URL(req.url, 'http://x');
      if (req.method === 'OPTIONS') return send(res, 204, '', 'text/plain');
      if (url.pathname.startsWith('/auth/v1/')) {
        const ep = url.pathname.slice(9);
        const b = req.method === 'GET' ? {} : await body(req);
        if (ep === 'signup') {
          const exists = (await db.query('select 1 from auth.users where lower(email)=lower($1)', [b.email])).rows.length;
          if (exists) return send(res, 422, { msg: 'User already registered', error_code: 'user_already_exists' });
          if (!b.password || b.password.length < 6) return send(res, 422, { msg: 'Password should be at least 6 characters.' });
          const id = randomUUID();
          await db.query('insert into auth.users(id,email,encrypted_password,email_confirmed_at,raw_user_meta_data) values ($1,lower($2),$3,now(),$4)',
            [id, b.email, hash(b.password), JSON.stringify(b.data || {})]);
          return send(res, 200, await session(id));
        }
        if (ep === 'token') {
          if (url.searchParams.get('grant_type') === 'refresh_token') {
            const uid = refresh.get(b.refresh_token);
            if (!uid) return send(res, 400, { error: 'invalid_grant', error_description: 'Invalid Refresh Token' });
            return send(res, 200, await session(uid));
          }
          const u = (await db.query('select id from auth.users where lower(email)=lower($1) and encrypted_password=$2', [b.email, hash(b.password || '')])).rows[0];
          if (!u) return send(res, 400, { error: 'invalid_grant', error_description: 'Invalid login credentials' });
          return send(res, 200, await session(u.id));
        }
        const uid = uidOf(req);
        if (ep === 'user') {
          if (!uid) return send(res, 401, { msg: 'Invalid JWT' });
          if (req.method === 'PUT' && b.password) await db.query('update auth.users set encrypted_password=$2 where id=$1', [uid, hash(b.password)]);
          if (req.method === 'PUT' && b.data) await db.query('update auth.users set raw_user_meta_data=$2 where id=$1', [uid, JSON.stringify(b.data)]);
          return send(res, 200, (await db.query('select id, email, raw_user_meta_data as user_metadata from auth.users where id=$1', [uid])).rows[0]);
        }
        if (ep === 'logout') return send(res, 204, '', 'text/plain');
        if (ep === 'recover') return send(res, 200, {});
        return send(res, 404, { msg: 'not found' });
      }
      if (url.pathname.startsWith('/rest/v1/rpc/')) {
        const fn = url.pathname.slice(13);
        const b = await body(req);
        const uid = uidOf(req) || null;
        const allowed = { tipo_api: ['sid', 'act', 'p'], tipo_toko_saya: [], tipo_buat_toko: ['nama'], tipo_gabung: ['kode'] };
        if (!allowed[fn]) return send(res, 404, { code: 'PGRST202', message: 'Could not find the function' });
        const args = allowed[fn];
        const casts = { sid: '::uuid', p: '::jsonb' };
        const sql = `select ${fn}(${args.map((a, i) => `${a} => $${i + 1}${casts[a] || ''}`).join(', ')}) as r`;
        const params = args.map((a) => (a === 'p' ? JSON.stringify(b[a] ?? {}) : b[a]));
        try {
          const rows = await serial(() => asUser(db, uid, sql, params));
          return send(res, 200, rows[0].r);
        } catch (e) {
          return send(res, 400, { code: e.code || 'P0001', message: e.message, details: null, hint: null });
        }
      }
      // static files
      let p = normalize(decodeURIComponent(url.pathname)).replace(/^\/+/, '') || 'index.html';
      if (p.startsWith('..') || p.startsWith('node_modules') || p.startsWith('test')) return send(res, 404, 'nf', 'text/plain');
      if (p === 'config.js') return send(res, 200, `window.TIPO_CONFIG={url:location.origin,anonKey:'test-anon-key'};`, 'text/javascript');
      const data = await readFile(join(ROOT, p)).catch(() => null);
      if (!data) return send(res, 404, 'Not found', 'text/plain');
      res.writeHead(200, { 'content-type': TYPES[extname(p)] || 'application/octet-stream', 'cache-control': 'no-store' });
      res.end(data);
    } catch (e) {
      send(res, 500, { message: String(e) });
    }
  });
  await new Promise((ok) => server.listen(port, ok));
  return { server, db, url: `http://localhost:${port}`, close: () => new Promise((ok) => server.close(ok)) };
}

if (process.argv[1] && process.argv[1].endsWith('server.mjs')) {
  const s = await startServer(Number(process.argv[2] || 8787));
  console.log('Tipo test server on', s.url);
}
