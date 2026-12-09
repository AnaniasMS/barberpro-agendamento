# BarberPro — versão externa (fora do Muse)
Ícone do app: poste de barbeiro dourado com tesoura e navalha.
Página do cliente sem botão Painel.

Standalone, deployable version of BarberPro so the client booking link opens
in a **common browser** and bookings land **directly in the Agenda**.

> Status: **preparation only — nothing has been published, deployed or
> shared.** No Supabase project exists yet, no credentials exist, and the
> domain is still unknown. The placeholders below must be swapped before
> anything goes live.

## What this is

- **Frontend:** plain static HTML/CSS/JS in `frontend/` — no build step.
  Deploy it to any static host (Netlify, Vercel, GitHub Pages, Hostinger
  static hosting, etc.). It talks to Supabase from the browser.
- **Backend / database:** Supabase (Postgres + Auth + RPC). All rules live
  in `supabase/schema.sql`. No server code of your own to run.
- **Public booking:** `https://<your-domain>/?agendar=barberpro-1`
  (the same `?agendar=<slug>` format as before). Anonymous visitors can
  only book through the `get_booking_page` / `book_appointment` RPCs —
  they cannot read client names, phones, finances or the panel.
- **Owner panel:** the same site, with no query string. Login with a
  Supabase Auth email/password (see §3). It shows MRR, the shop's Agenda,
  clients, services, barbers and the booking link, with a Copy link and a
  WhatsApp share button.

Features preserved from the Muse version:

| Feature | Where |
|---|---|
| Owner view with MRR, shop signup, Starter R$49 / Pro R$99 / Premium R$199, trial | Panel (`frontend/app.js` → `renderPanel`); plans/prices in `shops.monthly_price_cents` (4900 / 9900 / 19900) |
| Per-shop agenda, clients, team, services, finance | Tables in `supabase/schema.sql`; panel lists them |
| Client link `?agendar=<slug>` | Public page (`renderBooking`) |
| Client picks service, barber, day, free time; confirms with name + WhatsApp | Public page |
| Booking lands in Agenda marked “Veio do link”, client auto-registered | `book_appointment()` sets `source='online'`; panel renders it as “Veio do link”; client upsert by shop + phone |
| Occupied times disappear; duplicates refused | `slotsFor()` hides taken slots; RPC re-checks; `UNIQUE (shop_id, barber_name, date, time)` on `appointments` |
| PWA install support (manifest, full-screen, dark theme) | `frontend/manifest.webmanifest`, `display:"standalone"`, dark theme in `styles.css` |

Seed data preserved (in `supabase/seed.sql`):

- Shop: **BarberPro**, Floresta do Sul, slug `barberpro-1`, plan starter,
  status trial, owner Matias, phone `18 998148364`, email
  `ananias-matias@hotmail.com`, R$49/mês.
- Service: **Corte Social**, R$35, 30 min, category Corte.
- Barber: **Barbeiro Teste**, specialty Corte.
- Test booking: **2026-12-10 (Thursday) 10:00**, client **Cliente Teste**
  (`18999999999`), source `online`, status `agendado`.

## Files

```text
barberpro-external/
├── README.md                  ← this file
├── supabase/
│   ├── schema.sql             ← tables, indexes, RLS, RPCs (run first)
│   └── seed.sql               ← shop + test service/barber/booking (run second)
└── frontend/
    ├── index.html             ← panel + public booking (one page, query-routed)
    ├── app.js                 ← all logic (Supabase client, booking, panel)
    ├── config.js              ← SUPABASE_URL / ANON KEY / CANONICAL_BASE (swap me)
    ├── styles.css
    ├── manifest.webmanifest   ← PWA (add 192/512 px icons later if wanted)
    ├── netlify.toml           ← optional, Netlify static deploy
    └── vercel.json            ← optional, Vercel static deploy
```

## §1 — Create the NEW Supabase project (user does this, ~5 min)

1. Go to https://supabase.com/dashboard and sign in (or create a free account).
2. **New project** → name it `barberpro` → set a strong database password
   (save it in your password manager; Muse must never be sent it in chat) →
   choose a region close to Brazil (e.g. **South America (São Paulo)**) →
   Create project. Wait until it says the project is ready.
3. In the project, go to **Settings → API** and copy:
   - **Project URL** — e.g. `https://abcdefghijklm.supabase.co`
   - **anon public key** — the long `eyJ…` key labelled `anon` / `public`.
   - Never copy or share the **`service_role` key** — it bypasses all
     security and must never go in the frontend.
4. Go to **Authentication → Sign-in / Providers** and confirm **Email** is
   enabled (it is by default). Leave “Confirm email” ON for the owner
   account, or turn it off only for the first test login — your call.

> Blocked until this is done: there is no project, no URL and no anon key
> yet. `frontend/config.js` still has `YOUR-PROJECT-REF` /
> `YOUR-ANON-PUBLIC-KEY` placeholders on purpose.

## §2 — Run the SQL (schema, then seed)

In the new project: **SQL Editor → New query**.

1. Paste the whole of `supabase/schema.sql` → **Run**. It should report
   success. If a policy/function already exists from a re-run, the script
   uses `IF NOT EXISTS` / `CREATE OR REPLACE`, so re-running is safe.
2. Paste the whole of `supabase/seed.sql` → **Run**.
3. Verify (still in SQL Editor):
   ```sql
   select * from public.shops;          -- expect 1: barberpro-1, trial
   select * from public.services;       -- expect 1: Corte Social, 3500
   select * from public.barbers;        -- expect 1: Barbeiro Teste
   select * from public.clients;        -- expect 1: Cliente Teste
   select * from public.appointments;   -- expect 1: 2026-12-10 10:00, online
   select * from public.get_booking_page('barberpro-1');
   -- expect found=true, 1 service, 1 barber, taken=[{date:'2026-12-10', time:'10:00'}]
   ```

## §3 — Create the owner login and link the shop

1. **Authentication → Users → Add user** → email
   `ananias-matias@hotmail.com` (or the owner's real login email) → set a
   password → Create. If email confirmation is on, confirm it (check the
   inbox) or use “Auto Confirm User” in the user row menu.
2. Copy that user's **UID** (click the user row → UID).
3. In **SQL Editor**, run:
   ```sql
   update public.shops
   set owner_id = '<paste-the-uid-here>'
   where booking_slug = 'barberpro-1';
   ```
   Until this is done, the panel will say “Nenhuma loja ligada a este
   login” — that is expected, not a bug. Other shops created later need
   their own `owner_id` the same way (or a signup flow — not in this v1).

## §4 — Configure the frontend

Edit `frontend/config.js` (only file with secrets/config):

```js
SUPABASE_URL: "https://<your-project-ref>.supabase.co",
SUPABASE_ANON_KEY: "<the anon public key from §1 step 3>",
CANONICAL_BASE: "https://<your-domain>",   // no trailing slash; placeholder for now
```

- `CANONICAL_BASE` is **only** used to display/copy the booking link in
  the panel. The page itself works from whatever domain it is served on.
- If you do not have a domain yet, leave the placeholder
  `https://barberpro.example.com` — the panel will show that as the link
  text, so swap it before sharing the link with clients.

## §5 — Deploy the frontend (pick one host)

The frontend is static — publish the `frontend/` folder as-is. No build.

**Option A — Netlify (simplest, free tier):**
1. https://app.netlify.com → Add new site → Import an existing project
   (or drag-and-drop the `frontend/` folder onto the Sites page).
2. Publish directory: `frontend`. No build command.
3. You get a `https://<name>.netlify.app` address. Test
   `https://<name>.netlify.app/?agendar=barberpro-1` in a normal browser.

**Option B — Vercel:**
1. https://vercel.com → Add New → Project → import the repo/folder.
2. Framework preset: **Other**. Root directory: `frontend/`.
3. Deploy; test the `https://<name>.vercel.app/?agendar=barberpro-1` URL.

**Option C — Hostinger / any cPanel static hosting:**
Upload the contents of `frontend/` to `public_html/` (or the domain's
document root) via File Manager / FTP. No build, no Node on the server.

**Option D — GitHub Pages (chosen by the user):**
1. Create a GitHub repo (e.g. `barberpro`) and push this whole
   `barberpro-external/` folder to the `main` branch.
2. In the repo: **Settings → Pages → Build and deployment → Source:
   GitHub Actions**. The workflow in
   `.github/workflows/deploy-pages.yml` (already included) publishes
   only the `frontend/` folder on every push to `main`. No build step.
3. After the first run finishes, the site is live at
   `https://<seu-usuario>.github.io/barberpro/` — test
   `https://<seu-usuario>.github.io/barberpro/?agendar=barberpro-1`
   in a normal browser. Note: the booking link keeps working from
   that address; `CANONICAL_BASE` in `config.js` should be set to it
   until your own domain is connected.
4. To use your own domain with GitHub Pages: repo **Settings → Pages →
   Custom domain**, type the domain, save, then add the DNS records
   GitHub shows you (usually 4 A records + 1 CNAME for `www`), and
   wait for HTTPS to be enforced.

After deploy, set `CANONICAL_BASE` in `config.js` to the deployed address
(or your domain, once connected — see §6), re-upload `config.js`, and
re-test.

## §6 — Connect your domain (still unknown — blocked on the user's domain)

1. In your domain registrar / DNS panel, point the domain (or a subdomain
   such as `app.<domain>` or `agendar.<domain>`) at the host from §5:
   - Netlify: add the domain under Site settings → Domain management →
     Add a domain, then add the CNAME/A records Netlify shows you.
   - Vercel: Project → Settings → Domains → add the domain, then add the
     records Vercel shows you.
   - Hostinger: the domain is usually already attached to the hosting plan;
     point it at `public_html/`.
   - GitHub Pages: repo Settings → Pages → Custom domain, then add the
     A/CNAME records GitHub shows you; GitHub issues the HTTPS
     certificate automatically.
2. Wait for DNS + the host's automatic HTTPS certificate (usually minutes
   to a few hours). The booking page must be served over HTTPS, or browsers
   will block it and Supabase calls may fail.
3. Set `CANONICAL_BASE` to `https://<your-domain>` and re-deploy/re-upload
   `config.js`.

**Still needed from the user:** the domain name itself, and which host
account (§5) the domain lives on. Nothing in §6 can be done without those.

## §7 — Test end-to-end (in a common browser, not in Muse)

1. Open `https://<your-domain>/?agendar=barberpro-1` in Chrome on a phone
   and on desktop (private/incognito window is a good check — it must work
   logged out).
2. Confirm: shop “BarberPro, de Floresta do Sul”, service Corte Social
   R$35 / 30 min, barber Barbeiro Teste, and **10:00 on 2026-12-10 is NOT
   offered** (already taken by the test booking).
3. Book a new slot (e.g. 2026-12-10 11:00, name “Teste Navegador”,
   WhatsApp `18999999999`) → expect “Agendamento confirmado”.
4. Log into the panel (no query string) with the §3 owner login → Agenda
   must show the new booking with **“Veio do link”**, status `agendado`,
   and the client auto-registered under Clientes.
5. Try booking the **same** barber/date/time again → expect
   “Esse horário já está ocupado.” (duplicate refusal).
6. Delete the test bookings afterwards if you want a clean Agenda
   (panel → Agenda, or SQL: `delete from appointments where client_name like 'Teste%';`).

## Security notes

- The anon key is **public by design** — it is safe in the frontend — but
  only because RLS + the RPCs limit what anon can do. Never put the
  `service_role` key in `config.js` or in the repo.
- Anon can read enabled shops/services/barbers and call the two booking
  RPCs. It **cannot** read clients, appointments, transactions or owner
  emails — those are owner-only (authenticated + `owner_id`).
- The RPCs are `SECURITY DEFINER`: they run with the database owner's
  rights, so keep them as the only write path for anonymous booking.
  Do not add an anon INSERT policy on `appointments`/`clients`.
- If you add real shops later, give each its own `owner_id` and keep
  `booking_enabled=false` until the shop is ready to receive bookings.

## What is still blocked

- [ ] **Supabase project creation** — user to create (or approve creating)
  a new project; no credentials exist yet.
- [ ] **Domain** — unknown; `CANONICAL_BASE` is a placeholder.
- [ ] **Frontend host account** — Netlify / Vercel / Hostinger account
  not yet chosen or connected.
- [ ] **Owner login** — Supabase Auth user + `owner_id` link (§3).
- [ ] **Live test in a common browser** — cannot be done until §1–§5
  are complete.
- [ ] **Real shop data** — test data only; replace Corte Social /
  Barbeiro Teste / Cliente Teste with real data when ready (or delete
  the test booking after §7).

## Local verification done for this preparation

- `node --check frontend/app.js` and `frontend/config.js` — syntax OK.
- `manifest.webmanifest` and `vercel.json` — valid JSON.
- Frontend served locally with `python3 -m http.server`: `index.html`,
  `app.js`, `config.js`, `manifest.webmanifest` all returned HTTP 200.
- Both SQL files parsed successfully with `sql-formatter -l postgresql`
  (exit 0); parentheses balance once comments are stripped.
- SQL **not** executed against a live Supabase project (none exists yet),
  so run §2 and its verification queries as the first live check.
  The booking flow (RPC validation, duplicate guard, auto-registration)
  is therefore code-reviewed, not live-tested.
- No Muse artifact files were read, copied or edited; this codebase was
  rebuilt from the spec in this README.

<!-- Deploy: nova execução após erro transitório 'No artifacts named github-pages' em 2026-12-09 -->

