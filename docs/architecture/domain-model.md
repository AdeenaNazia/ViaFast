# ViaFast — Canonical Domain Model

Status: **Canonical semantics with an implemented PostgreSQL schema**. `apps/api/prisma/schema.prisma` and its migrations implement the persisted entities; `apps/api` currently exposes authentication, identity, health, and Student read endpoints. The remaining operational/billing/admin surfaces are deferred.
Scope target: a single university campus transport operation with **1–10 buses**.
Companion docs: [`api-contract.md`](./api-contract.md), [`realtime-contract.md`](./realtime-contract.md), [`data-integrity-audit.md`](./data-integrity-audit.md), [`architecture-decisions.md`](./architecture-decisions.md).

This document defines entity semantics and intended wire vocabulary. For persisted field types, nullability, defaults, and physical constraints, the authoritative [`apps/api/prisma/schema.prisma`](../../apps/api/prisma/schema.prisma) and migration SQL win. An entity existing in the schema does **not** imply that an API endpoint or write service exists for it.

---

## 0. Global conventions

| Concern | Decision |
|---|---|
| Primary keys | Opaque **ULID** strings (26 chars, lexicographically time-ordered), e.g. `01J9ZK...`. Column name is always `id`. |
| Business keys | Registration number, phone, plate, licence, route code are **UNIQUE attributes**, never foreign keys. See ADR‑002. |
| JSON wire naming | **camelCase** (matches existing React code and Flutter `json_serializable`). |
| DB column naming | **snake_case**; Prisma maps `@map`/`@relation`. |
| Timestamps | **ISO‑8601 UTC** on the wire (`2026-10-11T07:15:00Z`); `timestamptz` in Postgres. Never display strings like `"7:15 AM"` or `"10 mins ago"`. See ADR‑005. |
| Money | Exact PKR `numeric(14,2)` / Prisma `Decimal`, never float. Wire fields retain `amountPkr`. Paid/balance values are derived from the payment ledger; invoice/installment statuses are maintained caches. See ADR‑006. |
| Coordinates | `latitude` / `longitude` as `double precision` (WGS‑84). Field names are spelled out on the wire (existing code mixes `lat`/`lng`). |
| Soft delete | `deletedAt timestamptz NULL` on Route, Vehicle, and RideAssignment; hard delete elsewhere unless a relation's `onDelete` says otherwise. |
| Enums | UPPER_SNAKE on the wire (e.g. `IN_PROGRESS`). Existing code uses Title Case / camelCase inconsistently; the audit maps old→new. |

> **Resolved decision (ADR‑017):** term/semester is a first-class `Term`; assignments and invoices reference it. The free-text `StudentProfile.semester` remains a display label, not the historical scope key.

---

## 1. Identity, roles, and permissions

The React prototype has no backend `User` entity — identity there is smeared across `Student`, `Driver`, and a mock role picker in `App.tsx`. The authoritative backend now separates **authentication identity** (`User`) from **role profiles**.

### 1.1 `User`
Authentication principal. One per human login.

| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `email` | string | ✓ | UNIQUE (case-sensitive at the database); login lookup is case-insensitive |
| `phoneE164` | string | – | UNIQUE when present; exact-match alternate login identifier |
| `passwordHash` | string | – | argon2id; NULL for future OTP-only accounts. **Never** plaintext. |
| `primaryRole` | `UserRole` | ✓ | Governs default landing experience; re-read from the database on every authenticated request |
| `status` | `UserStatus` | ✓ | Lifecycle; only `ACTIVE` users may authenticate or refresh |
| `lastLoginAt` | timestamptz | – | Updated on successful login |
| `createdAt` / `updatedAt` | timestamptz | ✓ | |

- Indexes: `UNIQUE(email)`, `UNIQUE(phoneE164)` (PostgreSQL unique indexes permit multiple NULLs), `INDEX(primaryRole, status)`.
- `UserRole` = `STUDENT | PARENT | DRIVER | ADMIN | STAFF`. **`landing` is removed** — it is a UI screen, not an identity (existing `Role` type conflates them).
- `UserStatus` = `INVITED | ACTIVE | SUSPENDED | DEACTIVATED`.
- Transitions: `INVITED → ACTIVE → SUSPENDED → ACTIVE`; `ACTIVE/SUSPENDED → DEACTIVATED` (terminal). These are the intended lifecycle; transition endpoints are not implemented yet.

A `User` is intended to link to **at most one** role profile (`StudentProfile`, `DriverProfile`, `GuardianProfile`, `StaffProfile`) via that profile's `userId`. An `ADMIN`/`STAFF` user may have no rider profile. This cross-table exclusivity is not enforced by a database constraint; the current principal loader selects the first available profile in Student → Guardian → Driver → Staff order.

### 1.1a `RefreshToken` (implemented session persistence)
Access tokens are stateless HS256 JWTs and are not stored. Refresh tokens are opaque 384-bit random values; only their SHA‑256 hashes are persisted.

| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `userId` | ULID | ✓ | FK → `User`, cascade |
| `familyId` | ULID | ✓ | Groups a rotating chain; reuse revokes the family |
| `tokenHash` | string | ✓ | UNIQUE SHA‑256 hex of the raw token; raw value never stored |
| `parentTokenId` | string | – | Predecessor in the rotation chain |
| `expiresAt` | timestamptz | ✓ | Default refresh lifetime 30 days, configurable up to 90 days |
| `revokedAt` | timestamptz | – | NULL while active |
| `revokeReason` | `TokenRevokeReason` | – | `ROTATED | REUSE_DETECTED | LOGOUT | ADMIN` |
| `createdAt` | timestamptz | ✓ | |

- Rotation revokes the old row and inserts its successor atomically. A revoked-token replay revokes every token in the family.
- Current transport is a JSON response/request body, **not** an HttpOnly cookie. Cookie transport remains deferred.

### 1.2 Roles & permissions (static map, not a table)
For a 1–10 bus deployment, permissions are a **static code-level map**, not a DB-driven RBAC engine (ADR‑003). The map below is the target policy. Currently implemented routes enforce authentication, the STUDENT role, server-resolved Student ownership, and ACTIVE enrollment; Parent/Driver resource checks and Admin permissions are not wired to endpoints yet.

| Permission | STUDENT | PARENT | DRIVER | ADMIN | STAFF |
|---|:--:|:--:|:--:|:--:|:--:|
| `read:own-ride` | ✓ | ✓ (linked) | – | ✓ | ✓ (own pass) |
| `read:assigned-trip` | – | – | ✓ | ✓ | – |
| `write:boarding-event` | – | – | ✓ | ✓ | – |
| `write:incident` | – | – | ✓ | ✓ | – |
| `read:own-fee` / `write:own-payment` | ✓ | ✓ (linked) | – | ✓ | – |
| `write:route-change-request` | ✓ | ✓ (linked) | – | ✓ | – |
| `read:fleet` / `write:fleet` | – | – | – | ✓ | – |
| `write:route` / `write:stop` | – | – | – | ✓ | – |
| `write:assignment` | – | – | – | ✓ | – |
| `read:reports` | – | – | – | ✓ | – |
| `read:audit-log` | – | – | – | ✓ | – |

> **Rule (non-negotiable):** authorization is **always re-checked server-side** against the resource, never inferred from the client route guard or the `primaryRole` claim alone. See [`api-contract.md`](./api-contract.md) §2 and ADR‑008.

### 1.3 `GuardianProfile` (parent/guardian)
First-class identity for a guardian. Replaces `Student.parentName` / `Student.parentPhone` strings.

| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `userId` | ULID | ✓ | UNIQUE FK → `User` |
| `fullName` | string | ✓ | |
| `phoneE164` | string | – | Contact; **not** a link key (see §1.4) |

### 1.4 `StudentGuardian` (link)
M:N relationship — a student may have multiple guardians; a guardian may have multiple children. Replaces the `students.filter(s => s.parentPhone === phone)` linkage in `ParentApp.tsx`.

| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `studentId` | ULID | ✓ | FK → `StudentProfile` |
| `guardianId` | ULID | ✓ | FK → `GuardianProfile` |
| `relationship` | string | – | e.g. `Father`, `Mother`, `Guardian` |
| `isPrimary` | bool | ✓ | Default false; one primary per student |
| `canTrack` | bool | ✓ | Default **false** (migration `20261207140000_guardian_cantrack_default_false`); authorizes **live tracking only** — guardianship access is the link itself |
| `createdAt` | timestamptz | ✓ | |

- `UNIQUE(studentId, guardianId)`. Partial unique on `(studentId) WHERE isPrimary`.
- Authorization layering (api-contract §2): link existence = guardianship (`/me/children` visibility, child-scoped reads); child `enrollmentStatus = ACTIVE` = transport eligibility; `canTrack` = live tracking only. Only ADMIN creates/revokes links; revocation is a hard delete (audit logging deferred) and removes access immediately.

---

## 2. People (riders & crew)

### 2.1 `StudentProfile`
| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK — **the** student FK target everywhere |
| `userId` | ULID | – | UNIQUE FK → `User`; NULL for a rider without a login (e.g. young student, guardian-managed) |
| `studentNumber` | string | ✓ | UNIQUE business key (e.g. `22F-3891`). Display only — never an FK. |
| `rollNumber` | string | – | Departmental roll (e.g. `CS-2023-104`) |
| `fullName` | string | ✓ | |
| `department` | string | ✓ | |
| `semester` | string | ✓ | Free label (canonical `Term` linkage is via assignments, not here) |
| `avatarUrl` | string | – | |
| `enrollmentStatus` | `EnrollmentStatus` | ✓ | |
| `createdAt` / `updatedAt` | timestamptz | ✓ | |

- `EnrollmentStatus` = `PENDING | APPROVED | ACTIVE | SUSPENDED | WITHDRAWN`.
  - Existing `RegistrationStatus` had both `Approved` and `Active` with no distinction. Canonical: `APPROVED` = seat granted, not yet riding; `ACTIVE` = riding in the current term. Target transition `PENDING → APPROVED → ACTIVE`; `PENDING/APPROVED → (REJECTED→)WITHDRAWN`; `ACTIVE → SUSPENDED → ACTIVE`. **`REJECTED` is represented as `WITHDRAWN` + an audit reason** to avoid two near-synonymous enrollment states; ADR‑023's distinct REJECTED/WITHDRAWN rule applies to route-change requests, not enrollment. Transition endpoints and audit writes are deferred.
  - **Authorization consequence.** Since `ACTIVE` is the only status that means "riding in the current term", it is also the only status that entitles a Student to the self-service transport surface (`/me/ride`, `/me/ride/history` + its `/me/trips` alias, `/me/notifications`). `PENDING`/`APPROVED` are not riding yet; `SUSPENDED`/`WITHDRAWN` are not riding any more. Enforced as an allowlist of exactly `{ACTIVE}` so that a value added to the enum later fails **closed**. `GET /me` is deliberately exempt — it is where a Student reads their own `enrollmentStatus` — but its `activeAssignment` field is omitted for anyone not `ACTIVE`. See [`api-contract.md`](./api-contract.md) §2.
- **Removed from `Student`:** `routeId`, `pickupStopId`, `dropStopId` (→ `RideAssignment`), `journeyStatus` (→ derived from `BoardingEvent`), `parentName`/`parentPhone` (→ `GuardianProfile`/`StudentGuardian`), and **all four fee fields** `feePaid`/`totalFee`/`feeStatus`/`feeAmount` (→ §6 billing). `isStaff` → `StaffProfile`.
- Indexes: `UNIQUE(studentNumber)`, `UNIQUE(userId)`, `INDEX(enrollmentStatus)`.

### 2.2 `DriverProfile`
| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `userId` | ULID | – | UNIQUE FK → `User` |
| `fullName` | string | ✓ | |
| `phoneE164` | string | ✓ | Contact |
| `licenseNumber` | string | ✓ | UNIQUE |
| `licenseClass` | string | – | e.g. `HTV`, `PSV` (existing data encodes this in the number) |
| `ratingAvg` | number | – | 0.0–5.0, derived/cached from ratings |
| `experienceYears` | int | – | |
| `employmentStatus` | `DriverStatus` | ✓ | |
| `avatarUrl` | string | – | |

- `DriverStatus` = `ACTIVE | ON_LEAVE | TERMINATED`. **Removed** `On Trip`/`Ready`/`Standby`/`Off Duty` from the driver record — duty state is a property of the **Trip assignment**, not the person (existing `Driver.status` mixed employment with live duty).
- **Removed:** `assignedVehicleId`, `assignedRouteId` (→ `Trip.vehicleId`/`Trip.driverId`). This kills the triple-duplicated assignment described in the audit.
- Indexes: `UNIQUE(licenseNumber)`, `UNIQUE(userId)`.

### 2.3 `StaffProfile` (faculty / transport-eligible staff riders)
Optional rider type for one-off or term passes (existing `StaffPassenger`). Kept **separate** from `StudentProfile` (existing code injected staff into the `students` array — see audit).

| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `userId` | ULID | – | UNIQUE FK → `User` |
| `staffNumber` | string | ✓ | UNIQUE (e.g. `EMP-401`) |
| `fullName` | string | ✓ | |
| `department` | string | ✓ | |
| `passType` | `StaffPassType` | ✓ | `SINGLE_TRIP | TERM` |
| `validFrom` / `validTo` | date | – | For `TERM` passes |

- A staff rider books a term pass via `RideAssignment` (`riderType=STAFF`) or a single trip via `StaffRideBooking` (ADR‑022). No fake `StudentProfile` row is created for staff.
- `StaffRideBooking` is implemented in the schema: `id`, `tripId`, `staffProfileId`, `stopId`, `status`, `createdAt`, `updatedAt`. `StaffRideStatus = REQUESTED | CONFIRMED | CANCELLED | COMPLETED`; `UNIQUE(tripId, staffProfileId)`. No booking endpoint is implemented.

---

## 3. Fleet & network

### 3.1 `Vehicle`
| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `plateNumber` | string | ✓ | UNIQUE (e.g. `Coaster # 1987`, `Bus # BA-9757`) |
| `vehicleType` | `VehicleType` | ✓ | `COASTER | BUS` |
| `seatCapacity` | int | ✓ | > 0 (30 / 40 / 50) |
| `model` | string | – | |
| `status` | `VehicleStatus` | ✓ | Lifecycle only |
| `deletedAt` | timestamptz | – | |

- `VehicleStatus` = `IN_SERVICE | MAINTENANCE | RESERVE | RETIRED`. **Removed** `Active`/`Delayed` from the vehicle — "delayed" is a live **Trip** condition, "active" is whether it is currently assigned to a running trip (derived). Existing `Vehicle.status` mixed both (audit).
- **Removed:** `assignedRouteId`, `assignedDriverId` (→ `Trip`), `currentLat`, `currentLng` (→ `LocationUpdate`; a vehicle has no meaningful position without a trip), `fuelLevel` (→ optional telemetry in `LocationUpdate.fuelPercent`, not a vehicle attribute).
- Empty-string FK sentinels (`assignedRouteId: ''` on the reserve vehicle/driver) are **eliminated** — use NULL.
- Indexes: `UNIQUE(plateNumber)`, `INDEX(status)`.

### 3.2 `Route` (static corridor template)
| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `code` | string | ✓ | UNIQUE human code (e.g. `R1`); `routeNumber` becomes an int attribute if needed |
| `name` | string | ✓ | e.g. `Cantt & Askari Express` (drop the `Route N:` prefix duplication) |
| `colorHex` | string | ✓ | `#06b6d4` |
| `isActive` | bool | ✓ | Open for assignment |
| `deletedAt` | timestamptz | – | |

- **Removed from `TransportRoute`:** `busId`, `driverId` (→ `Trip`), `status` (a live trip property, not a template property), `direction` (a **Trip** property — the same corridor runs inbound and return), `morningStartTime`/`campusArrivalTime`/`totalDistanceKm` (→ derived from stops / `RouteSchedule`). This resolves the "route has a status but never moves" confusion.

### 3.3 `RouteStop` (ordered stops)
| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK — the stop FK target |
| `routeId` | ULID | ✓ | FK → `Route`, cascade |
| `sequence` | int | ✓ | 1-based order **within the inbound direction** |
| `name` | string | ✓ | |
| `latitude` / `longitude` | double | ✓ | |
| `distanceFromOriginKm` | number | ✓ | Cumulative from sequence 1 |
| `scheduledInboundTime` | time | – | HH:MM (24h) — replaces `morningTime` string |
| `scheduledReturnTime` | time | – | HH:MM (24h) — replaces `returnTime` string |

- `UNIQUE(routeId, sequence)`, `INDEX(routeId)`.
- **Direction & ordering (audit finding):** the return trip visits stops in **reverse sequence**. The canonical model stores **one** ordered stop list (inbound) and derives the return order by reversing it. Return times are stored per stop but must be monotonic in the *reversed* order; a validation rule enforces this. The existing data encodes both directions on one forward-ordered list with non-monotonic return times (Campus `sequence=N` has the earliest `returnTime`) — see audit §"Stop ordering".
- `demand` (existing per-stop student count) is **removed as a stored field** — it is a derived planning metric (count of active assignments whose `pickupStopId` = this stop). Storing it caused three conflicting load numbers (audit).

### 3.4 `RouteSchedule` (optional, term-scoped timings)
**Deferred; not present in the schema.** Phase 1 uses `scheduledInboundTime`/`scheduledReturnTime` on `RouteStop`. Revisit only if the transport office needs date-effective timetables (ADR‑011).

---

## 4. Assignment, trips, and journey events

### 4.1 `RideAssignment` (student ↔ route/stop, per term)
Replaces `Student.routeId/pickupStopId/dropStopId`. This is the authoritative "who rides what".

| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `riderType` | `RiderType` | ✓ | `STUDENT | STAFF` |
| `studentId` | ULID | cond | FK → `StudentProfile` when `riderType=STUDENT` |
| `staffProfileId` | ULID | cond | FK → `StaffProfile` when `riderType=STAFF` |
| `routeId` | ULID | ✓ | FK → `Route` |
| `pickupStopId` | ULID | ✓ | FK → `RouteStop` (must belong to `routeId`) |
| `dropStopId` | ULID | ✓ | FK → `RouteStop` (must belong to `routeId`) |
| `termId` | ULID | – | FK → `Term` (ADR‑017) |
| `status` | `AssignmentStatus` | ✓ | |
| `effectiveFrom` / `effectiveTo` | date | – | |
| `deletedAt` | timestamptz | – | Soft delete; current-assignment reads require NULL |
| `createdAt` / `updatedAt` | timestamptz | ✓ | |

- `AssignmentStatus` = `ACTIVE | PAUSED | ENDED`.
- **Validation target:** `pickupStopId.routeId == routeId == dropStopId.routeId`; `pickupStop.sequence < dropStop.sequence` for inbound. Foreign keys ensure the referenced rows exist, and a DB CHECK enforces the Student/Staff rider XOR, but the cross-table stop/sequence rules are **not implemented** until assignment write services exist.
- Indexes: `INDEX(routeId, status)`, `INDEX(studentId)`, `INDEX(staffProfileId)`, plus partial `UNIQUE(studentId, termId)` named `RideAssignment_one_active_per_student_term` where `status='ACTIVE' AND effectiveTo IS NULL AND studentId IS NOT NULL`. PostgreSQL treats NULL term ids as distinct, and this index does not test `deletedAt` or `effectiveFrom`; the service must preserve the broader one-current-assignment invariant. Current Student reads additionally require `deletedAt IS NULL` and an inclusive effective window, with deterministic ordering if legacy rows overlap.

### 4.2 `Trip` (a concrete scheduled run)
Replaces `ActiveTrip`. One `Route` spawns many `Trip`s (one per service date × direction).

| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `routeId` | ULID | ✓ | FK → `Route` |
| `serviceDate` | date | ✓ | Calendar day of operation |
| `direction` | `TripDirection` | ✓ | `INBOUND | RETURN` (replaces `TripType morning/return`) |
| `vehicleId` | ULID | – | FK → `Vehicle`; the vehicle **assigned to this run** (single source of truth) |
| `driverId` | ULID | – | FK → `DriverProfile`; assigned driver for this run |
| `status` | `TripStatus` | ✓ | Lifecycle |
| `scheduledDepartureAt` | timestamptz | ✓ | |
| `scheduledArrivalAt` | timestamptz | ✓ | |
| `actualDepartureAt` | timestamptz | – | Set on `BOARDING`→`IN_PROGRESS` |
| `actualArrivalAt` | timestamptz | – | Set on `COMPLETED` |
| `delayMinutes` | int | ✓ | Default 0; **derived/cached** from ETA engine, not hand-edited |
| `currentStopSequence` | int | – | Last confirmed stop; derived from `LocationUpdate`/driver action |

- `UNIQUE(routeId, serviceDate, direction)` is implemented and prevents duplicate runs.
- `TripStatus` = `SCHEDULED | BOARDING | IN_PROGRESS | COMPLETED | CANCELLED`.
  - **`Delayed` is not a status** — it is `delayMinutes > threshold` on an `IN_PROGRESS` trip (existing `ActiveTrip.status` had `Delayed` as a peer of `In Progress`, which is a category error).
  - Target transitions: `SCHEDULED → BOARDING → IN_PROGRESS → COMPLETED`; `SCHEDULED/BOARDING/IN_PROGRESS → CANCELLED` (terminal); `COMPLETED`/`CANCELLED` terminal. Transition-validation endpoints are **deferred**.
- **Position/progress removed from `Trip`:** existing `ActiveTrip.currentLat/currentLng/progressPercent/speedKmh/trafficLevel` are **live telemetry** → `LocationUpdate` + computed ETA. `progressPercent` is not persisted. `delayMinutes` and `currentStopSequence` exist only as cached/projection fields and are not authoritative; no telemetry ingestion or projection writer is implemented.

### 4.3 `TripAssignmentSwap` (deferred)
For 1–10 buses, crew/vehicle swaps should be recorded as **`AuditEvent`s** rather than a dedicated table (ADR‑004). A future swap service updates `Trip.vehicleId`/`Trip.driverId` and writes an audit row in one transaction. No dedicated entity exists in the schema, and neither the swap endpoint nor the audit writer is implemented.

### 4.4 `BoardingEvent` (journey status per trip — immutable)
Replaces `Student.journeyStatus` (a single mutable field that cannot represent morning vs return, nor history) and `TripPassenger`.

| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `tripId` | ULID | ✓ | FK → `Trip` |
| `riderType` | `RiderType` | ✓ | `STUDENT | STAFF` |
| `studentId` | ULID | cond | FK when STUDENT |
| `staffProfileId` | ULID | cond | FK when STAFF |
| `stopId` | ULID | ✓ | FK → `RouteStop` where the event occurred |
| `event` | `BoardingEventType` | ✓ | |
| `source` | `BoardingSource` | ✓ | `DRIVER | SYSTEM | GPS_GEOFENCE` |
| `recordedByUserId` | ULID | – | FK → `User` (driver/admin) |
| `occurredAt` | timestamptz | ✓ | Event time |
| `createdAt` | timestamptz | ✓ | Ingest time |

- `BoardingEventType` = `WAITING | BOARDED | ALIGHTED | ABSENT | NO_SHOW`.
  - Maps existing `StudentJourneyStatus`: `Waiting→WAITING`, `Picked Up`/`On Board→BOARDED`, `Dropped Off→ALIGHTED`, `Absent→ABSENT`. `Picked Up` and `On Board` were redundant; canonical collapses them to `BOARDED`.
- `BoardingSource` = `DRIVER | SYSTEM | GPS_GEOFENCE`.
- Append-only by service convention; the database does not prevent UPDATE/DELETE. A rider's **current journey status for a trip** = the latest `BoardingEvent` for `(tripId, rider)`. `UNIQUE(tripId, studentId, event, occurredAt)` guards exact duplicate Student events (NULL `studentId` values do not conflict in PostgreSQL); API idempotency-key dedupe is **deferred**.
- Indexes: `INDEX(tripId)`, `INDEX(studentId, occurredAt)` (ascending in the physical index; reads explicitly request DESC).

---

## 5. Telemetry, occupancy, ETA (live/derived)

These three are the "is it live, snapshot, or calculated?" question from the brief. ADR‑007 defines the intended separation:
- **Position** = append-only `LocationUpdate` history; "current position" = latest fix (a projection, cached at most a few seconds).
- **Occupancy** = **computed**, never stored as truth. Two distinct metrics that existing code conflated:
  - `registeredCount` = active `RideAssignment`s for the trip's route (bookings).
  - `onboardCount` = `BOARDED` minus `ALIGHTED` from `BoardingEvent`s for the trip (live heads).
- **ETA** = **computed** by the ETA service on demand / on fix; optionally cached as `EtaEstimate` latest-per-trip. Never authoritative.

**Implementation boundary:** the `LocationUpdate` and `EtaEstimate` tables exist, but the backend has no tracking provider, ingestion route, retention worker, occupancy projection, or ETA service. `GET /me/ride` therefore returns `tracking: null`; the React simulator remains a client-side prototype.

### 5.1 `LocationUpdate` (GPS fix — provider-agnostic)
The provider-independent seam. Mirrors the existing `src/tracking/` `VehicleTracking` shape but persisted and normalized.

| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `vehicleId` | ULID | ✓ | FK → `Vehicle` |
| `tripId` | ULID | – | FK → `Trip`; the run in progress when captured |
| `seq` | bigint | ✓ | Monotonic per `vehicleId` — used for ordering + gap recovery |
| `latitude` / `longitude` | double | ✓ | WGS‑84 |
| `speedKmh` | number | – | Ground speed |
| `headingDeg` | number | – | 0–359.9 |
| `accuracyM` | number | – | Horizontal accuracy |
| `altitudeM` | number | – | |
| `fuelPercent` | number | – | Optional, if the device reports it |
| `provider` | string | ✓ | e.g. `SIMULATED`, `<vendor>` — the abstraction label |
| `deviceRecordedAt` | timestamptz | ✓ | Fix time on device |
| `serverReceivedAt` | timestamptz | ✓ | Ingest time |

- `UNIQUE(vehicleId, seq)`; `INDEX(vehicleId, deviceRecordedAt)`; `INDEX(tripId)`.
- **Retention is not operational yet.** ADR‑010's original placeholder was 30 days; ADR‑021 proposes a configurable 90-day raw window, pending university approval. `.env.example` lists `LOCATION_RETENTION_DAYS="90"`, but `apps/api/src/config/env.ts` does not read it and no retention/downsampling job exists. There is currently **no enforced raw-GPS retention period**.
- **Freshness** is intended to be derived at read time from `now - deviceRecordedAt`: `LIVE < 20s`, `20s ≤ STALE < 60s`, `OFFLINE ≥ 60s`. These thresholds exist in the React tracking utilities; no backend freshness projection is implemented.

### 5.2 `EtaEstimate` (cache/projection, optional)
Materializes the ETA engine output (existing `calculateSmartETA`) for cheap reads and history.

| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `tripId` | ULID | ✓ | UNIQUE FK → `Trip`; one latest cache row per trip |
| `targetStopId` | ULID | – | Destination of the estimate |
| `etaMinutes` | int | ✓ | |
| `confidencePercent` | int | ✓ | 0–100 |
| `distanceRemainingKm` | number | ✓ | |
| `trafficLevel` | `TrafficLevel` | ✓ | `LOW | MODERATE | HEAVY` |
| `algorithmVersion` | string | ✓ | e.g. `eta-v1` |
| `computedAt` | timestamptz | ✓ | |

- Field names match the existing engine's return (`etaMinutes`, `confidencePercent`, `trafficLevel`, `distanceRemainingKm`). The existing tracking layer renamed `confidencePercent → etaConfidence`; canonical keeps `confidencePercent` and documents the alias.

### 5.3 `VehicleTrackingView` (read model — not a table; deferred)
The intended shape clients consume (REST/WS). It is a **projection** assembled from `Trip` + latest `LocationUpdate` + `EtaEstimate` + computed occupancy + `Route`/`Vehicle` display fields. Planned fields: `tripId, vehicleId, routeId, routeCode, routeName, colorHex, plateNumber, position{latitude,longitude}, currentStop, nextStop, stopsRemaining, totalStops, progressPercent, status, direction, freshness, speedKmh, etaMinutes, confidencePercent, distanceRemainingKm, delayMinutes, trafficLevel, seatCapacity, occupancy{registeredCount, onboardCount, capacity, percent}, timestamp`. No backend implementation exists; the current Student ride DTO reserves `tracking: null`.

---

## 6. Billing (fees, invoices, installments, payments)

The billing tables are implemented with exact decimal money, but **no billing endpoint, ledger service, or payment gateway exists**. Conflicting legacy opening balances were not imported (ADR‑018); any future seed/import requires university-finance reconciliation.

### 6.1 `FeeInvoice` (per student per term)
| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `studentId` | ULID | ✓ | FK → `StudentProfile` |
| `termId` | ULID | – | FK → `Term` |
| `totalAmountPkr` | `Decimal(14,2)` | ✓ | e.g. `55000.00`; never float |
| `currency` | string | ✓ | Default `PKR` |
| `status` | `InvoiceStatus` | ✓ | Maintained cache, default `UNPAID`; recomputed from payments + due dates |
| `issuedAt` | timestamptz | ✓ | Default now |
| `createdAt` / `updatedAt` | timestamptz | ✓ | |

- `InvoiceStatus` = `UNPAID | PARTIAL | PAID | OVERDUE`. The stored status is not an independent source of truth; it must be recomputed from confirmed payments and due dates. `paidAmountPkr` and `balancePkr` are not stored.
- `UNIQUE(studentId, termId)`, `INDEX(status)`.

### 6.2 `Installment`
| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `invoiceId` | ULID | ✓ | FK → `FeeInvoice`, cascade |
| `number` | int | ✓ | 1-based |
| `label` | string | ✓ | e.g. `Deposit to secure seat` |
| `amountPkr` | `Decimal(14,2)` | ✓ | |
| `dueDate` | date | ✓ | |
| `status` | `InstallmentStatus` | ✓ | Maintained cache, default `PENDING`; recomputed |
| `createdAt` / `updatedAt` | timestamptz | ✓ | |

- `UNIQUE(invoiceId, number)`. **Target invariant:** `SUM(installments.amountPkr) == invoice.totalAmountPkr`, to be enforced by a future billing write transaction; no aggregate-check service exists today. The legacy 30k+15k+10k schedule implied 45k paid while per-student records showed 27k, so neither opening balance was imported (audit / ADR‑018).
- `InstallmentStatus` = `PENDING | PAID | OVERDUE | PARTIAL`.

### 6.3 `Payment`
| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `invoiceId` | ULID | ✓ | FK → `FeeInvoice` |
| `installmentId` | ULID | – | FK → `Installment` (which one it settles) |
| `amountPkr` | `Decimal(14,2)` | ✓ | > 0 |
| `method` | `PaymentMethod` | ✓ | `CASH | BANK_TRANSFER | CARD | MOBILE_WALLET` |
| `status` | `PaymentStatus` | ✓ | `PENDING | CONFIRMED | FAILED | REFUNDED` |
| `reference` | string | – | Gateway/receipt ref (external, opaque) |
| `paidAt` | timestamptz | – | |
| `createdAt` / `updatedAt` | timestamptz | ✓ | |

- **Balance is derived:** `balancePkr = totalAmountPkr − SUM(CONFIRMED payments)`. Never stored (existing `feeAmount` duplicated this and drifted).
- **Implementation boundary:** no payment endpoint or gateway is integrated. A future manual/admin-confirmed flow can use `method=CASH`; gateway integration is out of scope and must not be implied. See ADR‑009.

---

## 7. Operational records

### 7.1 `Incident`
Replaces the driver "incident → notification + delay bump" flow in `App.tsx` (`handleDriverIncident`).

| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `tripId` | ULID | – | FK → `Trip` |
| `vehicleId` | ULID | – | FK → `Vehicle` |
| `driverId` | ULID | – | FK → `DriverProfile` |
| `reportedByUserId` | ULID | ✓ | FK → `User` |
| `type` | `IncidentType` | ✓ | `BREAKDOWN | ACCIDENT | TRAFFIC | MEDICAL | SECURITY | OTHER` |
| `severity` | `Severity` | ✓ | `LOW | MEDIUM | HIGH | CRITICAL` |
| `message` | string | ✓ | |
| `latitude` / `longitude` | double | – | Where reported |
| `status` | `IncidentStatus` | ✓ | `OPEN | ACKNOWLEDGED | RESOLVED` |
| `createdAt` / `resolvedAt` | timestamptz | – | |

### 7.2 `Notification` (alert) + `NotificationRead`
Replaces `NotificationItem` (whose `targetRole`/`type` were `union | string` — effectively untyped — and whose `read` was a single global boolean).

`Notification`:
| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `type` | `NotificationType` | ✓ | `INFO | SUCCESS | WARNING | DELAY | EMERGENCY | STATUS_CHANGE | RECOMMENDATION` (closed enum, no `| string`) |
| `severity` | `Severity` | ✓ | |
| `title` / `body` | string | ✓ | |
| `audienceRole` | `UserRole` | – | Broadcast target; NULL if individually addressed |
| `tripId` / `routeId` / `vehicleId` / `studentId` | ULID | – | **Structured refs** (existing code embedded names/numbers in free text) |
| `createdAt` | timestamptz | ✓ | |

`NotificationRead` (per-user read state): `id`, `notificationId`, `userId`, `readAt` (default now), with `UNIQUE(notificationId, userId)` and `INDEX(userId)`. Fixes the global `read: boolean`.

**Current API boundary:** `GET /me/notifications` is ACTIVE-STUDENT-only and exposes `refs.{tripId,routeId,vehicleId,studentId}`. It AND-composes audience, ownership, and route/trip/vehicle relevance gates. A populated `vehicleId` is visible only when that vehicle serves the caller's active-assignment route on the current campus service date (derived from today's `Trip.vehicleId`); with no active assignment or no vehicle on today's trips, only notifications with a null `vehicleId` pass the relevance gate. The four ref FKs are `onDelete: Restrict` (migration `20261207120000_notification_refs_restrict`): a referenced entity cannot be hard-deleted while a notification points at it, so targeted notifications cannot degrade into broadcasts. Remaining gap: vehicle relevance is today-scoped (a vehicle that ran the route yesterday is no longer relevant). Read-state write endpoints and realtime delivery are deferred.

### 7.3 `RouteChangeRequest`
| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `studentId` | ULID | ✓ | FK → `StudentProfile` (**surrogate id**, not `studentNumber` — see audit) |
| `currentAssignmentId` | ULID | ✓ | FK → `RideAssignment` |
| `requestedRouteId` | ULID | ✓ | FK → `Route` |
| `requestedStopId` | ULID | ✓ | FK → `RouteStop` (**stop id**, not `requestedStopName`) |
| `reason` | string | – | |
| `status` | `RequestStatus` | ✓ | `PENDING | AI_REVIEWED | APPROVED | REJECTED | WITHDRAWN` |
| `aiRecommendation` | `AiVerdict` | – | `APPROVE | REVIEW_REQUIRED | REJECT` |
| `aiReason` | string | – | |
| `reviewedByUserId` | ULID | – | FK → `User` |
| `createdAt` / `decidedAt` | timestamptz | – | |

- **Target approval behavior:** transition the `RideAssignment` (end the old, create the new) inside a transaction + write an `AuditEvent`. `WITHDRAWN` is requester cancellation; `REJECTED` is an admin/AI denial (ADR‑023). No route-change endpoint or audit writer is implemented. The existing React `handleBatchProcess` compared `s.id === req.studentId` while seeds stored the registration number, so approvals silently reassigned nobody (audit).
- **Removed:** `studentName`, `studentRollNumber`, `currentStopName`, `requestedStopName` (all denormalized names that drifted from the source records).

### 7.4 `AuditEvent`
| Field | Type | Req | Notes |
|---|---|---|---|
| `id` | ULID | ✓ | PK |
| `actorUserId` | ULID | – | FK → `User`; NULL for system |
| `action` | string | ✓ | e.g. `ASSIGNMENT_APPROVED`, `TRIP_CANCELLED`, `VEHICLE_SWAPPED` |
| `entityType` / `entityId` | string / ULID | ✓ | Target |
| `beforeJson` / `afterJson` | jsonb | – | Diff |
| `requestId` | string | – | Correlates to the API request |
| `at` | timestamptz | ✓ | |

- Intended for all admin mutations (assignment changes, crew/vehicle swaps, invoice confirmations, trip cancellations, config edits) and selected security events. Append-only by convention; the table has no application-level UPDATE/DELETE guard.
- **Current implementation:** the table exists but has **no writers**. Admin mutation auditing and structured authorization-failure logging are deferred.

### 7.5 `Term`
Minimal term/semester anchor: `id`, `code` (UNIQUE, e.g. `FA26`), `name`, `startDate`, `endDate`, `createdAt`, `updatedAt`. Implemented in the schema and scopes assignments and invoices (ADR‑017). No term-management endpoint exists.

### 7.6 Deferred / intentionally not modelled
For 1–10 buses these are **out of scope** (documented to avoid over-engineering): `AIRecommendation` and `WhatIfScenario` persistence (they are admin decision-support; keep as computed/session artifacts, persist only the resulting `AuditEvent` when accepted), `Notification` push device tokens (no push integration yet), multi-campus/tenant, fare zones, live traffic feeds.

---

## 8. Entity-relationship diagram (Mermaid)

```mermaid
erDiagram
    User ||--o| StudentProfile : "userId"
    User ||--o| GuardianProfile : "userId"
    User ||--o| DriverProfile : "userId"
    User ||--o| StaffProfile : "userId"
    User ||--o{ RefreshToken : "owns rotating sessions"
    User ||--o{ NotificationRead : "reads"

    StudentProfile }o--o{ GuardianProfile : "StudentGuardian"
    StudentProfile ||--o{ RideAssignment : "rider"
    StaffProfile ||--o{ RideAssignment : "term-pass rider"
    StaffProfile ||--o{ StaffRideBooking : "single-trip rider"

    Route ||--o{ RouteStop : "has ordered stops"
    Route ||--o{ Trip : "instantiates"
    Route ||--o{ RideAssignment : "assigns to"
    RouteStop ||--o{ RideAssignment : "pickup/drop"
    RouteStop ||--o{ StaffRideBooking : "boarding stop"

    Vehicle ||--o{ Trip : "serves"
    DriverProfile ||--o{ Trip : "drives"
    Trip ||--o{ StaffRideBooking : "books"

    Trip ||--o{ BoardingEvent : "records"
    Trip ||--o{ LocationUpdate : "tracked by"
    Trip ||--o| EtaEstimate : "latest ETA"
    Vehicle ||--o{ LocationUpdate : "emits"
    RouteStop ||--o{ BoardingEvent : "at stop"

    StudentProfile ||--o{ FeeInvoice : "billed"
    FeeInvoice ||--o{ Installment : "split into"
    FeeInvoice ||--o{ Payment : "settled by"

    Trip ||--o{ Incident : "may have"
    Vehicle ||--o{ Incident : "involves"
    StudentProfile ||--o{ RouteChangeRequest : "requests"
    RideAssignment ||--o{ RouteChangeRequest : "amends"
    User ||--o{ AuditEvent : "acts"
```

---

## 9. Cross-entity invariants and current enforcement

These are the target integrity rules. Only the subset marked **Implemented** is currently enforced; a foreign key proves that a referenced row exists, not that a cross-table business rule holds.

| # | Invariant | Current enforcement |
|---:|---|---|
| 1 | Assignment pickup/drop stops belong to `RideAssignment.routeId`. | **Deferred** service validation; FKs only ensure stop existence. |
| 2 | One current active assignment per student per term. | **Partial:** DB unique index on `(student_id, term_id)` for ACTIVE, open-ended, non-null Student rows. NULL terms are distinct; `deletedAt`/`effectiveFrom` are not covered. Student reads apply the full effective-window/deleted-at filter and deterministic ordering. |
| 3 | `Trip` is unique on `(routeId, serviceDate, direction)`. | **Implemented** DB unique constraint. |
| 4 | `SUM(Installment.amountPkr) == FeeInvoice.totalAmountPkr`. | **Deferred** billing transaction; no aggregate validation exists. |
| 5 | `BoardingEvent.stopId` is on the trip's route. | **Deferred** boarding-write validation; FK only ensures the stop exists. |
| 6 | A Trip may reference only an IN_SERVICE/RESERVE vehicle and an ACTIVE driver. | **Deferred** trip-assignment service; FKs only. |
| 7 | Exactly one of `studentId`/`staffProfileId` is set, matching `riderType`. | **Implemented** DB CHECK on `RideAssignment` and `BoardingEvent`. |
| 8 | Absent references are NULL, never empty-string sentinels. | Nullable FK columns are implemented; no explicit non-empty CHECK. FKs reject an empty string unless a row with that id exists. |
| 9 | Freshness is derived and occupancy is computed, never authoritative. | **Deferred** backend projections; no tracking/occupancy writer exists. Current ride tracking is null. |
| 10 | Only ACTIVE-enrollment Students may use the self-service transport read surface. | **Implemented** fail-closed allowlist in the shared Student context; `GET /me` is exempt and omits `activeAssignment`. |
| 11 | Current user role/status is revalidated on every authenticated request. | **Implemented** by `authenticate`; role/enrollment claims are not trusted from the JWT. |

See [`data-integrity-audit.md`](./data-integrity-audit.md) for how the legacy React types/seed violate these targets, and [`architecture-decisions.md`](./architecture-decisions.md) for the rationale behind each normalization.
