# ViaFast — Campus Transport Intelligence

**Track. Predict. Optimize.**

ViaFast is a university campus-transport platform built around the official FAST-NUCES Multan bus routes. The repository contains:

- A **React prototype** with five role-based experiences, a live simulated bus map, predictive ETAs, and client-side heuristic tools.
- The **authoritative backend** in [`apps/api`](./apps/api/README.md): Fastify, TypeScript, Prisma, and PostgreSQL, with implemented authentication and Student read endpoints.
- A **Flutter client foundation** in [`apps/mobile`](./apps/mobile), not yet wired to the API.
- [`backend`](./backend), a frozen, non-authoritative NestJS reference implementation retained under ADR‑026.

The React app remains an in-memory demonstration and resets on reload. The API persists to PostgreSQL, but neither client currently calls it.

## Tech stack

### React prototype

- **React 19** + **TypeScript**
- **Vite 6** (dev server + build)
- **Tailwind CSS v4** (CSS-first `@theme` tokens — no `tailwind.config`)
- **motion/react** (animation), **lucide-react** (icons), **canvas-confetti**

### Authoritative API

- **Fastify 5** + **TypeScript** (strict ESM)
- **Prisma 7** + **PostgreSQL**
- **Zod** validation, **jose** HS256 JWT access tokens, **Argon2id** password hashing
- Opaque rotating refresh tokens stored only as SHA-256 hashes
- **Vitest** integration tests through `app.inject()`

See [`apps/api/README.md`](./apps/api/README.md) for pinned versions, configuration, security boundaries, and the complete command reference.

## Getting started

Use **Node.js 20.19+** for the API's Prisma 7 toolchain. PostgreSQL is required only for the backend; the React prototype runs entirely in the browser. The root and API package manifests do not currently enforce an `engines` floor.

### Run the React prototype

```bash
npm install
npm run dev      # http://localhost:3000
```

Other root scripts:

```bash
npm run build    # production build → dist/
npm run preview  # preview the production build
npm run lint     # TypeScript typecheck (tsc --noEmit)
```

### Run the authoritative API

`apps/api` is a standalone npm project with its own lockfile and dependencies; the root is not an npm workspace.

```bash
cd apps/api
npm install
cp .env.example .env   # configure your local PostgreSQL URL and secrets
npm run prisma:generate
npm run prisma:migrate:deploy
npm run provision:dev-user
npm run provision:dev-student
npm run dev             # http://127.0.0.1:8080
```

Follow [`apps/api/README.md`](./apps/api/README.md) for the development Student password requirement, production CORS/signing-key rules, proxy trust, and test-database safety constraints. Never commit `.env` files or credentials.

## Project structure

```text
.
├─ src/                       # React prototype (in-memory, not the backend)
│  ├─ App.tsx                 # top-level state + role routing
│  ├─ main.tsx                # entry
│  ├─ index.css               # Tailwind v4 theme tokens + base styles
│  ├─ types.ts                # legacy shared domain types
│  ├─ data/initialData.ts     # seeded routes, stops, vehicles, drivers, students
│  ├─ tracking/               # client-side simulated tracking provider + hooks
│  ├─ apps/                   # Student/Parent/Driver/Admin role shells and pages
│  ├─ utils/aiEngines.ts      # local heuristic ETA/capacity/optimization engine
│  └─ components/             # design system, map, route stops, feature modals
├─ apps/
│  ├─ api/                    # authoritative Fastify + Prisma backend
│  │  ├─ src/                 # app factory, auth, users, Student reads, security
│  │  ├─ prisma/              # canonical schema, seed, committed migrations
│  │  ├─ scripts/             # development-only provisioning CLIs
│  │  └─ test/                # HTTP/config/proxy/enrollment integration tests
│  └─ mobile/                 # Flutter client foundation (not API-wired)
├─ backend/                   # frozen NestJS reference; do not extend
└─ docs/
   └─ architecture/           # domain model, REST/WS contracts, ADRs, legacy audit
```

## Implemented backend surface

The API currently exposes ten routes:

- `GET /health`
- `POST /api/v1/auth/login`
- `POST /api/v1/auth/refresh`
- `POST /api/v1/auth/logout`
- `GET /api/v1/me`
- `GET /api/v1/me/ride`
- `GET /api/v1/me/ride/history`
- `GET /api/v1/me/trips` (alias of `/me/ride/history`)
- `GET /api/v1/me/notifications`
- `GET /api/v1/me/children` (PARENT — linked children with enrollment status)

Student transport routes require an authenticated `STUDENT` whose own `StudentProfile.enrollmentStatus` is `ACTIVE`. Identity is resolved server-side from the authenticated user; a client-supplied Student ID cannot select another rider's data. There is no Parent or Admin bypass on these routes.

Guardian authorization foundation: the `StudentGuardian` link grants guardianship; `canTrack` (default **false**) gates live tracking only; child transport access requires the child's `ACTIVE` enrollment; unlinked children are 404-masked; only ADMIN may create/revoke links (admin CRUD deferred). `/me/children` lists the caller's linked children — including non-ACTIVE ones with their status — and nothing else.

Child-scoped Parent ride/history/fees endpoints, admin guardian-link management, Driver endpoints, Admin operations, billing, incident and boarding writes, route-change approval, notification read writes, backend GPS ingestion, ETA/occupancy services, and WebSockets are **deferred**, even where their tables or target contracts exist. `tracking` in the Student ride response is currently always `null`.

## React prototype features

- **Live map & simulation** — buses ease stop-to-stop; play/pause and speed controls.
- **Route stops on demand** — route cards open ordered stops with pickup/return times and captain contact details.
- **Role portals** — Student, Parent, Driver, and Admin experiences over seeded data.
- **Local ViaAI engine** — capacity rebalancing, delay prediction, extra-bus proposals, and breakdown replacement, all client-side.
- **Official schedule** — printable timetable based on the university's published routes.

## Architecture documentation

Start with [`docs/architecture/api-contract.md`](./docs/architecture/api-contract.md) for implemented versus deferred API behavior. Companion documents cover the canonical domain model, proposed realtime contract, accepted ADRs, and the historical React data-integrity audit.

Important known limitations are documented rather than implied away: notification vehicle relevance is scoped to today's trips (ref FKs are `Restrict`, so targeted notifications cannot degrade into broadcasts on deletion), guardian link management (admin CRUD/claim flow, revocation audit trail) and realtime guardian scope are unbuilt, rate-limit counters are process-local, and `LOCATION_RETENTION_DAYS` is not yet runtime configuration.
