# ViaFast — Architecture Decisions (ADRs)

Status: **Accepted canonical decisions** for the shared domain + API/WS design, incorporating the **Phase 2 sign-off** (ADR‑017 … ADR‑025) and **ADR‑026**, which selects `apps/api/` as the authoritative backend. These decisions describe the target contract; an entity or ADR does not imply that its API or write service is implemented. Current implementation boundaries are recorded in [`api-contract.md`](./api-contract.md) and [`domain-model.md`](./domain-model.md) §9. The former open items Q1–Q9 are **resolved** in §B; operational caveats remain open — fee opening balances (pending university finance), the *proposed* 90‑day raw‑GPS retention window (pending university approval, **not** confirmed policy), demand‑planning figures (unverified until validated), and guardian enrollment/tracking policy. Those are tagged **[UNRESOLVED‑OPS]**.
Companion docs: [`domain-model.md`](./domain-model.md), [`api-contract.md`](./api-contract.md), [`realtime-contract.md`](./realtime-contract.md), [`data-integrity-audit.md`](./data-integrity-audit.md).

Deployment assumptions throughout: **one campus, 1–10 buses**, Android + iOS mobile (Student/Parent/Driver) in a single Flutter codebase, the existing React app retained as the Admin Dashboard initially, and **`apps/api/` (Fastify + TypeScript + Prisma + PostgreSQL) as the authoritative backend**. REST authentication and Student reads are implemented; WebSockets, backend GPS ingestion, Parent/Driver APIs, billing, and most operational writes are deferred. Neither client is wired to the API yet. Explicitly **no** Redis / microservices / Kubernetes absent a concrete requirement.

---

## A. Accepted decisions

### ADR‑001 — Keep GPS behind a provider abstraction; select no vendor now
- **Context.** Physical GPS hardware is undecided. The committed `src/tracking/` seam is **client-side React code** defining a `TrackingProvider` port + `SimulatedTrackingProvider`; it is not a backend GPS service.
- **Decision.** The backend target defines one server-side `TrackingProvider` port (domain-model §5.1; realtime §8), with simulated and future hardware adapters emitting the same normalized fix. Clients would see only `VehicleTrackingView` + `vehicle.position`. **Implementation status:** no backend provider, ingestion endpoint, WebSocket gateway, or mapping/location package exists; `/me/ride.tracking` is `null`.
- **Alternatives.** (a) Bind to a specific device/telematics SDK now — rejected: hardware not chosen, would force a rewrite. (b) Let clients consume raw device payloads — rejected: leaks vendor shape into two client codebases.
- **Consequences.** Choosing hardware later means writing one adapter, not touching schema or clients. The React simulator remains a prototype-only visualization and must not be represented as live backend telemetry.

### ADR‑002 — Surrogate ULID keys; business identifiers are attributes, never foreign keys
- **Context.** Audit issues 1, 2, 15, 18: legacy code keys on registration numbers, phone numbers, and stop **names**, producing broken joins and silent no-ops.
- **Decision.** Every entity's PK is an opaque **ULID**. `studentNumber`, `phoneE164`, `plateNumber`, `licenseNumber`, `route.code` are UNIQUE **attributes** used for display/search only. All relationships are FK-by-id.
- **Alternatives.** (a) Natural keys (registration number, phone) — rejected: they change, collide, and aren't unique across roles. (b) Random UUIDv4 — workable, but ULID sorts by time (nicer indexes/pagination).
- **Consequences.** Requires an id-mapping step at import. Eliminates the entire class of "matched on the wrong key" bugs.

### ADR‑003 — Static permission map + service-layer resource checks (not DB-driven RBAC)
- **Context.** 1–10 buses, five roles. A permissions table/engine is overkill.
- **Decision.** Coarse permissions are a **static code map** (domain-model §1.2). Resource-level checks (this guardian↔this student, this driver↔this trip) run in the service layer on every request. **Implementation status:** authentication, role gating, and the Student-self context resolver are wired; Parent/Driver resource checks are not exposed by any endpoint and their reusable helpers remain unexercised.
- **Alternatives.** (a) Full RBAC/ABAC engine with DB policies — rejected as premature complexity. (b) Role check only — rejected: fails parent/driver scoping.
- **Consequences.** Adding a role means a code change + deploy (acceptable at this scale). Parent/Driver endpoints must test their resource scopes before release; helper existence is not proof of authorization.

### ADR‑004 — Record crew/vehicle swaps as `AuditEvent`s, not a dedicated history table
- **Context.** Small fleet; swaps are infrequent but must be traceable.
- **Decision.** A swap should update `Trip.vehicleId`/`Trip.driverId` and write an `AuditEvent` (before/after). No `TripAssignmentSwap` table (domain-model §4.3 defers it). **Implementation status:** no swap endpoint/service and no application writer for `AuditEvent` exist yet.
- **Alternatives.** Bitemporal assignment history table — rejected: unneeded for this scale; audit log covers traceability.
- **Consequences.** Once implemented, reconstructing "who drove trip X at time T" requires reading audit rows. Until an audit writer is added and tested, the table's existence does not provide traceability.

### ADR‑005 — ISO‑8601 UTC timestamps everywhere on the wire; `timestamptz` at rest
- **Context.** Audit issue 10: legacy uses display and **relative** strings (`"10 mins ago"`, `"Today"`), plus epoch ms in tracking — three time models.
- **Decision.** All API/WS timestamps are ISO‑8601 UTC. Postgres stores `timestamptz`. Formatting to local/12h is a **client** concern.
- **Alternatives.** Epoch ms everywhere — viable but less readable in logs/JSON; local-time strings — rejected (ambiguous).
- **Consequences.** Legacy relative strings are unrecoverable and must be regenerated or dropped at import (audit §migration).

### ADR‑006 — Exact Decimal PKR money; balances derived, statuses maintained as caches
- **Context.** Audit issues 4, 20, 21: `feePaid`/`totalFee`/`feeAmount`/`feeStatus` overlap and drift; binary status can't show partial.
- **Decision.** Money uses exact PostgreSQL `numeric(14,2)` / Prisma `Decimal`, never float. `paidAmountPkr` and `balancePkr` are **derived** from confirmed `Payment`s + due dates. `FeeInvoice.status` and installment statuses are stored **maintained caches**, not independent truth. Invariant `SUM(installments) == invoice.total` (domain-model §6, §9).
- **Alternatives.** Treat cached balance/status columns as authoritative — rejected: they drift (exactly the legacy bug). Float money — rejected: rounding. Integer-only minor units — not selected because the canonical schema supports paisa precision exactly.
- **Consequences.** Reads can compute balance from the ledger. A future billing write service must update status caches transactionally; no billing endpoint or cache-maintenance service is implemented yet.

### ADR‑007 — Position, occupancy, and ETA are live/derived, not stored truth
- **Context.** Brief explicitly asks which of these are live vs snapshot vs calculated. Audit issues 9, 13: position duplicated and divergent; "occupancy" was really bookings; three load numbers disagreed.
- **Decision.**
  - **Position:** append-only `LocationUpdate` history; "current" = latest fix (short-lived cache/projection).
  - **Occupancy:** computed — `registeredCount` (active assignments) vs `onboardCount` (boarding events), two distinct metrics.
  - **ETA:** computed by the ETA service on demand/on fix; optionally cached as `EtaEstimate` latest-per-trip; never authoritative.
- **Implementation status.** The schema has `LocationUpdate` and `EtaEstimate`, but no backend provider, ingestion, retention, ETA, occupancy, or Admin-summary service exists. Student ride responses carry `tracking: null` and no ETA.
- **Alternatives.** Store `currentLat/Lng`/`occupancy` on `Vehicle`/`Trip` — rejected: recreates the divergence bug.
- **Consequences.** These remain target semantics, not current runtime capabilities.

### ADR‑008 — Authorization is always enforced server-side per resource
- **Context.** Brief: "Never rely on client-side route guards alone." The Flutter dev role-preview is explicitly not auth.
- **Decision.** Every implemented or future request/subscription must re-check role permission **and** resource scope (api §2; realtime §5). Sensitive-resource existence should be hidden with 404 where the endpoint contract requires it (api §1.4). Client guards are UX only. **Implementation status:** auth, role gates, Student-self resolution, and ACTIVE-enrollment gating are enforced; Parent/Driver scopes and WebSocket `scope.changed` are deferred.
- **Alternatives.** Trust the `primaryRole` claim / client filters — rejected. Access tokens carry no role/status claim; current values are re-read from PostgreSQL.
- **Consequences.** Scope must be recomputed when links/assignments change. Resource helpers without endpoint tests must not be treated as proven authorization.

### ADR‑009 — Hard boundary between prototype and production subsystems
- **Context.** The original brief said not to imply payments/auth/GPS existed in the React prototype. Since then, `apps/api` has implemented real authentication, PostgreSQL persistence, and Student reads; most operational subsystems remain absent.
- **Decision.** Documentation must distinguish **implemented**, **schema-only/partial**, **deferred target**, and **known defect/unresolved policy** behavior (api §1.7). Payments remain manual/admin-confirmed with **no gateway**; AI recommendations are decision-support that would resolve into audited domain writes, **not** their own CRUD; the React GPS view is simulated, while backend GPS is deferred.
- **Alternatives.** Mock a fake repository/gateway to "look real" — rejected. Treat schema tables as proof of a working subsystem — rejected.
- **Consequences.** Clients must render prototype state honestly. The Flutter app is not wired to a backend; the React app remains an in-memory prototype even though the API now persists data independently.

### ADR‑010 — Time-box raw location history, then downsample
- **Context.** Even 10 buses at ≤1 Hz produce meaningful volume; indefinite raw retention is unnecessary.
- **Decision.** The target policy keeps fine-grained `LocationUpdate` for a configurable rolling window, then downsamples to per-trip summaries (domain-model §5.1). ADR‑010 originally proposed 30 days; ADR‑021 updates the *proposed* default to **90 days**, still **[UNRESOLVED‑OPS]** pending university approval and a compliance ruling on per‑trip raw export (Q5).
- **Implementation status.** No backend location ingestion, retention job, downsampling, or replay service exists. `LOCATION_RETENTION_DAYS` appears in `.env.example` but is not in the runtime env schema and is currently ignored.
- **Alternatives.** Retain all raw fixes forever — rejected (cost, little value). No history — rejected (needed for trip replay/on-time reports).
- **Consequences.** Historical replay beyond the window is a target behavior, not a current capability.

### ADR‑011 — Assumptions register (now resolved by the Phase 2 sign-off)
- **Context.** `domain-model.md` flags several modelling choices as "assumption — flagged in ADR‑011" (Term scope, `REJECTED` vs `WITHDRAWN`, deferral of `RouteSchedule`/`StaffRideBooking`/`TripAssignmentSwap`). These were collected as open questions Q1–Q9 in §B during the contract-freeze draft.
- **Decision.** ADR‑011 is the **umbrella register** for those assumptions. As of the Phase 2 sign-off each is resolved by a dedicated ADR: Term → **ADR‑017**; fee balances → **ADR‑018**; timezone → **ADR‑019**; demand → **ADR‑020**; GPS retention → **ADR‑021**; staff riders → **ADR‑022**; route-change request statuses → **ADR‑023**; authentication method → **ADR‑024**; notifications/push → **ADR‑025**. Deferred entities (`RouteSchedule`, `TripAssignmentSwap`) remain deferred; `StaffRideBooking` is adopted (ADR‑022).
- **Alternatives.** Leave the assumptions inline in `domain-model.md` only — rejected: they need an auditable accept/reject trail.
- **Consequences.** Where older text says "flagged in ADR‑011", read the specific ADR above. Q1–Q9 are resolved; the residual **[UNRESOLVED‑OPS]** caveats in §B remain open (the guardian authorization policy itself is now decided — see ADR‑026 risk 10 — but link management and realtime scope are not built).

### ADR‑012 — Environment/flavor config boundary; no hardcoded URLs or secrets
- **Context.** Brief §9: clear dev/prod boundary, no secrets in source, don't connect to a nonexistent backend.
- **Decision.** Host/base URL come from environment only (Flutter `EnvConfig.apiBaseUrl`, currently `null`; server env vars). Dev-only surfaces are env-gated (the Flutter `guardRedirect` already blocks `/preview` etc. in `prod`). No credential, key, or token in source or docs.
- **Implementation status.** `apps/api` validates its environment at startup, requires explicit production CORS origins and a stable `ACCESS_TOKEN_SECRET`, and permits an ephemeral signing key only in dev/test. `LOCATION_RETENTION_DAYS` remains an inert example variable, not runtime configuration.
- **Alternatives.** Commit config with placeholders — rejected: secrets creep.
- **Consequences.** The API is runnable, but neither client has a configured production base URL yet; client integration remains separate work.

### ADR‑013 — Short-lived access token + rotating refresh; ticket-based WS auth
- **Context.** Mobile sessions are long-lived; tokens expire; browsers can't set WS headers reliably.
- **Decision.** Access token (HS256 JWT, ~15 min) + rotating opaque refresh token. **Implemented transport:** login/refresh accept and return the refresh token in a JSON body; only its SHA-256 hash is stored. An `HttpOnly`/`Secure`/`SameSite` browser-cookie transport is a deferred option, not current behavior. The target WS design uses a **single-use 30s ticket** from `POST /realtime/ticket` (realtime §2.1); no ticket endpoint or WebSocket server exists.
- **Alternatives.** Long-lived token in the WS query string — rejected (leaks in logs, hard to revoke). Cookie-only WS — rejected (mobile + CSRF surface).
- **Consequences.** REST refresh rotation and family reuse detection are implemented and tested. WS handshake, replay, and scope refresh remain deferred.

### ADR‑014 — No new client packages in the Flutter foundation phase
- **Context.** Brief: don't add mapping/push/networking/GPS packages without a concrete requirement; don't change `pubspec.yaml`.
- **Decision.** The Flutter foundation keeps only `flutter_riverpod` + `go_router`. That phase added **no** packages and changed no Flutter behavior. Later backend integration may add packages against the stable contract; this ADR is not a permanent ban.
- **Alternatives.** Pre-add `dio`/`web_socket_channel`/maps during foundation — rejected: premature; the contract needed to be defined first.
- **Consequences.** The Flutter app remains an offline-safe scaffold and is not currently wired to `apps/api`.

### ADR‑015 — One Flutter codebase for all three rider roles; React admin retained
- **Context.** Brief: single Flutter app for Student/Parent/Driver; React stays as Admin initially.
- **Decision.** Role is a runtime concern (a `User.primaryRole` driving navigation), not separate apps. The shared `VehicleTrackingView`/API contract is the intended contract for both Flutter and the React admin. **Implementation status:** neither client is wired to `apps/api`, and the backend tracking projection is deferred.
- **Alternatives.** Separate app per role — rejected (3× maintenance). Rewrite admin in Flutter now — rejected (brief defers it).
- **Consequences.** The contract must satisfy both a mobile client and a desktop-web admin; hence the projection-based target read models.

### ADR‑016 — Naming: camelCase JSON, snake_case DB, UPPER_SNAKE enums
- **Context.** Legacy mixes camelCase/Title Case enums and `lat`/`lng` abbreviations.
- **Decision.** Wire = camelCase; DB columns = snake_case (Prisma-mapped); enums = UPPER_SNAKE; coordinates spelled `latitude`/`longitude` (domain-model §0).
- **Alternatives.** Keep legacy Title Case enums / `lat`/`lng` — rejected: inconsistent across the seam (audit issue 22).
- **Consequences.** One-time mapping layer in clients; the audit provides old→new enum maps.

---

### ADR‑017 — `Term` is a first-class entity (resolves Q1)
- **Context.** The legacy app carries only a free-text `semester` string on `Student`. Assignments, invoices, and trips need term scoping and multi-term history.
- **Decision.** Model a first-class **`Term`** (`id`, `code` UNIQUE, `name`, `startDate`, `endDate`). `RideAssignment.termId` and `FeeInvoice.termId` reference it. Term-scoped history is retained (not collapsed to a label).
- **Alternatives.** A string label on each row — rejected: cannot scope billing history or enforce one-active-assignment-per-term cleanly.
- **Consequences.** One-active-assignment invariant becomes per `(student, term)`. Import must map legacy `semester` strings onto `Term` rows.

### ADR‑018 — Quarantine conflicting legacy fee balances; reconcile with finance before import (resolves Q2)
- **Context.** Audit issue 4: legacy seed says 27,000 paid/student while the shared installment schedule implies 45,000 paid. Two authoritative-looking numbers disagree.
- **Decision.** **Do not import either legacy balance.** The schema fully supports `FeeInvoice`/`Installment`/`Payment`, but opening balances are populated **only** from a university-finance reconciliation. Paid/balance amounts stay **derived** from confirmed payments; invoice/installment statuses are maintained caches, not authoritative ledger facts (ADR‑006). **[UNRESOLVED‑OPS]** the true opening balances are pending finance; no value is invented here.
- **Alternatives.** Pick one legacy number — rejected: would mis-bill real students. Wipe fee history — rejected: finance owns the source of truth.
- **Consequences.** The dev seed uses **clearly synthetic, isolated** financial examples only (never the legacy figures) and never asserts an authoritative balance.

### ADR‑019 — Campus timezone `Asia/Karachi`; store UTC, convert for display/scheduling (resolves Q3)
- **Context.** Legacy stores display/relative strings and local times; seed coordinates are Multan (~PKT). A single canonical zone is needed to parse schedules.
- **Decision.** Persist all timestamps as **UTC** `timestamptz` (ADR‑005). The campus local zone is **`Asia/Karachi` (UTC+5)**, used **only** for local display and for interpreting schedule wall-clock times (`RouteStop.scheduledInboundTime`/`scheduledReturnTime`, `Trip.serviceDate`). The wire stays ISO‑8601 UTC.
- **Alternatives.** Store local time — rejected (ambiguous across DST/history, breaks ordering). Store epoch only — rejected (less readable for schedules).
- **Consequence.** A single documented zone constant; no PKT has DST, so conversions are stable.

### ADR‑020 — Demand-planning figures are unverified demonstration data (resolves Q4)
- **Context.** Audit issue 13: per-stop `demand` sums to 34 vs 27 "booked" vs 4 real students — three conflicting load numbers.
- **Decision.** `demand` is **not** a stored authoritative field. Occupancy/load is **derived** (ADR‑007): `registeredCount` from active `RideAssignment`s, `onboardCount` from `BoardingEvent`s. Legacy `demand` values are **unverified demonstration data** and are not imported as truth. **[UNRESOLVED‑OPS]** they remain unvalidated until the transport office confirms them.
- **Alternatives.** Store `demand` as an admin-editable planning input — rejected for phase 1: it reintroduces the divergence bug.
- **Consequences.** Any planning metric shown to admins must be labelled derived/estimated until validated.

### ADR‑021 — Configurable raw-GPS retention; 90 days *proposed* (NOT confirmed policy) (resolves Q5; updates ADR‑010)
- **Context.** Even ≤10 buses at ≤1 Hz generate volume. Retention must balance replay/on-time reporting against storage and any records obligation.
- **Decision.** Raw `LocationUpdate` retention is **configurable** (env/config), then downsampled to per-trip summaries (ADR‑010). The **proposed** default raw window is raised from the 30‑day placeholder to **90 days**.
- **Caveat (do not overstate).** The 90‑day figure is a **proposal pending university approval** — it is **not** a confirmed legal or university retention policy. **[UNRESOLVED‑OPS]** exact window + whether per-trip raw export is a compliance requirement.
- **Consequences.** The retention value should live in configuration, not code, so policy can change without a schema change. **Current gap:** `.env.example` lists `LOCATION_RETENTION_DAYS=90`, but `env.ts` does not read it and no retention worker exists; changing it has no runtime effect today.

### ADR‑022 — Staff passengers are modelled separately from students (resolves Q6)
- **Context.** Audit issue 18: legacy code injected `StaffPassenger` records into the `students` array, creating fake students and breaking joins.
- **Decision.** **`StaffProfile`** is a distinct rider entity. Term-pass staff ride via `RideAssignment` with `riderType=STAFF`; single-trip staff use a lightweight **`StaffRideBooking`** (`tripId` + `staffProfileId` + `stopId` + `status`). **No fake `StudentProfile` rows** are ever created for staff.
- **Alternatives.** Overload `StudentProfile` with an `isStaff` flag — rejected (the exact legacy bug). Full assignment for every staff ride — rejected as heavy for rare single trips.
- **Consequences.** Rider-polymorphic FKs (`studentId` XOR `staffProfileId`, gated by `riderType`) appear on `RideAssignment` and `BoardingEvent`; the XOR and `riderType` pairing are enforced by database CHECK constraints. The corresponding staff assignment/boarding write services and endpoints remain deferred.

### ADR‑023 — `REJECTED` and `WITHDRAWN` are distinct route-change request statuses (resolves Q7 for requests)
- **Context.** A route-change request can be **denied by an admin** or **cancelled by its requester** — semantically different outcomes that must not collapse.
- **Decision.** `RequestStatus` on `RouteChangeRequest` includes **both** `REJECTED` (admin/AI denied) **and** `WITHDRAWN` (requester cancelled), as **distinct terminal states**. Full set: `PENDING | AI_REVIEWED | APPROVED | REJECTED | WITHDRAWN`.
- **Scope note.** This decision governs **route-change requests only**. It does **not** change `EnrollmentStatus`, where rejection remains represented as `WITHDRAWN` + an audit reason (domain-model §2.1) to avoid two near-synonymous enrollment states — those are separate enums on separate entities.
- **Consequences.** Analytics can distinguish "we said no" from "they gave up"; the API must expose a requester-initiated withdraw transition.

### ADR‑024 — Email + password is the initial authentication method (resolves Q8)
- **Context.** Some parents/students may lack email, but a single well-understood method is needed first.
- **Decision.** Initial authentication is **email + password** (`argon2id` hash in `User.passwordHash`; plaintext never stored — ADR‑012). `User.phoneE164` is retained as a UNIQUE alternate identifier and a **documented extension point** for future OTP/phone login, which is **not** implemented now. Login also accepts an E.164 phone identifier when it matches an existing account; this does not add OTP.
- **Implementation status.** `apps/api` implements login, HS256 access tokens, opaque refresh-token rotation/reuse detection, logout, and per-request user-status validation. There is no public registration, password reset, email verification, or OTP flow.
- **Consequences.** Adding OTP later is additive (nullable `passwordHash`, new endpoint) — no schema break.

### ADR‑025 — In-app notifications first; design for push without implementing it (resolves Q9)
- **Context.** Riders need timely alerts; push adds device-token storage + a provider dependency (ADR‑014 forbids new client packages during the Flutter foundation phase).
- **Decision.** Use **in-app notifications** with per-user read state `NotificationRead` (`UNIQUE(notificationId, userId)`, `readAt`). Push is **designed for but not implemented** — no device-token table, no push provider, no FCM/APNs dependency.
- **Implementation status.** The schema and Student notification read endpoint exist. `GET /me/notifications` derives each viewer's `read` flag, but no endpoint marks notifications read and no realtime delivery exists. Visibility AND-composes audience, ownership, and route/trip/vehicle relevance; a populated `Notification.vehicleId` is exposed only when that vehicle serves the caller's active route on today's trips (derived from `Trip.vehicleId`). Remaining gap: vehicle relevance is today-scoped. The ref FKs are `onDelete: Restrict` (migration `20261207120000_notification_refs_restrict`), so targeted notifications cannot degrade into broadcasts on deletion.
- **Alternatives.** Add push now — rejected (premature dependency). Skip read-state — rejected (needed for unread badges per user).
- **Consequences.** A future push phase adds a `DeviceToken` entity and a delivery worker without changing the canonical `Notification` shape.

### ADR‑026 — `apps/api/` is the sole authoritative backend; `backend/` is retained for reference (added after the Phase 2 sign-off)
- **Context.** Two independent backend implementations entered the repository on separate dates and were never reconciled. `backend/` (NestJS 11 on Express, CommonJS, Prisma `^6.5.0`) was committed on 2026‑10‑11 in `b0a4b92`. `apps/api/` (Fastify 5, ESM, Prisma `7.10.0` pinned) arrived in `c858c1b` on 2026‑10‑19 — **the same commit that introduced `docs/architecture/`** — and was extended by `39d8264` (Student transport API), `5b8e2fc` (this decision), and `332321b` (development Student provisioning). `git log -- docs/architecture` returns those three documentation commits, so `backend/` predates the canonical domain model, the API contract, and every ADR in this file; **its divergences are a chronology artifact, not a defect in the contribution.** Both trees are intact at HEAD `332321b`; this decision deletes, renames, and modifies nothing.
- **Decision.** **`apps/api/` is the sole authoritative backend for all future ViaFast API development.** Every new endpoint, service, schema change, and migration is authored there. `backend/` is **retained** as a non-authoritative reference implementation and parts source. This ADR records the decision only — it authorizes no consolidation, no remediation, and no deletion.
- **Rationale (verified audit evidence).** Measured against the working tree, not inferred from framework or file count:
  - **Working surface.** `apps/api/` serves 9 runnable endpoints (`GET /health`; `POST /api/v1/auth/login|refresh|logout`; `GET /api/v1/me`; `GET /api/v1/me/ride`, `/me/ride/history`, its `/me/trips` alias, and `/me/notifications`), all of which correspond to paths in [`api-contract.md`](./api-contract.md). Parent, Driver, Admin, billing, incident, boarding-write, route-change, report, and realtime surfaces remain deferred. `backend/` serves **one** (`GET /health`); its `src/app.module.ts` registers three modules and states that feature modules "are intentionally absent until their phases begin."
  - **Authentication.** `apps/api/` implements ADR‑013 and ADR‑024 end to end: Argon2id verification with timing equalization for unknown accounts, HS256 access tokens, opaque 384‑bit refresh tokens stored as SHA‑256 hashes, family rotation, atomic single-use consumption, and reuse detection. `backend/`'s `User` model has **no `passwordHash` column at all** (zero occurrences in its `schema.prisma`), so it cannot implement ADR‑024 without a schema change.
  - **Canonical alignment.** `apps/api/`'s 25 models cover **23 of the 23** non-deferred entities named in [`domain-model.md`](./domain-model.md), plus `RefreshToken` (ADR‑013) and `StaffRideBooking` (ADR‑022). `backend/`'s 22 models match **10 of 23 (≈43 %)**.
  - **Enum vocabulary.** `UserRole` is `STUDENT|PARENT|DRIVER|ADMIN|STAFF` in `apps/api/` versus four values with **no `STAFF`** in `backend/`, which is incompatible with ADR‑022. `TripStatus` is `SCHEDULED|BOARDING|IN_PROGRESS|COMPLETED|CANCELLED` versus `PLANNED|ACTIVE|COMPLETED|CANCELLED` — the two share no term for the boarding phase. `backend/src/prisma/schema.spec.ts` asserts its own divergent values, so the divergence is locked in by tests rather than accidental.
  - **Tests.** `apps/api/` has a Vitest integration suite driving the real HTTP layer through `app.inject()` against a dedicated PostgreSQL test database. The last completed verification reported **135 passing tests across six files** (auth 14, Student 16, dev provisioning 19, enrollment gate 21, config 30, proxy trust 35); the suite was not rerun for the documentation-only reconciliation. `npm run typecheck` (`tsc --noEmit`) previously exited 0 with zero diagnostics. `backend/` has 24 Jest specs, **18 of which cover seed/transform utilities** rather than request handling; its `node_modules` is absent from the working tree, so that suite was **not run** (running it would have required installing dependencies).
  - **Migration hygiene.** `apps/api/` has 2 migrations **plus `migration_lock.toml`**. `backend/` has 1 migration and **no `migration_lock.toml`**, leaving its database provider unpinned.
- **Alternatives.** (a) Adopt `backend/` as authoritative — rejected: no authentication, ≈43 % canonical coverage, one endpoint, and enum values that contradict ADR‑022; adoption would mean rewriting a domain layer that already exists and passes tests. (b) Run both in parallel behind a router — rejected: two schemas, two migration histories, two enum vocabularies, and two money representations (`Decimal(14,2)` versus integer paisa `*Minor`) would diverge further on every change, which is exactly the drift ADR‑006 and ADR‑007 exist to prevent. (c) Merge into a new third backend — rejected as premature; the audit found no capability that neither tree already has. **Framework was not a factor in the original audit:** at that time neither framework name appeared in `docs/`, and the deployment assumption named only "Node + TypeScript + Prisma + PostgreSQL", which both satisfied. Current documentation names Fastify because ADR‑026 subsequently selected `apps/api`.
- **Treatment of `backend/`.**
  - **Retain** the directory and all of its contents in place. **Do not delete, rename, or move it** under this ADR.
  - **Do not** treat it as an independently evolving production backend: no new features, endpoints, or schema changes.
  - **Inspect it selectively** for functionality worth preserving. Its reusable, framework-independent assets include the Docker Compose PostgreSQL 16 setup with healthcheck and persistent volume, the multi-stage `Dockerfile` running as a non-root `USER node`, the ESLint 9 flat config enforced with `--max-warnings 0`, the Prettier baseline, the `engines` version floor, and the *structure* of the deterministic seed pipeline (a pure `transform` separated from `persist`, plus `--dry-run` and post-write verification).
  - **Do not copy its models, migrations, enums, or services into `apps/api/`** without first reviewing compatibility and business rules. Two specific hazards: its seed maps staff passengers onto `StudentProfile` rows with `riderType: STAFF`, the exact practice ADR‑022 rejects; and it imports the quarantined legacy fee figures (`feePaid` 27,000 / `totalFee` 55,000, from `src/data/initialData.ts`) into `Invoice` and `Payment` rows, which ADR‑018 forbids.
  - Its `prisma/seed/source.ts` `require`s `../../../src/data/initialData`, coupling that backend to the React tree at runtime. Reusing the seed logic must re-establish that boundary deliberately rather than inherit it.
- **Database policy.**
  - **Preserve the existing `apps/api/` migration history exactly as applied.** Applied migrations are never edited; changes go in new migrations. `prisma db push` must not be used to bypass migration history, and the existing development database must never be reset or dropped.
  - **Do not merge the two databases and do not copy records between them.** They target different databases (`viafast_dev` versus `viafast`), so neither has overwritten the other and **no data migration is required by this decision**.
  - The four **hand-authored SQL objects** in `apps/api/prisma/migrations/20261013152115_init/migration.sql` at lines **763–797** — partial unique indexes `StudentGuardian_one_primary_per_student` (`:770`) and `RideAssignment_one_active_per_student_term` (`:777`), and CHECK constraints `RideAssignment_rider_xor` (`:785`) and `BoardingEvent_rider_xor` (`:792`) — are not expressible in Prisma and are **not** emitted by `prisma migrate diff`. The migration itself warns "**PRESERVE THIS BLOCK** if the baseline is ever regenerated." Any regenerated baseline must be diffed against those lines before it is applied.
  - Any future data migration requires an **explicit schema comparison and a reviewed migration plan first**. Note the trap that every `updated_at` column is `NOT NULL` with **no database default** (Prisma supplies the value client-side), so any non-Prisma writer — a script, a `psql` session, or a second backend — fails on insert.
- **Follow-up risks (recorded here; NOT fixed by this ADR).** The authoritative backend is the correct foundation but is **not** production-ready. Items 1, 2, 5, 6, and 9 are closed by later changes; item 3 is closed for proxy-aware configuration while retaining the documented process-local limiter caveat. Items 4, 7, and 8 remain open, and item 10 records a newly explicit policy gap:
  1. **Student enrollment status was not enforced.** — **Closed.** `requireStudentContext` ([`apps/api/src/modules/student/student.service.ts`](../../apps/api/src/modules/student/student.service.ts)) refuses with 403 `FORBIDDEN` unless the caller's own `StudentProfile.enrollmentStatus` is `ACTIVE`. `/me/ride`, `/me/ride/history`, `/me/trips`, and `/me/notifications` share that resolver; no handler or alias can skip it. `ACTIVE` is the only eligible status (`APPROVED` means seat granted, not yet riding), and the exported allowlist fails closed for future enum values. Status is re-read per request, never trusted from a token or request input. `GET /me` remains reachable but omits `activeAssignment` for ineligible Students. Covered by `apps/api/test/enrollment-gate.test.ts` (21 tests); the full suite is 135 tests across six files.
  2. **CORS and the token-signing key were misconfigured.** — **Closed for runtime configuration.** Production now requires an explicit exact-origin CORS allowlist and a stable `ACCESS_TOKEN_SECRET` of at least 32 characters; placeholders and permissive origins are refused. Dev/test may use a warned ephemeral key, and credentialed CORS remains off because refresh tokens use JSON bodies. `LOCATION_RETENTION_DAYS` is still absent from the runtime env schema and silently ignored; no retention worker exists.
  3. **Rate limiting collapsed behind a reverse proxy.** — **Closed for configurable proxy-aware deployments.** `TRUST_PROXY=false` is the secure direct-connection default; exact IPs, CIDRs, and named ranges are accepted, while `true`, hop counts, hostnames, wildcards, and `/0` are refused. With a trusted immediate peer, `req.ip` resolves to the right-most untrusted forwarded address. The limiter remains process-local/in-memory (global 300/min plus independent login and refresh limits of 10/5min by default), so multi-instance deployments still need a shared store; `/health` is exempt and CORS preflight short-circuits before limiting.
  4. **The resource-scope authorization helpers are dead code.** — **Partially closed.** Guardian↔student scoping is now exercised at runtime by `src/modules/guardian/guardian.service.ts` (link lookup scoped to the caller's own `GuardianProfile`, 404 existence masking, ACTIVE-enrollment and `canTrack` checks), covered by `apps/api/test/guardian.test.ts`. The older generic helpers in `src/security/guards.ts` (`canAccessStudent`, `assertCanAccessStudent`, `canAccessTripAsDriver`, `resolveCallerProfileIds`) remain unexercised by any endpoint — `canAccessStudent`'s PARENT branch was aligned to link-existence semantics, but driver↔trip scoping is still unproven at runtime and the Driver surface must test it before release.
  5. **The notifications endpoint narrowed the contract without documentation.** — **Closed as a documentation mismatch.** `GET /me/notifications` is explicitly documented as STUDENT-only and ACTIVE-enrollment-only, matching the implementation. Parent/Driver notification surfaces remain deferred.
  6. **No synthetic Student account could authenticate.** — **Closed.** `npm run provision:dev-student` provisions one clearly labelled synthetic Student with an Argon2id hash from `VIAFAST_DEV_STUDENT_PASSWORD`, an ACTIVE open-ended assignment, current-day inbound/return trips, and a boarding event. It refuses production/non-dev targets before writing, owns only `dev-*` rows, aborts rather than hijacking an existing account, and is idempotent. It creates no fee, payment, location, or ETA rows, so `tracking` stays `null`. Covered by `apps/api/test/dev-provisioning.test.ts` (19 tests).
  7. **Hand-authored SQL constraints must survive any baseline regeneration** — see Database policy above.
  8. **Lower-severity defects remain open:** `pg` is imported by `test/global-setup.ts` but is **not declared** in `package.json` (it currently resolves transitively through `@prisma/adapter-pg`, so a dependency-layout change can break tests); there is **no CI**, no `engines` floor, and no `.nvmrc`; `dotenv`, `tsx`, and `prisma` are devDependencies even though runtime/deployment scripts require them; `RefreshToken` rows grow without a purge job; `RideAssignment_one_active_per_student_term` omits `deleted_at IS NULL` and does not cover overlapping windows with non-NULL terms or `effectiveFrom`; `User_email_key` is case-sensitive while login matches case-insensitively, permitting duplicate addresses and a sequential scan on the Argon2-heavy path; and `/auth/logout` requires a valid access token, so an expired-access-token client must refresh before logout. The dev-provisioning test also requires `VIAFAST_DEV_STUDENT_PASSWORD` to be absent from the test process, so developers must not leave it set while running `npm test`.
  9. **Notification vehicle scope was ignored.** — **Closed for the Student REST surface.** `notificationVisibilityWhere` now AND-composes a vehicle gate with the route/trip gates: a populated `Notification.vehicleId` is visible only when that vehicle serves the caller's ACTIVE-assignment route on the current campus service date (today's `Trip.vehicleId` rows); with no active assignment or no vehicle on today's trips, only null-vehicle notifications pass. `refs.vehicleId` is exposed in the DTO. Covered by `apps/api/test/student.test.ts` scenario 7c. Residual risk: relevance is today-scoped (a vehicle that ran the route on an earlier service date is hidden). The `SetNull` broadcast-conversion risk is **closed** by migration `20261207120000_notification_refs_restrict`: all four notification ref FKs are now `onDelete: Restrict`, so hard-deleting a referenced entity is refused while a notification points at it (covered by `apps/api/test/notification-refs.test.ts`). Realtime delivery must reuse this predicate.
  10. **Guardian enrollment/tracking policy was unresolved.** — **Closed for the authorization foundation.** Approved policy: the `StudentGuardian` link itself grants guardianship; `canTrack` gates live tracking only and now defaults to **false** (migration `20261207140000_guardian_cantrack_default_false`; both databases held 0 link rows at migration time, so no existing permission changed); child transport reads require ACTIVE enrollment via the shared allowlist; unlinked children are 404-masked; only ADMIN creates/revokes links (hard delete, immediate effect; audit logging deferred). Implemented as `src/modules/guardian/guardian.service.ts` + `GET /api/v1/me/children`, covered by `apps/api/test/guardian.test.ts`. Still open: admin link CRUD/claim flow, child-scoped ride/history/fees/notifications endpoints, realtime scope.
- **Consequences.** Future API work has one home, one schema, one migration history, and one enum vocabulary. `backend/` stops accruing changes, so its divergence is **frozen rather than growing** and can be harvested for the parts listed above at any time, without urgency. Client integration can target `apps/api` as the single base URL, but wiring either client remains separate work; neither client currently calls it, and the Flutter foundation declares no HTTP client dependency. The open risks above remain the authoritative backend's responsibility and must be scheduled explicitly rather than assumed away.

---

## B. Resolution of the former open questions (Q1–Q9)

The nine questions that were **[UNRESOLVED]** at contract-freeze draft are now **approved** (Phase 2 sign-off). Each maps to a dedicated ADR above. No value was invented to close them; where the answer depends on external input (finance, university policy), the **action** is decided and the **data/policy** stays open under §B.1.

| ID | Question (abridged) | Approved decision | ADR |
|---|---|---|---|
| **Q1 ✅** | First-class `Term` entity, or a string label? | **`Term` is a first-class entity**; assignments/invoices are term-scoped and history is retained. | ADR‑017 |
| **Q2 ✅** | What are the true opening fee balances (27k vs 45k)? | **Quarantine** both legacy figures; **reconcile with university finance** before importing any authoritative balance. Do not import either number. | ADR‑018 |
| **Q3 ✅** | Campus timezone for parsing legacy local times? | **`Asia/Karachi` (UTC+5)**; store UTC, convert for local display/scheduling. | ADR‑019 |
| **Q4 ✅** | Is per-stop `demand` a planning input or stale demo data? | **Unverified demonstration data**; load is **derived** from assignments/boarding events, not imported as truth. | ADR‑020 |
| **Q5 ✅** | Raw-GPS retention window + compliance export? | **Configurable** retention; **90 days proposed** (updates the 30-day placeholder), then downsample to summaries. | ADR‑021 |
| **Q6 ✅** | Model for faculty/staff single-trip rides? | **Staff separate from students**; `StaffProfile` + lightweight `StaffRideBooking`; never fake student rows. | ADR‑022 |
| **Q7 ✅** | Distinct `REJECTED` vs `WITHDRAWN`? | **Yes — distinct route-change request statuses** (`RequestStatus` gains `WITHDRAWN`). `EnrollmentStatus` unchanged. | ADR‑023 |
| **Q8 ✅** | OTP/phone login, or email+password only? | **Email + password** initially; `phoneE164`/OTP is a documented, unimplemented extension point. | ADR‑024 |
| **Q9 ✅** | Push notifications, or in-app only? | **In-app notifications first**; design for push, implement **no** push/device-token storage this phase. | ADR‑025 |

### B.1 Residual operational caveats — still **[UNRESOLVED‑OPS]**

These are **not** design questions; they await external input and must not be represented as settled fact:

- **Fee opening balances (ADR‑018).** The reconciliation with university finance has **not** happened. Until it does, no authoritative balance exists; the seed carries only clearly-synthetic, isolated examples. **Never** treat a seeded amount as a real balance.
- **GPS retention window (ADR‑021).** **90 days is a proposal, not a confirmed legal or university policy.** The exact window and any per-trip raw-export compliance obligation remain open. The intended design is configurable, but `LOCATION_RETENTION_DAYS` is currently inert and no retention worker exists.
- **Demand-planning figures (ADR‑020).** Legacy per-stop demand stays **unverified** until the transport office validates it; it is not imported and not shown as authoritative.
- **[UNRESOLVED‑OPS] Guardian link management.** The authorization policy is now decided and implemented (link = guardianship, ACTIVE enrollment = transport, `canTrack` default false = tracking only; see ADR‑026 risk 10). What remains open is operational: no ADMIN link CRUD endpoints or guardian-claim flow exist yet, revocation has no audit trail (hard delete by design for now), and realtime scope for guardians is unbuilt. Links must only be created by ADMIN once those endpoints exist; do not bulk-import links with tracking enabled.

---

## C. Decision → audit traceability

| Canonical decision | Fixes audit issue(s) |
|---|---|
| ADR‑002 (surrogate keys) | 1, 2, 5, 15, 18 |
| ADR‑003/008 (server-side authz) | 5, 17 (identity/scope) |
| ADR‑006 (derived money) | 4, 20, 21 |
| ADR‑007 (derived position/occupancy/ETA) | 9, 13 |
| ADR‑005/016 (time + naming) | 10, 16, 22 |
| Trip-centric status/direction (domain-model §3.2/§4.2) | 12 |
| `BoardingEvent` (domain-model §4.4) | 11 |
| Structured notifications (domain-model §7.2) | 7, 8 |
| `StaffProfile` separation (domain-model §2.3) | 18 |
| Server-assigned ids + persistence (ADR‑009) | 19 |

No decision above requires changing the existing React app. They define the canonical target and its rationale; [`api-contract.md`](./api-contract.md) records the subset implemented today. No legacy React import has been executed. See [`data-integrity-audit.md`](./data-integrity-audit.md) §"Migration sequencing" for the checklist that would apply to a future authorized import.
