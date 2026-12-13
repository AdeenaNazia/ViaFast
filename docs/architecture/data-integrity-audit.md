# ViaFast — Data Integrity Audit (legacy React → canonical backend)

Status: **Historical read-only findings.** No React source, type, or seed file was modified to produce this document. The findings describe the legacy `src/` prototype, not the current `apps/api` implementation. Source/line references reflect the audit-time tree; its tracking refactor is now committed.
Purpose: list the concrete integrity problems in `src/types.ts` + `src/data/initialData.ts` + `src/App.tsx`, give the **canonical representation** (from [`domain-model.md`](./domain-model.md)), and state the **migration implication** for each.

**Current backend context:** `apps/api` now has real authentication, PostgreSQL persistence, and Student read endpoints. The canonical Prisma schema/migrations are implemented, but most operational write services remain deferred. Where this audit says a fix "is" or "should be" enforced, consult [`domain-model.md`](./domain-model.md) §9 for what is actually enforced today.

Sources inspected at audit time:
- `src/types.ts` (all interfaces/enums)
- `src/data/initialData.ts` (all seed arrays)
- `src/App.tsx` (state, handlers, mock auth, simulation loop)
- `src/tracking/{types,status,eta,geo,useLiveTracking,simulatedTrackingProvider}.ts`
- `src/utils/aiEngines.ts` (`calculateSmartETA`, per-route utilization)
- Role shells `src/apps/{ParentApp,AdminApp,DriverApp}.tsx`

Severity legend: **🔴 Critical** (silent data corruption / broken joins), **🟠 High** (semantic ambiguity that will propagate), **🟡 Medium** (normalization/derivation), **⚪ Low** (cosmetic/consistency).

---

## Summary table

| # | Issue | Severity | Legacy evidence | Canonical fix |
|---|---|:--:|---|---|
| 1 | Route-change `studentId` mixes registration number and internal id → approvals reassign nobody | 🔴 | `initialData.ts:804`, `App.tsx:236,278` | `RouteChangeRequest.studentId` = surrogate FK |
| 2 | Denormalized `currentStopName`/`requestedStopName` drift from the student's real stop | 🔴 | `initialData.ts:808,821`, `App.tsx:240-242` | Store `requestedStopId`; read current from assignment |
| 3 | Vehicle↔route↔driver assignment duplicated across 4 entities (8 fields); swaps desync them | 🔴 | `types.ts:28-29,42-43,55-56,120-122`, `App.tsx:379-389` | Assignment on `Trip`; swap/audit write service deferred |
| 4 | Fee model: 4 overlapping fields; global installment schedule contradicts per-student `feePaid` | 🔴 | `types.ts:80-83`, `initialData.ts:777-799` vs `318-321` | Exact `Decimal` ledger; derived balances, maintained status cache |
| 5 | Parent identity is `parentPhone` string; children linked by phone match | 🔴 | `types.ts:76-77`, `ParentApp.tsx` (`parentPhone` filter) | `GuardianProfile` + `StudentGuardian`; Parent API/policy deferred |
| 6 | Empty-string foreign keys for reserve vehicle/driver | 🟠 | `initialData.ts:72,146` | NULL for absent references; no live assignment on route/vehicle/driver |
| 7 | Dangling/incorrect vehicle reference in a notification (`B-07` vs `Coaster # 7101`) | 🟠 | `initialData.ts:705-706` | Schema supports `vehicleId`; API authorizes and exposes it (today-scoped); ref FKs now `Restrict` — deletion risk closed |
| 8 | Notifications embed entities as free text; `targetRole`/`type` are `union \| string`; `read` is global | 🟠 | `types.ts:229,233,234`, `initialData.ts:697` | Closed enums, structured refs, per-user reads; writes deferred |
| 9 | Position stored on both `Vehicle` and `ActiveTrip`; sim updates only trips → divergence | 🟠 | `types.ts:46-47,131-132`, `App.tsx:105-134` | `LocationUpdate` schema; backend ingestion/projection deferred |
| 10 | Timestamps are display/relative strings (`"10 mins ago"`, `"Today"`, `"7:15 AM"`) | 🟠 | `initialData.ts:620,725,512,689` | ISO‑8601 UTC `timestamptz`; campus zone `Asia/Karachi` |
| 11 | `journeyStatus` is one mutable field — no per-trip, no history, redundant `Picked Up`/`On Board` | 🟠 | `types.ts:5,78`, `App.tsx:159-162` | `BoardingEvent` schema; transition writes/idempotency deferred |
| 12 | `Route.status`/`Route.direction` are static but represent live/per-trip state | 🟠 | `types.ts:26,31`, `initialData.ts:226` vs `539` | Status/direction on `Trip`; `Route` is a template |
| 13 | Stop `demand` (34) vs AI "booked" (27) vs actual seeded students (4) — three load numbers | 🟡 | `initialData.ts` route‑2 stops vs `597` | Derived registered/onboard counts; no Admin summary endpoint yet |
| 14 | Return-trip times non-monotonic on the forward-ordered stop list | 🟡 | `initialData.ts:168,180` | One inbound order; reverse return; timing validation deferred |
| 15 | `TripPassenger`/`StaffPassenger` use stop **names** as references | 🟡 | `types.ts:95-96,111-112` | Stop FKs (`stopId`) |
| 16 | Enum drift: `tripType 'Morning'/'Return'` vs `'morning'/'return'`; history `status` ≠ `JourneyStatus` | 🟡 | `types.ts:3,241,248` | Single `TripDirection`; single journey enum |
| 17 | No `User`/auth entity; `Role` includes `'landing'`; auth is a mock picker | 🟠 | `types.ts:1`, `App.tsx:494-513` | `User` + role profiles; real auth now exists in `apps/api` |
| 18 | Staff injected into `students[]` with duplicated `studentId 'FACULTY-01'` + fabricated stop id | 🟠 | `App.tsx:305-324` | Separate `StaffProfile` / `StaffRideBooking` |
| 19 | Client-generated ids `…-${Date.now()}` (collision-prone); no persistence (refresh resets) | 🟡 | `App.tsx:196,235,306,405`, `App.tsx:46-53,568` | Persistent backend exists; React remains non-persistent |
| 20 | `feeStatus` binary `Paid/Pending` can't express partial payment | 🟡 | `types.ts:82`, `initialData.ts:320` | `InvoiceStatus` cache incl. `PARTIAL`/`OVERDUE` |
| 21 | Payment notification hardcodes "Rs. 28,000" regardless of actual balance | 🟡 | `App.tsx:224` | Message composed from the real payment amount |
| 22 | ETA field renamed across the seam (`confidencePercent` → `etaConfidence`) | ⚪ | `aiEngines.ts:21` vs `tracking/types.ts:67` | Canonical `confidencePercent`; backend ETA service deferred |

---

## Detailed findings

### 🔴 1. Route-change requests key on two different id spaces
**Problem.** `RouteChangeRequest.studentId` holds the **registration number** in seed data — `req-1.studentId = '22F-3891'` (`initialData.ts:804`), which equals `Student.studentId` (`initialData.ts:306`), not `Student.id` (`'stu-1'`, `initialData.ts:305`). But the runtime path writes the **internal id**: `handleRequestRouteChange` sets `studentId: currentStudent.id` (`App.tsx:236`). The approval path then matches on the internal id: `s.id === req.studentId` (`App.tsx:278`).
**Consequence (verified by reading the code paths):** approving seeded `req-1`/`req-2` compares `'stu-x' === '22F-3891'` → never true → **no student is reassigned**, yet the request is marked `Approved`. A silent correctness bug.
**Canonical.** `RouteChangeRequest.studentId` is always the **surrogate FK** to `StudentProfile.id` (domain-model §7.3). Registration number is a display-only UNIQUE attribute, never a key (ADR‑002).
**Migration implication.** The canonical schema already enforces `RouteChangeRequest.studentId` as an FK to `StudentProfile.id`. A future importer must map registration-number-shaped legacy values (`\d{2}[A-Z]-\d+`) through `studentNumber`, map values already internal directly, and quarantine unresolved keys rather than mixing id spaces.

### 🔴 2. Denormalized stop names contradict the source records
**Problem.** `req-1.currentStopName = 'BCG Chowk'` (`initialData.ts:808`), but the referenced student `22F-3891` (Sarah Ahmed, `stu-1`) has `pickupStopId = 'r2-s6'` = **"Dera Adda Chowk"** (`initialData.ts:312`, name at `201`). `req-2.currentStopName = 'Bilal Chowk'` (`initialData.ts:821`) but student `24F-5531` (Bilal Khan, `stu-4`) is at `'r2-s1'` = **"Dreem Garden"** (`initialData.ts:374`, name at `196`). The runtime default makes it worse: `currentStopName: currentRoute.stops[0].name` (`App.tsx:240`) — the *first* stop, not the student's pickup stop.
**Canonical.** Store `requestedStopId` (FK → `RouteStop`); the *current* stop is read from the student's active `RideAssignment.pickupStopId`, never stored on the request (domain-model §7.3).
**Migration implication.** The canonical request model already omits the four denormalized name/roll columns. A future importer should resolve legacy `requestedStopName` → `requestedStopId` by name lookup within the requested route and quarantine any value that does not resolve; it must not copy the contradictory `currentStopName`.

### 🔴 3. Vehicle ↔ route ↔ driver assignment is stored 4× and desyncs on swap
**Problem.** The same triple is duplicated across:
- `TransportRoute.busId` + `.driverId` (`types.ts:28-29`)
- `Vehicle.assignedRouteId` + `.assignedDriverId` (`types.ts:42-43`)
- `Driver.assignedVehicleId` + `.assignedRouteId` (`types.ts:55-56`)
- `ActiveTrip.routeId` + `.busId` + `.driverId` (`types.ts:120-122`)

Seeds are consistent (`route-1 ↔ veh-1 ↔ drv-1`), but the breakdown-replacement handler updates only some copies: it flips `Vehicle.status` and sets `Route.busId = reserveVehicle.id` (`App.tsx:379-389`) while leaving `Vehicle.assignedRouteId`, `Driver.assignedRouteId`, and the running `ActiveTrip.busId` untouched. After one swap the four sources disagree.
**Canonical.** Assignment lives **only** on `Trip.vehicleId` / `Trip.driverId` (the concrete run) (domain-model §4.2). `Route`/`Vehicle`/`DriverProfile` carry no live assignment. A future swap service must update the trip and write an `AuditEvent`; neither the swap endpoint nor an `AuditEvent` writer is implemented.
**Migration implication.** During any future import, derive each `Trip`'s vehicle/driver from the seed's route triple (they agree today). Delete the redundant legacy columns. Re-express "reserve" as `Vehicle.status = RESERVE` with no trip assignment, not `assignedRouteId = ''`.

### 🔴 4. Fee model: four overlapping fields and a schedule that contradicts per-student paid amounts
**Problem.** `Student` carries `feePaid?`, `totalFee?`, `feeStatus?`, `feeAmount?` (`types.ts:80-83`). `feeAmount` is just `totalFee − feePaid` (derivable, drifts). The **global** `SEMESTER_INSTALLMENTS` = 30000 + 15000 + 10000 = 55000 (`initialData.ts:777-799`) with installments 1–2 marked `Paid` ⇒ **45000 paid**, yet every "Pending" student records `feePaid: 27000` / `feeAmount: 28000` (e.g. `initialData.ts:318-321`). **45000 ≠ 27000.** The installment schedule is a single array not linked to any student, so it cannot reflect individual payment histories.
**Canonical.** `FeeInvoice` (per student per term) → `Installment[]` → `Payment[]`. Amounts use exact PostgreSQL `numeric(14,2)` / Prisma `Decimal`, never float. `paidAmountPkr` and `balancePkr` are derived from confirmed payments. `InvoiceStatus` is a stored, maintained cache rather than independent truth; no billing service currently maintains it (domain-model §6, §9). The invariant `SUM(installments) == invoice.total` still applies.
**Migration implication.** If a legacy import is authorized, create one invoice per student per term and installments from the term template (not one shared array), then recompute balances/status from confirmed payments. The 27000/45000 discrepancy requires a university-finance decision under ADR‑018 — **flag for finance, do not guess**.

### 🔴 5. Guardians have no identity; children are linked by matching phone strings
**Problem.** A parent exists only as `Student.parentName?` + `Student.parentPhone?` (`types.ts:76-77`). `ParentApp.tsx` builds the sibling list with `students.filter(s => s.parentPhone === phone)`. Phone-as-foreign-key breaks when a number changes, is shared, or is formatted inconsistently (`'0301-7894561'` vs E.164), and cannot represent M:N cleanly or per-guardian permissions.
**Canonical.** `GuardianProfile` (a `User` with `primaryRole=PARENT`) linked via `StudentGuardian` (M:N, with `isPrimary`, `canTrack`) (domain-model §1.3–1.4).
**Migration implication.** For each distinct legacy `parentPhone`, a future importer could create a `GuardianProfile` + `User` (invite flow), then a `StudentGuardian` row per student sharing that phone, with phones normalized to E.164. The `canTrack` column now defaults to **false** (migration `20261207140000_guardian_cantrack_default_false`) and gates live tracking only; an importer must still set tracking permission deliberately and only via ADMIN action. The guardian authorization policy is decided and its foundation implemented (`/me/children` + shared resolver); admin link CRUD, the claim flow, and realtime guardian scope remain deferred.

### 🟠 6. Empty-string foreign keys
**Problem.** `drv-reserve.assignedRouteId = ''` (`initialData.ts:72`) and `veh-reserve.assignedRouteId = ''` (`initialData.ts:146`). An empty string is neither a valid FK nor NULL, so joins silently drop and `NOT NULL` checks pass spuriously.
**Canonical.** Absent references are **NULL**, never `''` (domain-model §9 invariant table). Reserve is represented by vehicle/driver status with no live trip assignment.
**Migration implication.** Convert `''` → NULL on import; retain FK constraints that reject dangling references.

### 🟠 7. Dangling vehicle reference in seed notification
**Problem.** `notif-3` title says **"Bus B-07 Approaching Stop"** while its body says **"Coaster # 7101"** (`initialData.ts:705-706`). No vehicle `B-07` exists in `INITIAL_VEHICLES` (`initialData.ts:79-152`). The title references a non-existent entity.
**Canonical.** The canonical schema supports `Notification.vehicleId` and a structured `refs.vehicleId` projection (domain-model §7.2). **Implemented:** the Student notification predicate now authorizes `vehicleId` — a vehicle-scoped notification is visible only to Students whose ACTIVE assignment's route is served by that vehicle on today's trips — and the DTO exposes `refs.vehicleId`. The ref FKs are `onDelete: Restrict` (migration `20261207120000_notification_refs_restrict`): hard-deleting a referenced entity is refused while a notification points at it, so a targeted notification can never silently become an untargeted broadcast. Soft-delete the entity or remove its notifications first.
**Migration implication.** Legacy free-text notifications can't be reliably re-linked; a future import could retain them as historical `INFO` notifications **without** refs, or drop them. Do not map ambiguous prose to a vehicle merely to fill the new FK.

### 🟠 8. Notifications are weakly typed, entity-blind, and globally read
**Problem.** `NotificationItem.targetRole` is `'student'|'parent'|'driver'|'admin'|'all'| string` and `type` is `... | string` (`types.ts:229,233`) — the `| string` escape hatch defeats the union (any value type-checks). Entities are embedded in prose (`"Hamza Tariq (23F-1102) … Coaster # 7101"`, `initialData.ts:697`) with no FKs, so they can't be filtered or authorized per resource. `read: boolean` is a single global flag (`types.ts:234`) — one user reading clears it for everyone.
**Canonical.** Closed enums `NotificationType`/`Severity`; structured `refs{tripId,routeId,vehicleId,studentId}`; per-user read state via `NotificationRead(notificationId,userId)` (domain-model §7.2; api §4). The implemented Student read endpoint returns all four refs and derives `read` from `NotificationRead`; there is no read-state write endpoint yet.
**Migration implication.** Map legacy `type` strings to the closed enum (unknown → `INFO`); drop the global `read`; create per-recipient `NotificationRead` rows only where read state is known. Do not imply that fetching a notification marks it read — that write remains deferred.

### 🟠 9. Position duplicated on Vehicle and ActiveTrip, and they diverge
**Problem.** `Vehicle.currentLat/currentLng` (`types.ts:46-47`) and `ActiveTrip.currentLat/currentLng` (`types.ts:131-132`) both claim to be "where the bus is". The simulation loop mutates **only** `activeTrips` (`App.tsx:105-134`); `Vehicle.currentLat/Lng` stays frozen at seed. Two sources of truth that disagree the moment the sim runs.
**Canonical.** Position is telemetry: append-only `LocationUpdate` keyed to `vehicleId` (+`tripId`); "current position" is the latest fix projected into `VehicleTrackingView` (domain-model §5.1, §5.3; realtime §6.1). The tables exist, but there is no backend tracking provider, ingestion endpoint, retention worker, or projection service; `/me/ride.tracking` is always `null`.
**Migration implication.** Delete `currentLat/Lng` from both legacy `Vehicle` and `ActiveTrip`. If historical fixes are ever imported, preserve their recorded time and provenance; do not present seed/simulator coordinates as a live backend feed.

### 🟠 10. Timestamps are display/relative strings
**Problem.** Times are human strings, several **relative/lossy**: `AIRecommendation.createdAt = '10 mins ago'` (`initialData.ts:620`), `TransportHistoryItem.date = 'Today (Morning)'` (`initialData.ts:725`), `StaffPassenger.date = 'Today'` (`initialData.ts:477`), trip `startedAt = '7:15 AM'` (`initialData.ts:512`), notification `timestamp = '07:15 AM'` (`initialData.ts:689`), dates like `'04 Sep 2026'` (`initialData.ts:810`), `'15 Aug 2026'` (`initialData.ts:782`). Mixed 12h/24h. Meanwhile the tracking layer uses **epoch ms numbers** (`tracking/types.ts:61`). Two incompatible time models; relative strings can't be stored, sorted, or compared.
**Canonical.** All timestamps ISO‑8601 UTC `timestamptz` (domain-model §0; ADR‑005). Display formatting is a client concern.
**Migration implication.** Relative strings ("Today", "10 mins ago") have **no recoverable absolute value** — they must be regenerated at import time relative to the migration timestamp, or dropped. Parse absolute local times (`'04 Sep 2026'`, `'7:15 AM'`) using the resolved campus timezone **`Asia/Karachi`** (ADR‑019), then store UTC.

### 🟠 11. Journey status is a single mutable field with no history
**Problem.** `Student.journeyStatus` is one value (`types.ts:78`) overwritten globally by `handleUpdateStudentStatus` (`App.tsx:159-162`). It cannot represent morning vs return simultaneously, keeps no history, and `'Picked Up'` vs `'On Board'` are redundant (`types.ts:5`). `TransportHistoryItem.status` uses a *different* enum (`'Picked Up'|'Completed'|'Absent'`, `types.ts:248`).
**Canonical.** Append-only `BoardingEvent` per (trip, rider) with a defined transition graph; current status = latest event (domain-model §4.4). The schema stores these events and Student reads derive status/history from them. Append-only behavior is an application convention, not a database prohibition on update/delete; boarding-write transition enforcement and idempotency are deferred (api §8–9).
**Migration implication.** A future import could seed one `BoardingEvent` per rider on the current trip; legacy `lastBoardedTime`/`lastDroppedTime` would become event `occurredAt`. Collapse `Picked Up`+`On Board` → `BOARDED`.

### 🟠 12. Route carries live/per-trip state as static fields
**Problem.** `TransportRoute.direction = 'Inbound to Campus'` (`types.ts:26`; every seed route is inbound) and `TransportRoute.status = 'On Time'|'Delayed'|…` (`types.ts:31`) are static template fields, but direction is per-run and status is live. `route-3.status = 'Delayed'` (`initialData.ts:226`) duplicates `trip-3.status = 'Delayed'` (`initialData.ts:539`) — two sources for the same fact, and the route can't express its return run.
**Canonical.** `Route` is a static template (code, name, color, ordered stops). `direction` and `status` live on `Trip` (domain-model §3.2, §4.2).
**Migration implication.** The canonical `Route` already omits `direction`/`status`. A future importer should derive each legacy route's inbound `Trip` and add the reverse-order return `Trip`, mapping legacy `Route.status`/`ActiveTrip.status` → `TripStatus` (`On Time`→`IN_PROGRESS` w/ `delayMinutes=0`; `Delayed`→`IN_PROGRESS` w/ `delayMinutes>0`; `Completed`→`COMPLETED`; `Standby`→`SCHEDULED`).

### 🟡 13. Three conflicting notions of "load"
**Problem.** Route‑2 stop `demand` values sum to **34** (`initialData.ts:196-212`); the AI recommendation states **27 booked / 30** (`initialData.ts:597`); only **4** students are actually seeded on route‑2 (`stu-1..4`). Separately, `App.tsx:96` computes `utilizationPercent = students.length / activeCapacity` (global, includes injected staff), and the tracking provider's `occupancy.registered = students.filter(s => s.routeId === route.id).length` (`simulatedTrackingProvider.ts:125`) — a *booking* count labeled "occupancy". None of these agree, and "occupancy" is really "registered", not "on board".
**Canonical.** Two explicit computed metrics (domain-model §5): `registeredCount` (active `RideAssignment`s for the route) and `onboardCount` (`BOARDED − ALIGHTED` for the trip). `RouteStop.demand` is not stored in the canonical schema. Global utilization belongs to a future Admin report aggregate; no `/admin/summary` endpoint is implemented.
**Migration implication.** Do not import `demand` as authoritative. Recompute utilization from assignments/events when a reporting service is built. ADR‑020 resolves the classification: the legacy figures are **unverified demonstration data**, pending transport-office validation.

### 🟡 14. Return-trip schedule is non-monotonic on the forward-ordered stop list
**Problem.** Stops are ordered for the inbound run (`sequence` 1..N, Campus last). But `returnTime` on Campus (`r1-s13`) is `'3:30 PM'` (`initialData.ts:180`) — **earlier** than the first stop's `returnTime '3:40 PM'` (`initialData.ts:168`). The return trip physically departs Campus first and reaches the other stops later, i.e. in **reverse** sequence, yet the data stores return times against the forward order with no explicit reversal. Consumers must know to reverse.
**Canonical.** Store one inbound-ordered stop list; the return order is the reverse; `scheduledReturnTime` must be monotonic in the reversed order (domain-model §3.3). Cross-table ordering and return-time validation are not currently enforced by the database or an API write service.
**Migration implication.** A future importer must validate each route's return times after reversing and quarantine any that remain non-monotonic. `sequence` and array order must be reconciled (they agree in seed but nothing enforces it).

### 🟡 15. Passenger records reference stops by name
**Problem.** `TripPassenger.pickupStop`/`.dropStop` (`types.ts:111-112`) and `StaffPassenger.pickupStop`/`.dropStop` (`types.ts:95-96`) are **name strings** (e.g. `'Railway Station'`, `'Campus'`, `initialData.ts:475-476`). Names aren't unique across routes (e.g. "Campus", "Northern Bypass Chowk" appear on multiple routes), so they can't be joined.
**Canonical.** `BoardingEvent.stopId` / `RideAssignment.pickupStopId` are FKs (domain-model §4).
**Migration implication.** Resolve legacy stop names to `RouteStop.id` **scoped by the record's route**; ambiguous names need route context to disambiguate.

### 🟡 16. Enum drift across the same concepts
**Problem.** `TripType = 'morning'|'return'` (`types.ts:3`) vs `TransportHistoryItem.tripType = 'Morning'|'Return'` (`types.ts:241`). `StudentJourneyStatus` (`types.ts:5`) vs `TransportHistoryItem.status` (`'Picked Up'|'Completed'|'Absent'`, `types.ts:248`). Same concepts, divergent literal sets/casing.
**Canonical.** Single `TripDirection = INBOUND|RETURN`; single journey enum on `BoardingEvent` (domain-model §4.2, §4.4).
**Migration implication.** Deterministic case/value maps at import (`morning→INBOUND`, etc.); reject unmapped values into a quarantine list rather than defaulting silently.

### 🟠 17. No user/auth entity; `Role` conflates a UI screen with identity
**Problem.** `Role = 'student'|'parent'|'driver'|'admin'|'landing'` (`types.ts:1`) — `'landing'` is a screen, not a person. There is no `User`; identity fields (name/email/phone) live on `Student`/`Driver`. Auth is a mock picker: `handleSelectUser` just sets `currentRole` from `AuthModal` (`App.tsx:494-513`) with no credentials or session.
**Canonical.** `User` (auth principal) + role profiles; `primaryRole` excludes `landing` (domain-model §1.1). **Implemented:** `apps/api` now has email/password login, HS256 access tokens, rotating opaque refresh tokens, logout, and per-request role/status re-validation. Public registration, password reset, Parent/Driver endpoints, and role-profile management remain deferred.
**Migration implication.** A future legacy import must create a `User` per student/driver/guardian/admin and move identity fields off the profiles; the landing screen remains a client route, not a role. Do not migrate the mock role picker as authentication state.

### 🟠 18. Staff riders are injected into the student roster
**Problem.** `handleConfirmStaffRide` builds a **`Student`** object (`isStaff:true`) with a duplicated `studentId:'FACULTY-01'` for every staff rider and a **fabricated** `pickupStopId: \`${booking.routeId}-s1\`` (string-concatenated, assumes the `route-N-sM` id format), then pushes it into `students[]` (`App.tsx:305-324`). A separate `StaffPassenger` type + seed already exist (`types.ts:90`, `initialData.ts:469-498`) but aren't used here. Staff pollute the student roster and the global utilization count.
**Canonical.** `StaffProfile` (+ `StaffRideBooking` for single trips) distinct from `StudentProfile` (domain-model §2.3). Stop references are FKs, never concatenated strings.
**Migration implication.** A future importer would migrate `INITIAL_STAFF_PASSENGERS` to `StaffProfile`; do not import runtime-injected pseudo-students. If ULIDs replace `route-N-sM`, any code synthesizing stop ids must be removed.

### 🟡 19. Client-generated, collision-prone ids and no persistence
**Problem.** Runtime ids are `notif-${Date.now()}` (`App.tsx:196`), `rc-${Date.now()}` (`App.tsx:235`), `staff-${Date.now()}` (`App.tsx:306`), `trip-extra-${Date.now()}` (`App.tsx:405`) — two events in the same millisecond collide. All React state is `useState` seeded from `INITIAL_*` (`App.tsx:46-53`) and `onResetSimulation` restores `INITIAL_ACTIVE_TRIPS` (`App.tsx:568`); a browser refresh loses everything. This confirms the **React client remains a frontend prototype**; it does not describe `apps/api`, which persists to PostgreSQL.
**Canonical.** Server-assigned **ULIDs** for canonical entities (domain-model §0), with real persistence in Postgres. Development fixture ids are intentionally stable `dev-*` values for idempotent cleanup, not a general client-id strategy.
**Migration implication.** Production create paths must assign ids server-side; clients never mint them. No React runtime ids survive a refresh, so there is nothing to migrate from that in-memory state.

### 🟡 20. Binary fee status can't represent partial payment
**Problem.** `feeStatus: 'Paid' | 'Pending'` (`types.ts:82`) while a student has `feePaid: 27000` of `totalFee: 55000` and is labeled `'Pending'` (`initialData.ts:318-320`). Partially-paid is indistinguishable from unpaid.
**Canonical.** `InvoiceStatus = UNPAID|PARTIAL|PAID|OVERDUE` is a stored, maintained cache based on payments + due dates (domain-model §6.1); `paidAmountPkr` and `balancePkr` remain derived. No billing endpoint or cache-maintenance service exists yet.
**Migration implication.** Recompute the cache from the confirmed payment ledger at import; legacy `feeStatus` is not trusted.

### 🟡 21. Payment confirmation message hardcodes an amount
**Problem.** `handlePayFee` sets the student fully paid (`feePaid = totalFee||55000`, `App.tsx:217`) but the notification says **"Rs. 28,000 received"** (`App.tsx:224`) regardless of the actual amount paid. The message is decoupled from the data.
**Canonical.** A future billing/notification service should compose messages from the persisted `Payment.amountPkr` (domain-model §7.2); no billing endpoint or notification write service currently exists.
**Migration implication.** Generate copy from real amounts; no fixed literals.

### ⚪ 22. ETA field renamed across the tracking seam
**Problem.** `calculateSmartETA` returns `confidencePercent` (`aiEngines.ts:21`) but `VehicleTracking` exposes `etaConfidence` (`tracking/types.ts:67`). Harmless today, but a rename that a shared contract should pin down.
**Canonical.** Standardize on `confidencePercent` (domain-model §5.2); the proposed realtime ETA event uses it (realtime §6.4). No backend ETA service or ETA event is implemented, and `/me/ride` does not return an ETA.
**Migration implication.** Future Flutter/React backend clients should read `confidencePercent`; keep `etaConfidence` as a documented client-side alias only if needed during transition.

---

## Migration sequencing (historical recommendation, not execution)

No legacy React data import has occurred. The canonical Prisma schema and committed migrations already exist in `apps/api`; ADR‑026 requires their history to be preserved. This section is therefore a **future import checklist**, not a claim that migration is pending to create the schema.

If a legacy import is authorized later, the safe order is:

1. **Review the existing canonical schema and migrations** against domain-model §9. Preserve applied migrations and add new ones only for reviewed changes; do not use `prisma db push` to bypass history.
2. **People & identity first** (`User`, profiles, `StudentGuardian`) — everything else FKs to these. Guardian enrollment/tracking policy is decided (link = guardianship, ACTIVE enrollment = transport, `canTrack` default false = tracking only); the invitation/claim flow must still be built before importing links.
3. **Network** (`Route`, `RouteStop`) with ordering/return-time validation in the importer or a future write service.
4. **Assignments** (`RideAssignment`) — resolving stop-name → stop-id scoped by route (issues 2, 15).
5. **Billing** (`FeeInvoice`/`Installment`/`Payment`) — only after **finance sign-off** on opening balances (issue 4; ADR‑018).
6. **Trips & recorded events** (`Trip`, `BoardingEvent`, and only genuinely historical `LocationUpdate` rows) — normalize position/status without presenting imported telemetry as live (issues 9, 11, 12).
7. **Operational records** (`Incident`, `Notification`, `RouteChangeRequest`, `AuditEvent`) — structured refs only where deterministically resolvable.
8. **Quarantine, don't guess:** any legacy value that can't be deterministically mapped (relative timestamps, ambiguous stop names, the 27k/45k fee conflict) goes to a review list for a human decision — never silently defaulted.

**Cross-cutting rule:** the React app resets on refresh, so its in-memory state is not a production data source; only seed fixtures and their embedded assumptions are candidates for review. `apps/api` is persistent, but no legacy dataset has been imported into it. This audit informs future import and write-service work; it is not a prerequisite for using the implemented authentication and Student read APIs.

See [`architecture-decisions.md`](./architecture-decisions.md) for the rationale behind each canonical choice and the remaining operational caveats.
