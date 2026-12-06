# Tipo — Install Guide

Tipo is a point-of-sale, inventory, receivables and payables app for many shops. It is a single `index.html` (plain HTML/CSS/JS, installable as a PWA) and a Supabase backend (Postgres + Auth). You don't need a build step or a server of your own.

## Files

| File | Purpose |
|---|---|
| `index.html` | The whole app (UI, offline queue, printing) |
| `config.js` | Your Supabase URL and anon key |
| `schema.sql` | Database tables, security and functions (safe to run again) |
| `manifest.webmanifest`, `sw.js`, `icons/` | PWA: install to home screen, offline app shell |
| `test/` | SQL tests (PGlite) and UI tests (Playwright) — optional, not needed in production |

## 1. Create a Supabase project

1. Go to <https://supabase.com>, sign in, and click **New project**.
2. Pick a name, a strong database password and a region close to your shops (e.g. Singapore for Indonesia).
3. Wait until the project is ready.

## 2. Run the SQL

1. Open **SQL Editor → New query**.
2. Paste the entire contents of `schema.sql` and click **Run**.
3. It should finish with "Success. No rows returned". You can run it again at any time (for example after an update). It never deletes data.

What it does:
- Creates the 20 tables (`stores`, `members`, `items`, `sales`, …).
- Enables **Row Level Security on every table with no policies**, and revokes table access from `anon`/`authenticated`. Browsers cannot read or write any table directly.
- Creates the only four functions the app may call: `tipo_api`, `tipo_toko_saya`, `tipo_buat_toko`, `tipo_gabung`. They are `SECURITY DEFINER`, check membership and role on every call, and take a per-shop advisory lock for every write.

## 3. Enable "Confirm email" (important)

**Authentication → Sign In / Providers → Email → enable "Confirm email".**

Staff are invited by email address. When someone logs in, Tipo automatically adds them to every shop that invited their email. If email confirmation is off, anyone could register with a staff member's address and join the shop. The function also refuses to claim invites for unconfirmed emails, but the setting must be on.

Recommended too:
- **Authentication → URL Configuration → Site URL**: set it to your hosting URL (step 5) so confirmation and password-reset links open your app.
- Optionally set up custom SMTP (**Authentication → Emails**) so emails come from your own domain and are not rate-limited.

## 4. Fill in config.js

In **Project Settings → API** (or **Data API**) copy:
- **Project URL** → `url`
- **anon / public** key (or the **publishable** key) → `anonKey`

```js
window.TIPO_CONFIG = {
  url: 'https://abcdefghijkl.supabase.co',
  anonKey: 'eyJhbGciOi...',
};
```

Never put the `service_role` / secret key in `config.js`.

## 5. Upload to hosting

Upload `index.html`, `config.js`, `manifest.webmanifest`, `sw.js` and the `icons/` folder to any static hosting with **HTTPS** (required for the PWA, camera scanning, Web Bluetooth and WebUSB). Some options:
- **Netlify / Cloudflare Pages / Vercel**: drag and drop the folder.
- **GitHub Pages**: push the files to a repository and enable Pages.
- Any web host (cPanel etc.): upload to `public_html`.

Open the URL, **Sign up**, create your shop, and follow the starter checklist (shop details → add items → first sale). On phones use "Add to Home screen" / "Install app".

## Daily use, in short

- **Staff**: Settings → Staff and PIN → invite by email (or create a one-time invite code). Choose the permissions. The staff member signs up with that email, confirms it, logs in and lands in your shop.
- **PIN**: each user can set a 4–6 digit PIN and lock the app with 🔒 on a shared cashier device.
- **Offline**: sales, payments, expenses, purchases and stock movements made without internet are queued on the device and sent automatically when back online (each has an idempotency key, so nothing is recorded twice). The badge at the top shows pending items. Item, customer and supplier lists are cached for offline use.
- **Printing** (Settings → Shop and Printer):
  - *Continuous form 9.5 × 5.5 in*: in the print dialog choose the paper size 9.5 × 5.5 in (create a custom size in the printer driver if needed) and margins **None**. "Save as PDF" gives the same layout.
  - *JPG / WhatsApp*: same design as the form, shared with the phone's share sheet or downloaded.
  - *Thermal 58/80 mm*: connect via Bluetooth or USB (Chrome/Edge on Android, Windows, macOS, ChromeOS). iPhone/iPad browsers do not support Web Bluetooth/WebUSB; use the form/JPG or browser printing there.
  - *Continuous form 9.5 inch (80 columns)*: sends plain text plus a form feed to a dot-matrix printer over USB/Bluetooth.
- **Import items**: Warehouse → Item Data → Import. Download the CSV or Excel template first. Excel support loads a small library from the internet the first time; CSV always works offline.
- **Backup**: Settings → Data Backup downloads one JSON file. Restore (owner only) replaces the shop's data with that file.

## Updating

Replace the files on your hosting and run the newest `schema.sql` again. Users get the new version on their next online visit (the service worker is network-first).

## Running the tests (optional, for developers)

```bash
npm install @electric-sql/pglite playwright pdf-lib
node --test test/sql.test.mjs        # schema runs twice, full flow, isolation, locking
node --test test/e2e.test.mjs        # UI flows against a local Supabase emulator
node test/server.mjs 8787            # try the app locally at http://localhost:8787
```

`test/server.mjs` emulates Supabase Auth and RPC on top of PGlite running the real `schema.sql`, so the UI tests exercise the same SQL as production.

## Security model, summarised

- The browser holds only the public anon key and the user's session token.
- Every table: RLS on, no policies, no grants → direct `select/insert/update/delete` fail with "permission denied".
- `tipo_api(sid, act, p)` loads the caller's membership for `sid` from `auth.uid()`. Non-members get "You are not a member of this shop". Each action then checks the member's role/permissions (owner = everything; staff = the permissions ticked by the owner). Every query filters by `store_id = sid`, so IDs from another shop are "not found".
- All writes are serialised per shop with `pg_advisory_xact_lock`, which keeps receipt numbers and stock consistent. Reads take no lock.
- Important changes are written to `audit` (who, when, what) and visible in Settings → Shifts and Activity.
