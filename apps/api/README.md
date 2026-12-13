# @viafast/api — Backend Foundation, Authentication & Student Transport API (Phases 3–5)

Node.js + TypeScript + **Fastify** backend for the ViaFast campus-transport platform,
built on the **Prisma 7** / PostgreSQL foundation from Phase 3. Phase 4 added a
runnable, tested HTTP server with **secure authentication and an authorization
foundation**; Phase 5 adds the first real transport-domain surface: the **Student
read API**, served from live PostgreSQL rows through Prisma.

> **Scope — backend foundation, auth, and the Student surface ONLY.**
> Implemented: `GET /health`, `POST /api/v1/auth/login`, `POST /api/v1/auth/refresh`,
> `POST /api/v1/auth/logout`, `GET /api/v1/me`, the Student endpoints
> `GET /api/v1/me/ride`, `GET /api/v1/me/ride/history` (alias `GET /api/v1/me/trips`),
> `GET /api/v1/me/notifications`, and the guardian authorization foundation
> `GET /api/v1/me/children` (PARENT).
> Intentionally **NOT** here yet: child-scoped Parent ride/history/fees endpoints,
> admin guardian-link management, Driver endpoints, route/vehicle/fee/
> incident administration, WebSockets, GPS-provider integration, push notifications,
> and any Flutter/React client wiring. The React admin (`/src`) and the Flutter app
> (`/apps/mobile`) are **untouched**.

Contracts: [`docs/architecture/api-contract.md`](../../docs/architecture/api-contract.md),
[`domain-model.md`](../../docs/architecture/domain-model.md),
[`architecture-decisions.md`](../../docs/architecture/architecture-decisions.md).

---

## Stack & versions (pinned, mutually compatible)

| Tool | Version | Note |
|---|---|---|
| Node.js | `>=20.19` (developed on v25.x) | Prisma 7 engine requirement. |
| `fastify` | **^5.12.7** | HTTP framework. |
| `@fastify/cors` · `@fastify/helmet` · `@fastify/rate-limit` | ^11.3.1 · ^13.1.2 · ^11.2.1 | All target Fastify 5. |
| `fastify-plugin` | ^5.1.0 | Root-instance decorations (`app.prisma`). |
| `jose` | ^6.2.12 | HS256 JWT sign/verify (no native deps). |
| `@node-rs/argon2` | ^2.2.2 | Argon2id; N-API prebuilt binary (no node-gyp). |
| `zod` | ^3.25.76 | Env + request validation. |
| `prisma` / `@prisma/client` / `@prisma/adapter-pg` | **7.10.0** | Pinned. `latest` points at an 8.0 RC — do **not** float. |
| `vitest` | ^4.1.11 | Tests via `app.inject()` (no real sockets). |
| TypeScript | ~5.8 | ESM (`"type": "module"`), `strict`. |

Prisma 7 notes (unchanged from Phase 3): config lives in **`prisma7.config.ts`**; the
generator is **`prisma-client`** emitting to **`generated/prisma/`** (git-ignored);
`.env` is loaded via `import "dotenv/config"`; the client needs the **`PrismaPg`** adapter.

---

## Quick start

```bash
cd apps/api
npm install                     # pinned toolchain
cp .env.example .env            # edit with YOUR local dev DB + a secret (never committed)
npm run prisma:generate         # generate generated/prisma (ESM client)
npm run prisma:migrate:deploy   # apply committed migrations to viafast_dev (non-destructive)

npm run provision:dev-user      # create the first login account (interactive, dev-only)
npm run dev                     # start with reload  → http://127.0.0.1:8080
# or:  npm start                # start once
```

To exercise the **Student** endpoints by hand you also need a Student that can log in and
has a ride *today*. `prisma/seed.ts` cannot supply one (every seeded `passwordHash` is
NULL, and its trips are dated 2026-03-02), so use the dedicated synthetic fixture:

```bash
# Preferred: supply the fixture password for this command only (never commit it):
VIAFAST_DEV_STUDENT_PASSWORD='your-local-only-password' npm run provision:dev-student
```

The CLI also loads `apps/api/.env`, but do **not** leave `VIAFAST_DEV_STUDENT_PASSWORD`
set there while running `npm test`: the test suite loads that file, and dev-provisioning
test 19 asserts the variable is absent from the test process. The one-command form above
avoids that conflict.

That creates `dev.student@viafast.test` (student number `DEV-STU-0001`) with an ACTIVE
assignment, today's inbound + return trips, one boarding event and one notification. See
[Development Student fixture](#development-student-fixture-manual-api-testing) below.

Smoke check:

```bash
curl -s http://127.0.0.1:8080/health
# {"status":"ok","database":"up","uptimeSeconds":N}

curl -s -X POST http://127.0.0.1:8080/api/v1/auth/login \
  -H 'content-type: application/json' \
  -d '{"identifier":"you@campus.edu","password":"<your-password>"}'
```

---

## Commands

| Command | What it does |
|---|---|
| `npm run dev` | `tsx watch src/server.ts` — dev server with reload. |
| `npm start` | `tsx src/server.ts` — run once. |
| `npm test` | `vitest run` — full suite (last verified: 135 tests) against an isolated **`viafast_test`** DB. |
| `npm run test:watch` | `vitest` in watch mode. |
| `npm run provision:dev-user` | Interactive, **development-only** user provisioning CLI. |
| `npm run provision:dev-student` | Idempotent, **development-only** synthetic Student + current-day ride fixture. |
| `npm run typecheck` | `tsc --noEmit` over `src`, `scripts`, `test`, `prisma`. |
| `npm run prisma:validate` / `:generate` | Validate schema / regenerate client. |
| `npm run prisma:migrate:dev` / `:deploy` | Create+apply / apply committed migrations. |
| `npm run db:seed` | Idempotent synthetic dev seed (Phase 3). |

No linter is configured for this package, so `typecheck` + `test` are the gates.

---

## Configuration

All settings are read from the environment, validated **at startup** by
[`src/config/env.ts`](./src/config/env.ts) with Zod, and documented in
[`.env.example`](./.env.example). The process refuses to boot on invalid config.

| Variable | Required | Default | Notes |
|---|---|---|---|
| `NODE_ENV` | – | `development` | `test` **requires** a DB name containing `test`. |
| `HOST` / `PORT` | – | `127.0.0.1` / `8080` | Bind least-privilege by default. |
| `LOG_LEVEL` | – | `info` | pino level. |
| `DATABASE_URL` | **yes** | – | `postgresql://…`. Never exposed via API/logs. |
| `ACCESS_TOKEN_SECRET` | **prod** | *(ephemeral in dev/test)* | HS256 key, **≥32 chars in every environment**; placeholders refused in prod; never falls back in prod. |
| `ACCESS_TOKEN_TTL` | – | `15m` | Must be 60s–1h. |
| `REFRESH_TOKEN_TTL` | – | `30d` | Must exceed access TTL; ≤90d. |
| `TOKEN_ISSUER` / `TOKEN_AUDIENCE` | – | `viafast-api` / `viafast-clients` | Validated on every request. |
| `CORS_ALLOWED_ORIGINS` | **prod** | *(dev: loopback allowlist; test: off)* | Comma-separated **exact** origins; `*` forbidden in **every** environment; explicit `""` ⇒ CORS off. |
| `TRUST_PROXY` | – | `false` | `false` = direct connections, forwarded headers ignored. Otherwise an allowlist of exact proxy IPs / CIDRs / named ranges. `true` and hop counts are **refused**. |
| `AUTH_RATE_LIMIT_MAX` / `_WINDOW` | – | `10` / `5m` | Independent strict limiters for login and refresh, keyed by client IP. The global limit is fixed at 300/min; `/health` is exempt. |
| `VIAFAST_DEV_STUDENT_PASSWORD` | *for `provision:dev-student`* | – | Read **only** by that script; the API never reads it. No default exists. Keep it unset while running tests. |
| `LOCATION_RETENTION_DAYS` | – | *(example: `90`)* | **Inert:** present in `.env.example` but absent from the runtime env schema; no retention job exists. |

**Secrets.** In production a missing, blank, too-short or known-placeholder
`ACCESS_TOKEN_SECRET` aborts startup — production **never** falls back to a generated key.
The **32-character (256-bit) minimum is enforced in every environment**, because a shorter
key cannot sign HS256 at all and failing at startup is clearer than an opaque error on the
first login. In dev/test an *unset* secret generates an **ephemeral random** key (warned,
never printed) so tokens simply don't survive a restart — there is **no** hard-coded
fallback secret. Setting the variable to `""` or whitespace is refused as a configuration
mistake; remove the line entirely to opt into the ephemeral fallback. Surrounding
whitespace is trimmed so a stray newline cannot silently change the key material.

The same validated key signs **and** verifies every access token. Startup errors report
only the offending *length*, never the value, and the key is never logged or returned by
the API. Generate one with:

```bash
node -e "console.log(require('crypto').randomBytes(48).toString('base64url'))"
```

That prints to your terminal only — paste it into your local `.env` (git-ignored). Never
commit it, paste it into a ticket, or log it, and use a different key per environment.
Rotating the key invalidates outstanding access tokens; clients recover through
`/auth/refresh`, whose opaque refresh tokens are not signed with this key.

**CORS.** `CORS_ALLOWED_ORIGINS` is a comma-separated list of **exact** origins in
`scheme://host[:port]` form. Entries are compared byte-for-byte with the browser's `Origin`
header, so a trailing slash, path, query, fragment, embedded credentials, non-HTTP scheme,
internal whitespace or glob (`https://*.example.edu`) is **rejected at startup** instead of
silently never matching. `*` is refused in **every** environment, not just production:
`@fastify/cors` collapses an allowlist array containing `*` into the literal string `*`,
which it then returns for *any* request origin — a dev wildcard would be a fully permissive
policy, not a convenience.

| `CORS_ALLOWED_ORIGINS` | `development` | `test` | `production` |
|---|---|---|---|
| unset | loopback allowlist (below) | disabled | **startup aborts** |
| `""` (explicit) | disabled | disabled | **startup aborts** |
| explicit list | that list | that list | that list, ≥1 origin required |

The development default is `http://localhost:3000`, `http://127.0.0.1:3000`,
`http://localhost:5173`, `http://127.0.0.1:5173` — the React app's `vite --port=3000` plus
Vite's own default port, in both hostname spellings (a browser treats `localhost` and
`127.0.0.1` as *different* origins). It is a narrow explicit allowlist, not a permissive
fallback, and production never uses it.

Credentialed CORS is **off** (`credentials: false`): authentication travels in an
`Authorization: Bearer` header and the refresh token in a JSON body, so no cookie, HTTP-auth
or TLS-client-certificate channel needs `Access-Control-Allow-Credentials`. `authorization`
remains in `allowedHeaders`, so bearer requests still pass preflight. An empty allowlist
sets `origin: false`, which disables CORS *and* preflight rather than falling back to `*`.
The policy is built by the pure, exported `buildCorsOptions()` in
[`src/plugins/security.ts`](./src/plugins/security.ts) and logged once at startup — the
origins and whether the signing key is ephemeral, never the key itself.

**Proxy trust and client IP.** `@fastify/rate-limit`'s default key generator is
`normalizeIP(req.ip)`, so **whatever Fastify resolves as `req.ip` *is* the rate-limit
identity**. `TRUST_PROXY` is the trust boundary for that resolution:

| `TRUST_PROXY` | Forwarded headers | `req.ip` resolves to |
|---|---|---|
| `false` *(default)* | **ignored entirely** | the socket peer |
| exact IPs / CIDRs / named ranges | believed **only from those peers** | the right-most **untrusted** address in `X-Forwarded-For` |
| `true` | — | **startup aborts** |
| a hop count (`1`, `2`, …) | — | **startup aborts** |

`true` is refused because Fastify maps it to "trust every peer", which makes `req.ip` the
*left-most* `X-Forwarded-For` entry — i.e. entirely client-chosen. Any caller could then
mint a fresh identity per request and the 10-per-5-minute credential-route IP limit would be
worthless. Hop counts are refused for the same reason: they cannot verify the immediate
peer, so a directly-connected client can supply enough hops to spoof its address.

Accepted allowlist entries are exact IPv4/IPv6 addresses, CIDR ranges (prefix `1..32` for
IPv4, `1..128` for IPv6), and `@fastify/proxy-addr`'s named ranges `loopback`
(`127.0.0.1/8`, `::1/128`), `linklocal`, `uniquelocal` (`10/8`, `172.16/12`, `192.168/16`,
`fc00::/7`). Names are case-normalised because the library matches them case-sensitively.
Hostnames, wildcards, `/0` (which would trust everything) and netmask notation are refused
at startup. The boundary is parsed by the pure, exported `parseTrustedProxies()` in
[`src/config/env.ts`](./src/config/env.ts).

Resolution walks outward from the socket peer and **stops at the first untrusted address**,
so a client that prepends a fake entry (`X-Forwarded-For: fake, real`) is still identified
as `real`. Only `X-Forwarded-For` participates in IP resolution; `X-Real-IP`, `X-Client-IP`,
`Forwarded`, `X-Forwarded` and `CF-Connecting-IP` are never read. `X-Forwarded-Host` and
`X-Forwarded-Proto` are likewise believed only from a trusted peer.

**Current deployment: no proxy.** Nothing in this repository runs a reverse proxy — the
only compose file is the legacy `backend/docker-compose.yml`, which defines just Postgres.
`apps/api` is started directly (`tsx src/server.ts`) and binds `127.0.0.1:8080`. The
default `TRUST_PROXY="false"` is therefore the *correct* configuration today, not a
placeholder: it keeps the identity unspoofable and needs no infrastructure that does not
exist.

**If a proxy is added later**, three things are required, and the API cannot enforce them:

1. Set `TRUST_PROXY` to the proxy's exact address(es) — e.g. `127.0.0.1` for a same-host
   nginx, or the proxy subnet. Never `true`.
2. The proxy must **overwrite** any client-supplied `X-Forwarded-For` rather than append to
   it (nginx: `proxy_set_header X-Forwarded-For $remote_addr;`, *not*
   `$proxy_add_x_forwarded_for`). Appending lets a client prepend entries; resolution still
   picks the right-most untrusted address, but overwriting removes the ambiguity entirely.
3. The API must **not be directly reachable** by clients — bind it to loopback or a private
   interface and firewall the port. If a client can bypass the proxy and connect directly,
   its socket peer is untrusted and forwarded headers are ignored, which is safe but means
   that client is identified by its own address.

With no proxy configured, all clients behind one *do* share a single bucket (the proxy's
address). That is the honest trade-off of the secure default: it over-limits rather than
allowing spoofing. Configuring the allowlist is what separates clients again.

---

## Architecture / layout

```
apps/api/
├─ src/
│  ├─ app.ts                 # buildApp() factory — plugins + routes (no listen)
│  ├─ server.ts              # process entry — validates env, binds port, graceful shutdown
│  ├─ config/env.ts          # typed env + startup validation (prod/test guards)
│  ├─ plugins/               # prisma, request-id, security (helmet/cors/rate-limit), error-handler
│  ├─ common/auth-context.ts # AuthenticatedUser + Fastify request.user typing
│  ├─ common/pagination.ts   # opaque keyset cursors + {data,page} envelope (§1.5)
│  ├─ common/time.ts         # campus-zone service date, @db.Date / @db.Time rendering
│  ├─ errors/app-error.ts    # ErrorCode ↔ HTTP envelope (§1.4)
│  ├─ security/              # password (argon2id), tokens (jose JWT + opaque refresh), guards
│  ├─ validation/validate.ts # Zod → VALIDATION_FAILED envelope
│  ├─ dev/provision-dev-student.ts # synthetic dev Student fixture (library; no side effects on import)
│  └─ modules/
│     ├─ auth/               # schemas, refresh-token repository, service, routes
│     ├─ users/              # users.service (safe principal), me.routes
│     ├─ student/            # schemas, service (read models), routes — Phase 5
│     └─ health/             # health.routes
├─ scripts/provision-dev-user.ts
├─ scripts/provision-dev-student.ts
├─ test/                     # global setup + auth, Student, dev-provisioning,
│                            #   enrollment-gate, config, and proxy-trust suites
├─ vitest.config.ts
├─ prisma/                   # schema.prisma, seed.ts, migrations/
└─ generated/prisma/         # generated client (git-ignored)
```

`buildApp()` returns a configured instance **without listening**, so tests drive it with
`app.inject()` and `server.ts` binds it to a port. Cross-cutting order: prisma →
request-id → security → error handling → routes.

---

## Endpoints

| Method & path | Auth | Behavior |
|---|---|---|
| `GET /health` | public | Liveness (`status:"ok"`) + DB readiness (`database:"up"\|"down"`). Rate-limit exempt. No internals. |
| `POST /api/v1/auth/login` | public | `{identifier,password}` → 200 token pair, or **generic** 401. Strictly rate-limited. |
| `POST /api/v1/auth/refresh` | public | `{refreshToken}` → 200 rotated pair; 401 on expired/revoked/reused. Strictly rate-limited. |
| `POST /api/v1/auth/logout` | bearer | Optional `{refreshToken}` → revoke that family; absent → revoke all of the caller's. A supplied token owned by someone else is ignored. Always 204 for an authenticated caller. |
| `GET /api/v1/me` | bearer | Safe principal + role-profile summary; plus `activeAssignment` only for an ACTIVE-enrollment Student with a current assignment. Re-checks current user status/role. |
| `GET /api/v1/me/ride` | bearer · STUDENT · ACTIVE | The caller's current effective transport context: profile, term, assignment, ordered route stops, pickup/drop stops, today's inbound + return trips with vehicle/driver, `journeyStatus`, and `tracking:null`. |
| `GET /api/v1/me/ride/history` | bearer · STUDENT · ACTIVE | Paged boarding/journey history. `?limit=&cursor=&from=&to=`. |
| `GET /api/v1/me/trips` | bearer · STUDENT · ACTIVE | **Alias** of `/me/ride/history` — same handler, same response. |
| `GET /api/v1/me/notifications` | bearer · STUDENT · ACTIVE | Paged notifications visible to the caller; `read` is derived from `NotificationRead`. No read-state write endpoint exists. `?limit=&cursor=`. |
| `GET /api/v1/me/children` | bearer · PARENT | `{data:[…]}` of the caller's linked children only (via their own `GuardianProfile`), each `{studentId, fullName, relationship, isPrimary, canTrack, enrollmentStatus}`. Non-ACTIVE children stay listed with their status; no transport data. No admin bypass. |

Paths follow `api-contract.md` (base `/api/v1`); `/health` is an unversioned infra probe.
All non-2xx use the contract envelope `{error:{code,message,requestId,details?}}` and every
response carries `X-Request-Id`. List endpoints use the §1.5 cursor envelope
`{data:[…], page:{nextCursor, hasMore}}` (default limit 25, max 100).

> **`/me/ride/history` vs `/me/trips`.** `api-contract.md` names the endpoint
> `/me/ride/history`. Both paths are registered on one shared handler, so the canonical
> contract path and the short client-facing name behave identically. There is no second
> implementation to drift.

> **`GET /me` narrowing (updated in Phase 5).** The contract's `/me` example also shows
> `currentTripId` and `linkedStudents`. `activeAssignment` is included only for a caller
> whose linked role profile is a `StudentProfile` **and** whose `enrollmentStatus` is
> `ACTIVE`, and only as the four ids the contract specifies (`id`, `routeId`,
> `pickupStopId`, `dropStopId`); route, stop, and trip detail lives in `/me/ride`. When the
> caller is ineligible or has no current assignment the key is **absent** rather than null.
> `currentTripId` and `linkedStudents` remain deferred (they belong to the Parent surface
> and to trip selection that `/me/ride` already answers).

---

## Student API (Phase 5)

### Documented behaviors

| Situation | Response |
|---|---|
| No access token / invalid / expired / user no longer ACTIVE | **401** `UNAUTHENTICATED` |
| Valid token, `primaryRole` ≠ `STUDENT` | **403** `FORBIDDEN` |
| `STUDENT` role but no `StudentProfile` row | **403** `FORBIDDEN` — there is nothing to scope a query to |
| `STUDENT` role with a profile whose `enrollmentStatus` ≠ `ACTIVE` | **403** `FORBIDDEN` on `/me/ride`, `/me/ride/history`, `/me/trips` and `/me/notifications`. The message does not name the status. `GET /me` still returns **200**, without `activeAssignment`, so the Student can read their own `enrollmentStatus`. |
| Student with no current assignment | **200** with `term:null`, `assignment:null`, `trips:{inbound:null,return:null}`, `journeyStatus:null`. Nothing is fabricated. |
| Assignment exists but outside its effective window / soft-deleted / not `ACTIVE` | Treated as **no current assignment** (the 200 empty state above) |
| Assignment but no trips for today | **200**; `trips` entries are `null`, `journeyStatus` is `null` |
| No trip history / no visible notifications | **200** `{data:[], page:{nextCursor:null, hasMore:false}}` |
| `limit` outside 1–100, non-integer, malformed `cursor`, bad `from`/`to`, `from` > `to` | **400** `VALIDATION_FAILED` with per-field `details` |

### What is deliberately *not* returned

- **`tracking` is always `null`.** The contract reserves that slot for the
  `VehicleTrackingView` projection (domain-model §5.3), which needs a TrackingProvider plus
  the position/occupancy/ETA services. None exist yet (ADR-001/ADR-007/ADR-009) and the
  database holds no live GPS feed, so the key is present-but-null instead of being filled
  with invented telemetry. The seed's `SIMULATED` `LocationUpdate` rows are **not** surfaced.
- **Driver PII.** The driver projection is exactly `{id, fullName, ratingAvg}` — never
  `phoneE164`, `licenseNumber`, `licenseClass` or `experienceYears`.
- **No Prisma model is serialized directly.** Every response is built by an explicit DTO
  mapper in `student.service.ts`, so an internal column cannot leak by accident.
- **No fee data.** Nothing reads `FeeInvoice`/`Installment`/`Payment`; no balance is
  derived or implied (ADR `[UNRESOLVED-OPS]`).

### Authorization

Every Student route runs `authenticate` → `requireRole(STUDENT)` → `requireStudentContext`.
The student identity is resolved **only** from `StudentProfile.userId` (the unique 1:1 link)
for the authenticated user id. No path, body or query parameter can select whose data is
returned: a client-supplied `studentId`, `userId`, `role` or `audienceRole` is ignored
(unknown query params are stripped by Zod before any database work). Student numbers,
names, phone numbers and route labels are never used as keys (ADR-002).

There is **no admin bypass** on these routes. The contract routes admin and parent access
to a student's data through separate `/admin/*` and `/me/children/{studentId}/ride`
endpoints, which are out of scope here.

**Enrollment eligibility.** Owning a `StudentProfile` is necessary but not sufficient:
`requireStudentContext` also requires `enrollmentStatus = ACTIVE`, the only status
`domain-model.md` §2.1 defines as "riding in the current term" — `APPROVED` is explicitly
"seat granted, **not** yet riding", so `PENDING` and `APPROVED` are refused too. The rule is
an allowlist of exactly one value, exported as `isTransportEligible(enrollmentStatus)`, which
makes it fail **closed**: a value added to the `EnrollmentStatus` enum later is ineligible
until it is deliberately reviewed there, rather than being silently treated as `ACTIVE`. The
status is re-read from the caller's own profile row on every request — never taken from a token
claim and never from request input. Because the check lives in the shared context resolver
instead of in the handlers, no endpoint can forget it and the `/me/trips` alias cannot bypass
it. `GET /me` calls the same predicate to decide whether to attach `activeAssignment`, so the
identity endpoint and the transport endpoints cannot disagree; `/me` itself is deliberately
**not** gated, since it is the only place a Student can read their own `enrollmentStatus`.

Notification visibility is the AND of three gates — role (`audienceRole` is null or the
caller's role), ownership (`studentId` is null or the caller's profile), and relevance (a
personally-addressed notification passes; otherwise each transport ref must resolve to the
caller's active assignment: route/trip refs to its route, and `vehicleId` to a vehicle serving
that route on the current campus service date). Vehicle association is derived from today's
`Trip.vehicleId` rows on the active route — `RideAssignment` carries no vehicle. With no
active assignment, or no vehicle on today's trips, non-personal notifications must have all
transport refs null. `realtime-contract.md` §6.6 mandates reusing this exact predicate; a
looser "audience match **or** authorized ref" reading would leak an `audienceRole=PARENT`
route alert to every rider on that route, so AND composition is canonical.

**Known limitation:** vehicle relevance is today-scoped, so a vehicle-only notification
about a vehicle that ran the route on an earlier service date is hidden once it no longer
serves today's runs. The notification ref FKs are `onDelete: Restrict` (migration
`20261207120000_notification_refs_restrict`): hard-deleting a referenced
vehicle/route/trip/student is refused while a notification points at it, so a targeted
notification can never silently become an untargeted broadcast — soft-delete the entity
or remove its notifications first.

### Time handling

`Trip.serviceDate` is a pure calendar day (`@db.Date`) interpreted in the campus zone
**Asia/Karachi** (ADR-019), so "today" is computed with `campusServiceDate()` rather than
the server's local date. `RouteStop.scheduled*Time` is a wall-clock `@db.Time` rendered as
`HH:MM`. Instants go on the wire as ISO-8601 UTC.

---

## Authentication & token lifecycle

**Access token** — short-lived **HS256 JWT** signed with `jose`. Claims are minimal:
`sub` (user id), `iss`, `aud`, `iat`, `exp`, `jti`. **No role/status claim** — every
authenticated request re-reads the user's current `status`/`primaryRole` from the DB, so a
token for a since-suspended or deleted account stops working immediately. Verification
checks signature, issuer, audience, algorithm, and expiry (5s clock tolerance).

**Refresh token** — a 384-bit **opaque** random string (`base64url`). Only its **SHA-256
hash** is stored (`RefreshToken.tokenHash`); the raw value is returned to the client once
and never persisted. Each login opens a new **family** (`familyId`); rotation links
`parentTokenId`.

**Rotation & reuse detection.** `refresh` revokes the presented token and mints its
successor **in one transaction**, using an atomic `updateMany … WHERE revokedAt IS NULL`
guard. Presenting an already-revoked token (replay), or losing the atomic race, is treated
as compromise: the **entire family is revoked** (`REUSE_DETECTED`) and the request gets 401.

**Failure behavior (all generic 401):** unknown account, wrong password, account without a
password, inactive/suspended account, unknown refresh token, expired refresh token, reused
refresh token. Login runs **one Argon2 verify even for unknown accounts** (against a dummy
hash) so timing does not disclose whether an account exists.

**Revocation.** Logout revokes a single family (token supplied) or all of a user's families
(token omitted) — `TokenRevokeReason` records `ROTATED` / `REUSE_DETECTED` / `LOGOUT` /
`ADMIN`. Deleting a user cascades their refresh tokens.

**Passwords.** Argon2id (`m=19456 KiB, t=2, p=1, out=32`), PHC `$argon2id$…` only. Plaintext
is capped at 128 chars, never stored, never logged. There is **no** default/seeded account
and **no** public registration or self-service role assignment.

**Future clients.** For browser clients, prefer delivering the refresh token as an
`HttpOnly`, `Secure`, `SameSite=Strict` cookie so it is unreachable from JavaScript (this
phase uses a JSON body per `api-contract §3`; the cookie transport is a documented
follow-up, not yet wired). For Flutter clients, store tokens in the platform secure enclave
/ keystore (e.g. `flutter_secure_storage`) — a client-side requirement; Flutter is not
integrated here.

---

## Authorization foundation

[`src/security/guards.ts`](./src/security/guards.ts) provides the reusable pieces every
business endpoint composes:

- `authenticate` — bearer pre-handler that verifies the JWT **and** re-loads current
  status/role, populating a typed `request.user`.
- `requireRole(...roles)` — coarse role gate → 403.
- `resolveCallerProfileIds`, `canAccessStudent`, `canAccessTripAsDriver`,
  `assertCanAccessStudent` — resource-scope patterns (student→self, guardian→linked child,
  driver→assigned trip, admin→any). Sensitive existence is masked with
  **404**, not 403. Staff passengers are never treated as students (ADR-022).

In use today: `authenticate` + `requireRole(STUDENT)` guard all four Student routes, and
`requireStudentContext` (`src/modules/student/student.service.ts`) supplies the resource
scope. The guardian foundation uses its own shared resolver
(`src/modules/guardian/guardian.service.ts`): `requireGuardianContext` (identity from the
caller's own `GuardianProfile` only), `requireGuardianshipLink` (link existence =
guardianship, 404 masking), `requireChildTransportEligibility` (shared ACTIVE-only
allowlist), and `requireChildTrackingPermission` (`canTrack` gates live tracking **only**,
default `false`). `authenticate` + `requireRole(PARENT)` + that resolver guard
`GET /me/children`; there is **no admin bypass** on Parent routes. The generic
`canAccessStudent` / `assertCanAccessStudent` helpers (whose PARENT branch now also checks
link existence, not `canTrack`) and `canAccessTripAsDriver` remain unexercised by any
endpoint — the child-scoped Parent and Driver surfaces are not implemented yet.

Frontend route guards are **never** the security boundary; every rule is enforced here.

---

## HTTP security

- **helmet** security headers on all responses.
- **CORS** explicit allowlist of validated exact origins, **`credentials:false`** (bearer-token
  auth, no cookies); empty list ⇒ CORS *and* preflight disabled; `*` and malformed origins
  rejected in **every** environment; production additionally requires ≥1 origin. See
  [Configuration](#configuration).
- **Rate limiting**: a coarse global limiter (300/min, `/health` exempt) plus independent
  per-route limiters on login and refresh (`AUTH_RATE_LIMIT_*`, default 10/5min), keyed by
  client IP and returning the `RATE_LIMITED` envelope with `Retry-After`. These are IP limits,
  **not account lockout**. CORS preflight short-circuits before the limiter.
- **Body limit** 1 MiB; **`trustProxy`** is an explicit proxy-address allowlist, `false` by
  default (forwarded headers ignored). `true` and hop counts are refused at startup, so a
  client cannot choose its own rate-limit identity. See [Configuration](#configuration).
- **Errors**: centralized handler maps `AppError`, Zod, Fastify, and Prisma (`P2xxx`) errors
  to stable codes; 5xx messages/stacks and SQL are never sent to clients (logged with the
  request id instead).

---

## Testing

`npm test` runs eight files — **154 tests in the last completed verification** — through
`app.inject()` against a dedicated **`viafast_test`** database.

- [`test/auth.test.ts`](./test/auth.test.ts) — the **14** Phase 4 auth scenarios.
- [`test/student.test.ts`](./test/student.test.ts) — **17** Student API tests covering the
  11 required Phase 5 scenarios plus the SEC-1 vehicle-scope notification regressions.
- [`test/notification-refs.test.ts`](./test/notification-refs.test.ts) — **6** SEC-2 tests
  proving the `Restrict` notification ref FKs refuse hard deletes of referenced entities.
- [`test/guardian.test.ts`](./test/guardian.test.ts) — **12** guardian authorization tests:
  linked/unlinked guardians, multiple children and guardians, the migrated `canTrack=false`
  default, non-ACTIVE enrollment (listed but transport-blocked), tracking-only semantics,
  404 existence masking, suspended accounts, revoked links, orphan PARENT accounts,
  role gates with no admin bypass, and PII minimization.
- [`test/dev-provisioning.test.ts`](./test/dev-provisioning.test.ts) — **19** tests for the
  synthetic development Student fixture.
- [`test/enrollment-gate.test.ts`](./test/enrollment-gate.test.ts) — **21** tests for the
  `enrollmentStatus` authorization gate (eligible access, refusal of every non-`ACTIVE`
  status, no-leak assertions, alias bypass, server-side resolution, fail-closed predicate).
- [`test/config.test.ts`](./test/config.test.ts) — **30** tests for the CORS allowlist and
  the HS256 signing key. Pure tests call the exported `loadEnv(raw)` / `parseCorsOrigins` /
  `buildCorsOptions` with **synthetic** environments and per-run `randomBytes` keys — never
  the developer's real `.env`, never a real secret, never a database or network service.
  Integration tests drive the real app to prove only listed origins are reflected and that
  bearer authentication still works with an `Origin` header present.
- [`test/proxy-trust.test.ts`](./test/proxy-trust.test.ts) — **35** tests for the proxy trust
  boundary and rate-limit identity. Pure tests exercise `parseTrustedProxies` / `loadEnv`;
  resolution tests build a throwaway app carrying a **test-only** route that returns
  `req.ip` / `req.ips` (never part of the real API surface) so the exact identity can be
  asserted; behaviour tests drive the real `/api/v1/auth/login` limiter. All addresses are
  synthetic — RFC 5737 documentation ranges, RFC 3849, loopback and private ranges.

- [`test/global-setup.ts`](./test/global-setup.ts) creates `viafast_test` (if absent) via the
  `postgres` maintenance DB and runs `prisma migrate deploy` against it. It **never**
  touches, resets, or drops `viafast_dev`.
- [`vitest.config.ts`](./vitest.config.ts) derives the test `DATABASE_URL` from your `.env`
  by swapping **only** the database name (no hard-coded credentials), sets `NODE_ENV=test`,
  and injects a deterministic public signing key plus a one-origin CORS allowlist
  (`http://localhost:5173`) so the configuration tests are reproducible. That key is
  committed and therefore explicitly refused as a *production* secret by `config/env.ts`.
  Requests without an `Origin` header are unaffected by the allowlist.
- **Safety net:** `config/env.ts` refuses to boot when `NODE_ENV=test` and the DB name does
  not contain `test`, so the suite cannot run against a non-test database.
- Fixtures are synthetic, namespaced per run, and cleaned up in `afterAll` in FK-safe order
  (several relations are `onDelete: Restrict`). Each request uses a unique source IP so
  per-IP rate-limit counters never leak between tests. After a green run `viafast_test` is
  verified empty of fixture rows, and the suite never writes to `viafast_dev` at all.
  `dev-` rows in `viafast_dev` come only from `npm run provision:dev-student`.

Auth scenarios: health; successful login; invalid password; nonexistent account (same generic
401); suspended account (same generic 401); missing/malformed access token; valid token +
`/me`; expired access token; refresh rotation (hash-only persistence asserted); reuse of a
rotated token (family revoked); logout + revocation (idempotent); rate limiting →
429; unauthenticated access to protected routes; safe error envelopes that leak no secrets.

Student scenarios: unauthenticated → 401 on all three endpoints (including a well-formed
token for a nonexistent user); a valid student retrieves the full ride context (stops in
inbound order, `HH:MM` clock times, vehicle + driver projection, `tracking: null`,
`journeyStatus` from the latest boarding event); a student with no active assignment gets the
documented 200 empty state; an assignment closed by `effectiveTo` is not treated as current;
a STUDENT-role account with no profile → 403; a PARENT-role caller → 403; cross-student
isolation of ride/history/notifications; client-supplied `studentId`/`userId`/`role`/
`audienceRole` query params are ignored; history scoping, keyset pagination across a page
boundary, `from`/`to` filtering, no duplicate trips for a trip with multiple boarding
events, and the `/me/ride/history` alias matching `/me/trips` byte-for-byte; notification
scoping through all three gates with per-viewer `read` state; empty-collection envelopes;
twelve invalid-pagination/filter inputs → 400 with per-field details; every payload checked
recursively for forbidden keys (`passwordHash`, `tokenHash`, `refreshToken`, `accessToken`,
`phoneE164`, `licenseNumber`, `userId`, …) and for raw secret material; `GET /me` gains
`activeAssignment` for a student and nothing else.

Dev-provisioning scenarios: the target guard as a pure function (production, missing
`DATABASE_URL`, unrecognisable database name, accepted dev/test/local names); refusal
**before any write** under a production configuration and against a non-development
database; rejection of an under-length password; abort — never hijack — when another
account already holds the fixture email; the stored hash is `$argon2id$…` and is neither
the plaintext nor contained in it; login through the real `POST /auth/login` succeeds and
a wrong password still yields the generic 401; the issued token reaches `/me`, `/me/ride`
(today's trips, `tracking: null`, `journeyStatus: "BOARDED"`, no driver PII), `/me/trips`
and its `/me/ride/history` alias (identical bodies), and `/me/notifications`; the documented
password source is the environment variable rather than an argument, and the test process
asserts that variable is unset; idempotency across three runs (no row added,
`alreadyProvisioned` flips to `true`, password rotation takes effect); and no unrelated
account, fee, installment, payment, location or ETA record is created or modified.

Enrollment-gate scenarios: the eligibility predicate as a pure function (every
`EnrollmentStatus` value, plus invalid/unknown values failing closed, with the enum's
membership asserted so a new value forces a review of the allowlist); an `ACTIVE` Student
keeps full access to `/me/ride` (assignment, route, stops, vehicle plate, driver name,
`journeyStatus`), `/me/ride/history` (including the still-open current-day trip), `/me/notifications`
and `activeAssignment` on `GET /me`; `WITHDRAWN`, `SUSPENDED`, `APPROVED` and `PENDING`
Students each receive the documented 403 `FORBIDDEN` envelope on all four transport endpoints,
with the raw response text asserted to contain **no** route code or name, stop name, plate
number, driver name/phone/licence, trip id, vehicle id, assignment id, notification title or
the word `tracking`; the `/me/trips` alias and query variations cannot bypass the gate;
client-supplied `studentId` is ignored in both directions (an ineligible caller naming an
eligible student stays refused, and an eligible caller naming an ineligible student still
receives only their own data); the status is re-read per request rather than trusted from the
issued token (proved by flipping the database row while holding the same token); a
profile-less STUDENT keeps the pre-existing "not linked to a student record" 403; PARENT and
ADMIN callers are still refused by the role gate and `/me` is unchanged for them; `GET /me`
stays reachable for ineligible Students while omitting `activeAssignment`; and refusing a
request writes nothing — enrollment statuses, `updatedAt` and assignment rows are compared
before and after.

Configuration scenarios: a valid allowlist keeps its exact strings and order; `*` is refused
in all three environments (bare, mixed into a list, and as a subdomain glob); twelve
malformed origin forms are refused by both `parseCorsOrigins` and the full `loadEnv`;
production requires ≥1 explicit origin whether the variable is empty or unset; a valid
production configuration loads; development defaults to the documented loopback allowlist;
an explicit `""` disables CORS even in development; test stays deterministic; no environment
ever resolves to a permissive policy. For the signing key: production refuses a missing
secret (and never substitutes a generated one), a 31-character secret, and the public test
key; a valid production secret loads as non-ephemeral; the 32-character minimum holds in
dev/test too; exactly 32 is accepted everywhere; a set-but-blank value is refused;
whitespace is trimmed; the dev fallback is random per load, flagged ephemeral, and warns
without printing the key; signing and verification share the same bytes; and the test-DB
safety net still fires. Through the real app: a listed origin is reflected with no
`Allow-Credentials`; seven unexpected origins (including a suffix trick, a different port,
a different hostname spelling, a different scheme and `null`) get no grant; an `Origin`-less
request is unaffected; an allowed preflight returns 204 with the configured methods, headers
and `max-age`; an unlisted preflight gets no grant; an authenticated `/me` still returns 200
with an `Origin` header (and no CORS grant from an unlisted one); and missing/invalid bearer
tokens still produce the documented 401 `UNAUTHENTICATED`.

Proxy-trust scenarios: `false`/unset/empty all mean no proxy trust; `true` (any spelling)
and hop counts are refused; exact IPv4/IPv6, CIDR ranges and the three named ranges are
accepted, with case normalisation; a comma-separated list keeps its exact strings and order;
hostnames, wildcards, `/0`, out-of-range prefixes and netmask notation are refused by both
`parseTrustedProxies` and `loadEnv`, in **every** environment; the validated allowlist is
what Fastify receives; and the test-DB safety net still fires. Through the real app in
direct mode: `req.ip` is the socket peer, `X-Real-IP` / `X-Client-IP` / `Forwarded` /
`X-Forwarded` / `CF-Connecting-IP` are all ignored, rotating spoofed `X-Forwarded-For`
values cannot escape the auth limit, two peers sending an identical forwarded value do not
share a bucket, an exhausted bucket cannot be hijacked by naming it in a header, IPv6
clients are bucketed per **/64**, `/health` is never throttled, and the 429 carries the
`RATE_LIMITED` envelope with `Retry-After`. Behind a trusted proxy: the forwarded client is
resolved, unrelated clients get distinct identities, a spoofed left-most entry loses to the
right-most untrusted address, an untrusted peer cannot claim to be a trusted proxy, the
limit applies per resolved client rather than per proxy socket, and a real login still
returns 200 with a token pair. CIDR, `loopback`, multi-hop chains, a chain that stops at an
untrusted hop, repeated forwarded headers, and a trusted proxy sending no forwarded header
are each covered.

---

## Developer user provisioning

There is **no** public registration and **no** seeded/default credential. An authorized
operator creates the first account with the dev-only CLI:

```bash
npm run provision:dev-user
```

It prompts for **email**, **primary role**, and a **masked password** (read from the TTY,
echoed as `*`, never printed, logged, or accepted as an argument). It hashes with Argon2id
and creates the user with `status = ACTIVE` (the activation step). Safeguards:

- Refuses to run when `NODE_ENV=production`, or when `DATABASE_URL` does not name a
  dev/test/local database.
- Aborts if the email already exists (never overwrites).
- `ADMIN` must be explicitly chosen **and** re-confirmed (never granted silently).
- Creates no role profile; `/me` `displayName` stays `null` until a profile exists.

---

## Development Student fixture (manual API testing)

`prisma/seed.ts` is intentionally credential-free — every `passwordHash` it writes is NULL
(ADR-024: Phase 3 was schema support only) — and its trips are dated **2026-03-02**. So no
seeded account can log in, and `GET /me/ride` returns its empty state for today. That makes
the Student surface impossible to exercise by hand.

Rather than couple a credential to the whole seed dataset, a **separate, opt-in** fixture
provisions one clearly-designated synthetic Student:

```bash
npm run provision:dev-student
```

Implemented by [`src/dev/provision-dev-student.ts`](./src/dev/provision-dev-student.ts)
(the logic, importable and side-effect-free) and
[`scripts/provision-dev-student.ts`](./scripts/provision-dev-student.ts) (the CLI).

### Configuring the password safely

There is **no** default password anywhere in the repository, and the script accepts none as
an argument (which would land in shell history). It reads exactly one variable. Prefer a
one-command environment value:

```bash
VIAFAST_DEV_STUDENT_PASSWORD='your-local-only-password' npm run provision:dev-student
```

The CLI imports `dotenv/config`, so it can also read the variable from `apps/api/.env`
(gitignored — never commit this). However, `vitest.config.ts` loads the same `.env`, and
`test/dev-provisioning.test.ts` test 19 asserts that the variable is **undefined** during the
suite. Remove or comment out that line before `npm test`; leaving it set makes the test fail
even though provisioning itself supports it.

Only the **Argon2id hash** produced by the same `hashPassword()` the API verifies against is
persisted. Neither the plaintext nor the hash is printed, logged, or returned. Re-running
with a different value rotates the stored hash — that is the intended way to change it.

### What it creates

Every row is owned by the fixture and identified by a `dev-` id prefix and `(SYNTHETIC)`
labels, so it is trivially distinguishable from seeded or hand-made data.

| Record | Id | Notes |
|---|---|---|
| `User` | `dev-u-student` | `dev.student@viafast.test`, `STUDENT`, `ACTIVE`, Argon2id hash. `phoneE164` left NULL. |
| `StudentProfile` | `dev-sp-student` | `DEV-STU-0001`, "Dev Student (SYNTHETIC)", `enrollmentStatus: ACTIVE`. |
| `Term` | `dev-term` | `DEV-TERM`; window relative to today (−30d … +180d). |
| `Route` | `dev-rt` | `DEV-R1`, "Dev Corridor (SYNTHETIC)". |
| `RouteStop` ×3 | `dev-st-1..3` | Sequences 1–3, inbound 07:00/07:20/07:45, return 17:30/17:10/16:50 (Asia/Karachi). **Coordinates are `0,0` on purpose** — this corridor was never surveyed, and a plausible real coordinate would be a fabricated position. |
| `Vehicle` | `dev-veh` | `DEV-SYNTH-0001`, COASTER, 22 seats. |
| `DriverProfile` | `dev-drv` | "Dev Driver (SYNTHETIC)". No `User` row and `ratingAvg` NULL — no second credential, no invented score. |
| `RideAssignment` | `dev-asg` | `ACTIVE`, open-ended, pickup stop 2 → drop stop 3. |
| `Trip` ×2 | `dev-trip-in-YYYYMMDD` / `dev-trip-ret-YYYYMMDD` | **Today's** campus service date, INBOUND `IN_PROGRESS` + RETURN `SCHEDULED`. |
| `BoardingEvent` | `dev-be-in-YYYYMMDD` | `BOARDED`, `source: SYSTEM` (never `DRIVER` — no crew action is implied). This is what makes history and `journeyStatus` non-empty. |
| `Notification` | `dev-not-1` | Personally addressed to `dev-sp-student`, so the ownership gate hides it from every other student. |

**Deliberately absent:** no `FeeInvoice`, `Installment` or `Payment` (no authoritative
balance is fabricated — ADR-018), and no `LocationUpdate` or `EtaEstimate`. `tracking`
therefore stays `null` exactly as it does for every other rider; nothing here makes tracking
look live (ADR-001/007/009).

### Safety guarantees

- **Refuses to run** when `NODE_ENV=production`, when `DATABASE_URL` is unset, or when the
  database name does not match `dev|test|local`. The check happens **before** any write.
- **Owns only `dev-` rows.** Every statement is keyed by one of those ids, so no other user,
  profile, assignment, trip, invoice or notification can be selected or updated.
- **Aborts rather than hijacks.** If the fixture email or student number is already held by a
  *different* row, it throws and writes nothing.
- **Idempotent.** All writes are `upsert` on stable ids; trip and boarding-event ids encode
  the service date. Re-running adds no duplicate, and the next calendar day simply adds that
  day's pair (earlier days become history).
- **`prisma/seed.ts` is unchanged**, no schema change and no migration is involved, and no
  applied migration was edited.

### Manual test sequence

```bash
npm run provision:dev-student     # once, or again any day you want a current ride
npm run dev                       # → http://127.0.0.1:8080
```

```bash
# 1. Log in through the real endpoint (no bypass, no special route).
TOKEN=$(curl -s -X POST http://127.0.0.1:8080/api/v1/auth/login \
  -H 'content-type: application/json' \
  -d '{"identifier":"dev.student@viafast.test","password":"<your-local-password>"}' \
  | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>console.log(JSON.parse(s).accessToken))')

# 2. Who am I?  → primaryRole STUDENT + the linked student profile
curl -s http://127.0.0.1:8080/api/v1/me -H "authorization: Bearer $TOKEN"

# 3. Today's ride: assignment, ordered stops, inbound + return trips, journeyStatus BOARDED,
#    tracking null.
curl -s http://127.0.0.1:8080/api/v1/me/ride -H "authorization: Bearer $TOKEN"

# 4. History (both paths are the same handler) — one IN_PROGRESS item for today.
curl -s "http://127.0.0.1:8080/api/v1/me/trips?limit=10" -H "authorization: Bearer $TOKEN"
curl -s "http://127.0.0.1:8080/api/v1/me/ride/history?limit=10" -H "authorization: Bearer $TOKEN"

# 5. Notifications — the synthetic, personally-addressed one, read:false.
curl -s "http://127.0.0.1:8080/api/v1/me/notifications?limit=10" -H "authorization: Bearer $TOKEN"

# 6. Negative paths still behave: wrong password → generic 401; no token → 401.
curl -s -X POST http://127.0.0.1:8080/api/v1/auth/login \
  -H 'content-type: application/json' \
  -d '{"identifier":"dev.student@viafast.test","password":"definitely-wrong"}'
curl -s http://127.0.0.1:8080/api/v1/me/ride
```

The fixture is additive and reversible. To remove it, delete the `dev-` rows in FK order
(notification → boarding event → trip → ride assignment → route stop → route → vehicle →
driver profile → term → student profile → user); `test/dev-provisioning.test.ts` does exactly
that in its hooks.

> **This is a development affordance, not a security change.** It closes ADR-026 follow-up
> risk **6** ("no synthetic Student account can authenticate") and nothing else. The fixture
> sets `enrollmentStatus: ACTIVE` so it is a normal, unremarkable rider rather than something
> that exercises an authorization edge case.
>
> The separate gap where `StudentProfile.enrollmentStatus` was reported but **not** enforced —
> ADR-026 follow-up risk **1** — has since been closed by its own change: the enrollment
> eligibility gate in `requireStudentContext` (see *Student API → Authorization*). This fixture
> needed no update for that gate, because it already provisions an `ACTIVE` rider;
> `npm run provision:dev-student` followed by `GET /me/ride` still returns today's ride.

---

## Database foundation (Phase 3, unchanged)

The canonical [`prisma/schema.prisma`](./prisma/schema.prisma) realizes `domain-model.md`.
Phase 4 added exactly one **new, additive** migration —
`20261013171820_add_refresh_tokens` (the `RefreshToken` table + `TokenRevokeReason` enum);
no existing table or migration was edited. Constraints Prisma can't express (partial unique
indexes, rider-XOR CHECKs) live as marked raw SQL at the end of the initial migration. See
the git history and `domain-model.md` for the full integrity rationale.

**Phase 5 added no schema change and no migration** — and neither did the development
Student fixture, which writes data rows only. The Student API is served entirely
from the existing tables (`StudentProfile`, `Term`, `Route`, `RouteStop`, `RideAssignment`,
`Trip`, `BoardingEvent`, `Vehicle`, `DriverProfile`, `Notification`, `NotificationRead`).
No field or relationship was invented to make an endpoint easier, and no applied migration
was edited. The later notification-integrity fix (SEC-2) added one **new, forward-only**
migration — `20261207120000_notification_refs_restrict` — switching the four
`Notification` ref FKs from `SET NULL` to `RESTRICT`; no applied migration was edited.
The guardian authorization foundation added one more **new, forward-only** migration —
`20261207140000_guardian_cantrack_default_false` — changing only the
`StudentGuardian.can_track` column default from `true` to `false`. Both databases held
**0 `StudentGuardian` rows** at migration time, so no existing permission was changed;
the seed sets `canTrack` explicitly and never relied on the old default.

**Migration status:** four migrations exist; all four are applied to `viafast_test`
(by the test global-setup and explicit deploy). `viafast_dev` has the first three
applied; `20261207140000_guardian_cantrack_default_false` is **pending** there until
`npm run prisma:migrate:deploy` is run (non-destructive).

> **Note on the dev database.** `viafast_dev` is migrated but ships **empty** —
> `prisma/seed.ts` has never been run against it. The Student endpoints therefore return
> their documented empty states there until you run `npm run provision:dev-student` (one
> synthetic, login-capable Student with a ride for today), `npm run db:seed` (a broader
> synthetic dataset, but **no** credentials), or provision real rows.

---

## Security limitations & remaining risks

- **In-memory rate limiting** (single node). A multi-instance deployment needs a shared
  store (e.g. Redis) before this is effective horizontally.
- **Per-IP** limiting only; account-level throttling/lockout is not implemented. Login and
  refresh have independent route buckets; logout uses only the global limiter.
- **Notification vehicle relevance is today-scoped.** A populated `Notification.vehicleId`
  is authorized only against vehicles serving the caller's active route on the current
  service date, so older vehicle-only alerts drop out of scope when the vehicle changes.
  The ref FKs are `onDelete: Restrict`: hard-deleting a referenced vehicle/route/trip/
  student is refused while a notification points at it (no broadcast conversion);
  soft-delete the entity or remove its notifications first.
- **Operational schema is not an operational service.** Billing, incidents, route changes,
  boarding/status writes, Admin reports, assignment swaps, GPS ingestion, ETA/occupancy, and
  retention jobs are not implemented. `AuditEvent` has no application writer.
- **`LOCATION_RETENTION_DAYS` is inert.** It is documented in `.env.example` but not read by
  `env.ts`; changing it does not enable retention or downsampling.
- **Proxy trust is configuration, not enforcement.** The API cannot verify that a trusted
  proxy overwrites client-supplied `X-Forwarded-For`, nor that clients cannot reach it
  directly. Both are deployment responsibilities (see [Configuration](#configuration)).
  With no proxy configured, every client behind one *does* share a single bucket — the
  secure default over-limits rather than permitting spoofing.
- **`uniquelocal` is broad.** It trusts all private ranges, so in a network where clients
  also originate from private addresses it would over-trust. Prefer an exact proxy address
  or a narrow CIDR; `loopback` is the right choice for a same-host proxy.
- **A fixed allowlist does not follow a moving proxy.** If the proxy's address changes
  (autoscaling, a new container IP), `TRUST_PROXY` must be updated and the process restarted;
  until then its forwarded headers are ignored and clients collapse into one bucket again.
- **Access tokens are not revocable** before expiry (stateless JWT); mitigation is the short
  15-min TTL plus per-request status re-check. A token denylist (`jti`) is a future option.
- **Refresh transport** is a JSON body here; the `HttpOnly`/`Secure`/`SameSite` cookie path
  for browser clients is documented but not yet implemented.
- **Argon2 parameters** are modest for dev/CI responsiveness; raise `memoryCost`/`timeCost`
  for production via `src/security/password.ts`.
- No CSRF protection is needed for the current bearer-token/body model, but must be added if
  the cookie transport is adopted for browsers.
- **CORS is a browser control, not an authorization boundary.** A non-browser client can send
  any `Origin`, or none, and still reach every endpoint; the allowlist only decides what a
  *browser* may read. Authentication plus the role and enrollment gates remain the real
  boundary. Relatedly, an unset `ACCESS_TOKEN_SECRET` in dev/test produces an ephemeral key,
  so issued tokens do not survive a restart — set a stable local key if that is inconvenient.

### Student API (Phase 5)

- **No live tracking.** `tracking` is permanently `null` until a TrackingProvider and the
  position/occupancy/ETA services exist. Clients must not render a "live" indicator from
  this API. Realtime delivery (WebSockets) is not implemented, so the Student surface is
  poll-only.
- **`journeyStatus` and history `outcome` are derived**, not stored: both collapse a rider's
  append-only `BoardingEvent` rows to their latest event (domain-model §4.4). If events stop
  arriving, the derived value stops changing — there is no independent completion signal.
- **Notification visibility AND-composes role + ownership + route/trip/vehicle relevance.**
  `realtime-contract.md` §6.6 requires realtime delivery to reuse this exact predicate; a
  looser OR reading would widen exposure and must not be adopted casually. See the reasoning
  in `notificationVisibilityWhere`.
- **No notification read/write endpoint.** `read` is reported from `NotificationRead`, but
  nothing marks a notification read yet; there is no `POST /me/notifications/{id}/read`.
- **History covers only trips with a boarding event.** A scheduled trip the rider never
  boarded and was never recorded on does not appear in `/me/ride/history`.
- **Ineligible Students get no history either — an open contract question.** The same reason
  makes `/me/ride/history` non-historical: a trip the rider boarded but has not alighted from
  is still returned, with today's `plateNumber` and `pickupStopName`. So history is gated by the
  same `enrollmentStatus = ACTIVE` rule rather than being left readable. No canonical document
  grants a `WITHDRAWN` or `SUSPENDED` Student continued read access to *closed* trips, and a
  date-based exemption invented here would still disclose the current day's vehicle and stop.
  `api-contract.md` §2 records this as an open question: if that access is wanted, it needs an
  explicit policy plus its own `serviceDate`/`outcome` filter — not a relaxation of the gate.
- **No term filter** on history or notifications — `api-contract.md` defines only
  `limit`/`cursor`/`from`/`to`, so none was invented.
- **`GET /me/ride` is poll-shaped**, issuing up to three queries per call (assignment, today's
  trips, latest boarding event). At real scale this wants caching or the realtime channel.
