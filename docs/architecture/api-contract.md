# ViaFast — REST API Contract

Status: **Partially implemented**. The authoritative `apps/api` Fastify service implements authentication, `GET /me`, health checking, and the Student transport read endpoints. The Prisma schema and migrations are implemented; the remaining endpoint groups in this document are **deferred target contracts**, not available routes.
Consumers: Flutter (Student/Parent/Driver), the retained React Admin Dashboard, and the authoritative Node + TypeScript + Prisma backend in `apps/api`.
Companion docs: [`domain-model.md`](./domain-model.md), [`realtime-contract.md`](./realtime-contract.md), [`data-integrity-audit.md`](./data-integrity-audit.md), [`architecture-decisions.md`](./architecture-decisions.md).

Field names match [`domain-model.md`](./domain-model.md) unless a section explicitly describes a deferred design.

### Implemented surface (2026-11-29)

| Endpoint | Status |
|---|---|
| `GET /health` | Implemented; unversioned liveness probe, exempt from rate limiting |
| `POST /api/v1/auth/login` · `/auth/refresh` · `/auth/logout` | Implemented |
| `GET /api/v1/me` | Implemented for every authenticated role; Student `activeAssignment` is enrollment-gated |
| `GET /api/v1/me/ride` | Implemented; STUDENT + ACTIVE enrollment only |
| `GET /api/v1/me/ride/history` · `GET /api/v1/me/trips` | Implemented aliases; STUDENT + ACTIVE enrollment only |
| `GET /api/v1/me/notifications` | Implemented; STUDENT + ACTIVE enrollment only |
| All Parent, Driver, billing, incident, boarding-write, route-change, report, and Admin endpoints | Deferred; not registered |

---

## 1. Shared conventions

### 1.1 Base URL, versioning, environment
- Base path is versioned: **`/api/v1`**.
- The base **host** comes from environment config only. In the Flutter app it is `EnvConfig.apiBaseUrl` (currently `null` — the seam). **No URL, key, or secret is hardcoded** in client or server source; injected via env/`--dart-define` / server environment.
- `dev` and `prod` are distinct deployments; the client selects via flavor. See ADR‑012.

### 1.2 Content type & casing
- All implemented requests/responses use `application/json; charset=utf-8`.
- **camelCase** JSON. IDs are ULID strings. Timestamps are **ISO‑8601 UTC** (`2026-10-11T07:15:00Z`); service dates are `YYYY-MM-DD`; route-stop clock times are `HH:MM` in `Asia/Karachi`.
- Financial fields retain the `amountPkr` names. The database stores exact `numeric(14,2)` values (`Decimal`), never floats; no billing endpoint is implemented yet, so its final JSON numeric/string serialization remains to be fixed when that surface lands.

### 1.3 Authentication
- Bearer token: `Authorization: Bearer <accessToken>` (HS256 JWT, default 15 min). The access token carries identity (`sub`) and token metadata, but **no role or enrollment claim**; every authenticated request re-reads current role/status from the database.
- Refresh tokens are opaque 384-bit values returned in the **JSON response body**, rotated on every refresh, and persisted only as SHA‑256 hashes. No refresh cookie is set. A future HttpOnly-cookie transport is deferred (ADR‑013).
- Every authenticated response is scoped to the caller's `User` and re-authorized against the target resource. **A valid token proves identity, not access to a given student/trip.**
- Authentication is implemented in `apps/api`. The React role picker and Flutter development preview remain client-side demonstrations and are not authentication.

### 1.4 Standard error envelope
Every non-2xx returns this shape:

```json
{
  "error": {
    "code": "VALIDATION_FAILED",
    "message": "One or more fields are invalid.",
    "requestId": "req_01J9ZK7Q2M",
    "details": [
      { "field": "requestedStopId", "issue": "Stop does not belong to the requested route." }
    ]
  }
}
```

| HTTP | `error.code` | Meaning |
|---|---|---|
| 400 | `VALIDATION_FAILED` | Malformed body/params; `details[]` lists fields |
| 401 | `UNAUTHENTICATED` | Missing/invalid/expired token |
| 403 | `FORBIDDEN` | Authenticated but not allowed for this resource |
| 404 | `NOT_FOUND` | Resource does not exist **or** caller may not see it (do not leak existence) |
| 409 | `CONFLICT` | State conflict (including a mapped unique/relation constraint violation) |
| 422 | `INVARIANT_VIOLATED` | Reserved for future business-rule endpoints; **not currently emitted** |
| 429 | `RATE_LIMITED` | Too many requests; `Retry-After` header set |
| 500 | `INTERNAL` | Unexpected; `requestId` for support; internal details are not returned |

- `requestId` is server-generated for every request and returned on **all** responses (header `X-Request-Id` and in error body) for tracing. Client-supplied request IDs are ignored.
- 404 vs 403: when existence itself is sensitive (another family's student), return **404**. The currently implemented Student routes resolve identity from the authenticated user and never accept another student's id.

### 1.5 Pagination, filtering, sorting
- Implemented Student list endpoints use cursor pagination: `?limit=25&cursor=<opaque>`. Default `limit=25`, max `100`.
- Response:
```json
{ "data": [ /* ... */ ], "page": { "nextCursor": "eyJ...", "hasMore": true } }
```
- `/me/ride/history` and `/me/trips` accept inclusive `from`/`to` **service-date** filters (`YYYY-MM-DD`). `/me/notifications` accepts only `limit` and `cursor`. Unknown query parameters are ignored.
- Cursors are opaque, endpoint-specific keyset tokens ordered newest-first. Clients must not parse or construct them.
- Generic admin list filters and `?sort=createdAt:desc` are **deferred**; no implemented endpoint supports `sort`.

### 1.6 Idempotency & concurrency
- **Deferred.** `Idempotency-Key` dedupe, replay windows, and `If-Match` optimistic concurrency are not implemented. The CORS allowlist currently permits those headers so the future contract can adopt them, but sending them has no effect.
- The only duplicate protection currently present is at the database/model layer (for example unique constraints); refresh rotation uses a transaction and token-family reuse detection.

### 1.7 Implementation labels
- **[IMPLEMENTED]** — registered, authorized, and backed by PostgreSQL.
- **[DEFERRED]** — target contract only; the route/service is not registered or not built.
- **[PROTOTYPE]** — client-side demonstration that must not be presented as a production subsystem (for example the React simulation/AI surfaces).
- GPS ingestion, WebSockets, billing, and AI persistence are not implemented. `GET /me/ride` returns `tracking: null` rather than inventing live telemetry.

---

## 2. Authorization model (applies to every endpoint)

Two layers, both server-side:
1. **Role permission** — from the static map in [`domain-model.md`](./domain-model.md) §1.2 (e.g. `write:boarding-event` requires DRIVER/ADMIN).
2. **Resource ownership/scope** — e.g.:
   - STUDENT: only their own `StudentProfile` and their active `RideAssignment`/`Trip`, **and only while `StudentProfile.enrollmentStatus = ACTIVE`** (see below).
   - PARENT: only students where a `StudentGuardian` row exists for the caller's guardian profile. The link itself grants guardianship; `canTrack` gates **live tracking only** (default `false` since migration `20261207140000_guardian_cantrack_default_false`). Transport information for a child additionally requires the child's `enrollmentStatus = ACTIVE` (same allowlist as STUDENT). Unlinked or nonexistent children are answered with **404** (existence masking); a linked but ineligible child gets **403**. Only ADMIN may create/revoke links (admin CRUD deferred); revocation is a hard delete and takes effect immediately. There is **no implicit ADMIN bypass** on Parent routes.
   - DRIVER: only the `Trip` where `Trip.driverId == caller.driverProfileId` (and its vehicle/riders).
   - ADMIN: fleet-wide, subject to permission.

Client route guards are UX only. **Never** trust a client-supplied `studentId`/`tripId` without re-checking the caller's relationship to it.

**Enrollment eligibility (STUDENT).** Owning a `StudentProfile` is necessary but not sufficient for the self-service transport surface. [`domain-model.md`](./domain-model.md) §2.1 defines `APPROVED` as "seat granted, **not yet riding**" and `ACTIVE` as "riding in the current term", so exactly one status entitles a Student to active transport information:

| `enrollmentStatus` | `/me/ride`, `/me/ride/history`, `/me/trips`, `/me/notifications` | `GET /me` |
|---|---|---|
| `ACTIVE` | 200 | 200, includes `activeAssignment` |
| `PENDING`, `APPROVED`, `SUSPENDED`, `WITHDRAWN` | **403 `FORBIDDEN`** | 200, `activeAssignment` **absent** |
| any future / unrecognised value | **403 `FORBIDDEN`** — the rule is an allowlist, so it fails closed | 200, `activeAssignment` absent |

The check is server-side and is re-read from the caller's own profile row on every request — never from a token claim, never from a client-supplied `studentId`. It lives in the shared Student-context resolver that all four transport routes call before touching a read model, so no handler can forget it and the `/me/trips` alias cannot bypass it. The 403 message does not name the status; `GET /me` stays reachable precisely so the Student can read their own `enrollmentStatus` and see why transport access is gone.

**Active vs. historical data.** `/me/ride/history` is *not* purely historical: it is derived from `BoardingEvent`, so a trip the rider boarded but has not alighted from is still returned — with today's `serviceDate`, `plateNumber`, `pickupStopName` and `outcome: "IN_PROGRESS"`. No canonical document defines a "history stays readable after withdrawal" rule, so the safest justified decision is to gate history with the same eligibility rule instead of inventing a date-based exemption that would still disclose the current day's vehicle and stop. **Open contract question:** if the business later decides that WITHDRAWN/SUSPENDED Students should keep read access to *closed* trips, that needs an explicit policy plus a `serviceDate`/`outcome` filter of its own — not a relaxation of this gate.

---

## 3. Authentication & current user

### `POST /api/v1/auth/login` **[IMPLEMENTED]**
- Public. Body: `{ "identifier": "user@campus.edu", "password": "•••" }`; `identifier` is matched case-insensitively against email or exactly against an E.164 phone.
- 200: `{ "accessToken": "...", "refreshToken": "...", "expiresIn": 900, "user": { "id", "email", "primaryRole", "displayName", "avatarUrl" } }`.
- 401 `UNAUTHENTICATED` for bad credentials, a missing password, or a non-ACTIVE account, with one generic message. 429 on repeated attempts (§14).
- Argon2id hashes only. An unknown identifier still incurs one Argon2 verification against a dummy hash to reduce account-enumeration timing signals.

### `POST /api/v1/auth/refresh` **[IMPLEMENTED]**
- Public. Body: `{ "refreshToken": "..." }` → 200 with the same token-pair shape as login.
- Rotation is atomic. The old token is revoked and its successor is created in one transaction; replay of a revoked/rotated token revokes the whole token family. Expired tokens, deleted users, and non-ACTIVE users are rejected.
- The raw refresh token is never stored; only its SHA‑256 hash is persisted.

### `POST /api/v1/auth/logout` **[IMPLEMENTED]**
- Authenticated. Optional JSON body `{ "refreshToken": "..." }`.
- With a token owned by the caller, revokes that token's family. Without a token, revokes all of the caller's refresh-token families. A token belonging to someone else is ignored. Always returns 204, including when already revoked.

### `GET /api/v1/me` **[IMPLEMENTED]**
- Authenticated (any role). Returns current `user.status`, safe identity fields, and the linked role-profile summary under `student`, `guardian`, `driver`, or `staff`. ADMIN/STAFF users without a rider profile have no profile key. Password hashes and refresh-token rows are never returned.
```json
{
  "user": { "id": "01J...", "email": "s@campus.edu", "primaryRole": "STUDENT", "displayName": "Sarah Ahmed", "avatarUrl": null, "status": "ACTIVE" },
  "student": { "id": "01J...", "studentNumber": "22F-3891", "fullName": "Sarah Ahmed", "enrollmentStatus": "ACTIVE" },
  "activeAssignment": { "id": "01J...", "routeId": "01J...", "pickupStopId": "01J...", "dropStopId": "01J..." }
}
```
- PARENT currently returns `{ "user": {...}, "guardian": { "id", "fullName" } }`; `linkedStudents` is **deferred**.
- DRIVER currently returns `{ "user": {...}, "driver": { "id", "fullName", "employmentStatus" } }`; `currentTripId` is **deferred**.
- `activeAssignment` appears ONLY for a STUDENT whose `enrollmentStatus` is `ACTIVE` (§2) and who has a currently effective assignment. For every other caller — including an ineligible Student or an eligible Student with no assignment — the key is **absent** rather than null. `/me` itself is never gated on enrollment status: it is how a Student reads their own `student.enrollmentStatus`.

### `PATCH /api/v1/me` **[DEFERRED]**
- Not implemented. The proposed update-own-profile operation remains target contract only.

---

## 4. Student transport information (self-service) **[IMPLEMENTED]**

> Every endpoint in this section requires an authenticated `STUDENT` **and** `enrollmentStatus = ACTIVE` (§2 *Enrollment eligibility*). A Student-role account without a linked `StudentProfile`, or whose status is not ACTIVE, receives 403 `FORBIDDEN`. Their identity endpoint `GET /me` stays reachable and simply omits `activeAssignment`.
>
> These endpoints are **STUDENT-only**. They do not accept `studentId` in a path, body, or query. PARENT and ADMIN access is reserved for separate future endpoints; there is no role bypass on the Student module.

### `GET /api/v1/me/ride`
- Returns the caller's current ride context: server-resolved Student summary, currently effective assignment, term, today's inbound/return trips, pickup/drop stops, the complete ordered route-stop list, and the latest journey event for the current trip.
```json
{
  "student": { "studentProfileId": "01J...", "studentNumber": "22F-3891", "fullName": "Sarah Ahmed", "enrollmentStatus": "ACTIVE" },
  "term": { "id": "01J...", "code": "FA26", "name": "Fall 2026", "startDate": "2026-08-01", "endDate": "2026-12-31" },
  "assignment": {
    "id": "01J...",
    "routeId": "01J...",
    "status": "ACTIVE",
    "effectiveFrom": "2026-08-01",
    "effectiveTo": null,
    "route": {
      "code": "R2",
      "name": "...",
      "colorHex": "#3b82f6",
      "stops": [
        { "id": "01J...", "sequence": 1, "name": "...", "latitude": 30.2, "longitude": 71.4, "scheduledInboundTime": "07:15", "scheduledReturnTime": "15:40" }
      ]
    },
    "pickupStop": { "id": "01J...", "name": "...", "sequence": 2, "scheduledInboundTime": "07:25" },
    "dropStop": { "id": "01J...", "name": "...", "sequence": 8 }
  },
  "trips": {
    "inbound": {
      "tripId": "01J...",
      "serviceDate": "2026-10-11",
      "direction": "INBOUND",
      "status": "IN_PROGRESS",
      "scheduledDepartureAt": "2026-10-11T02:15:00.000Z",
      "scheduledArrivalAt": "2026-10-11T02:50:00.000Z",
      "delayMinutes": 1,
      "vehicle": { "id": "01J...", "plateNumber": "...", "vehicleType": "COASTER", "seatCapacity": 30 },
      "driver": { "id": "01J...", "fullName": "...", "ratingAvg": null },
      "tracking": null
    },
    "return": null
  },
  "journeyStatus": "WAITING"
}
```
- "Currently effective" means `riderType=STUDENT`, `status=ACTIVE`, not soft-deleted, and inside the assignment's inclusive `effectiveFrom`/`effectiveTo` window (NULL means open-ended). Selection is deterministic when more than one row is eligible.
- Trips are selected for the assignment's route and the campus service date (`Asia/Karachi`). Vehicle/driver may be null. Driver phone and licence fields are deliberately excluded.
- `tracking` is **always null** in the current implementation; no GPS ingestion, occupancy projection, or ETA service exists.
- No current assignment is a valid 200 response with `term: null`, `assignment: null`, both trips null, and `journeyStatus: null` — never a fabricated assignment.
- `journeyStatus` is the latest `BoardingEvent.event` for the earliest open trip (`SCHEDULED`, `BOARDING`, or `IN_PROGRESS`) that day, or the last trip after all trips finish. It is null when no trip/event exists.

### `GET /api/v1/me/ride/history` · `GET /api/v1/me/trips` **[IMPLEMENTED]**
- STUDENT + ACTIVE enrollment only. Both paths invoke the same handler.
- Cursor-paginated trips for which this Student has at least one `BoardingEvent`; it is **not** a list of every past scheduled trip and is **not purely historical** — an open trip can appear with `outcome: "IN_PROGRESS"` or `"WAITING"`.
- Query: `?limit=&cursor=&from=&to=`. `from`/`to` are inclusive `YYYY-MM-DD` campus service dates. Order is `serviceDate DESC, scheduledDepartureAt DESC, id DESC`.
```json
{
  "data": [
    {
      "tripId": "01J...",
      "serviceDate": "2026-10-11",
      "direction": "INBOUND",
      "routeCode": "R2",
      "plateNumber": null,
      "pickupStopName": "...",
      "boardedAt": null,
      "alightedAt": null,
      "outcome": "WAITING",
      "delayMinutes": 0
    }
  ],
  "page": { "nextCursor": null, "hasMore": false }
}
```
- `outcome` is derived from the latest event: `ALIGHTED → COMPLETED`, `BOARDED → IN_PROGRESS`, otherwise `WAITING | ABSENT | NO_SHOW`; a trip with no matching event in the second query defaults to `WAITING`. `boardedAt`/`alightedAt` are the first matching events; `pickupStopName` uses the first BOARDED stop, falling back to the first event's stop.

### `GET /api/v1/me/notifications` **[IMPLEMENTED]**
- STUDENT + ACTIVE enrollment only. Query: `?limit=&cursor=`. Order is `createdAt DESC, id DESC`.
- List item: `{ "id","type","severity","title","body","createdAt","read","refs":{"tripId","routeId","vehicleId","studentId"} }`. `read` is true when the caller has a `NotificationRead` row.
- Current visibility is the **AND** of three gates:
  1. `audienceRole` is null or `STUDENT`.
  2. `studentId` is null or the caller's own student-profile id.
  3. Either the notification is personally addressed to this Student, or every populated route/trip/vehicle ref is within the Student's current assignment (null refs pass). Route/trip refs must resolve to the assignment's route; `vehicleId` must be a vehicle serving that route on the current campus service date (derived from today's `Trip.vehicleId` rows — assignments carry no vehicle). With no current assignment, non-personal notifications must have route, trip, and vehicle all null; the same applies when today's trips on the active route have no vehicle assigned.
- This narrow REST behavior is the canonical predicate: realtime delivery (realtime-contract §6.6) must reuse it, never a looser "audience match OR authorized ref" rule, because over-exposure is a privacy defect while under-exposure is a relevance one.
- **Known limitation:** vehicle relevance is scoped to *today's* trips, so a vehicle-only notification about a vehicle that ran the route on a previous service date is hidden once the vehicle no longer serves today's runs.
- **Ref integrity:** all four notification ref FKs are `onDelete: Restrict` (migration `20261207120000_notification_refs_restrict`). Hard-deleting a referenced vehicle/route/trip/student is refused while a notification still points at it, so a targeted notification can never be silently converted into an untargeted broadcast. Soft-delete the entity or remove its notifications first.
- `POST /api/v1/me/notifications/{id}/read` and `POST /api/v1/me/notifications/read-all` are **deferred**. Read state is currently read-only.

---

## 5. Parent & linked children

The authorization foundation and `GET /me/children` are **[IMPLEMENTED]**; every other endpoint in §§5–13 remains **[DEFERRED]**. Deferred entries remain target contracts for later phases; response details may be refined before implementation.

Shared server-side resolver (`src/modules/guardian/guardian.service.ts`), three separated checks:
1. `requireGuardianContext` — guardian identity comes only from the authenticated user's `GuardianProfile.userId`; a PARENT account without a profile gets 403. Client-supplied guardian ids are never trusted.
2. `requireGuardianshipLink` + `requireChildTransportEligibility` — link existence grants guardianship (404 masks unlinked/nonexistent children); ACTIVE-only enrollment gates transport information (403, status unnamed).
3. `requireChildTrackingPermission` — `canTrack=true` on the link gates live tracking only; `canTrack=false` never removes guardianship or `/me/children` visibility.

### `GET /api/v1/me/children` **[IMPLEMENTED]**
- PARENT only (`authenticate` + `requireRole(PARENT)` + guardian context). Returns only students linked via `StudentGuardian` for the caller, **including non-ACTIVE children with their `enrollmentStatus`** so the guardian can see why transport access is unavailable. Ordered by link `createdAt` asc; no pagination (link counts are small).
- Implemented shape is deliberately narrower than the original target below: `routeCode`/`journeyStatus` are transport data and arrive with the deferred child-ride endpoint, not here.
```json
{ "data": [ { "studentId":"01J...", "fullName":"Sarah Ahmed", "relationship":"Mother",
              "isPrimary":true, "canTrack":false, "enrollmentStatus":"ACTIVE" } ] }
```

### `GET /api/v1/me/children/{studentId}/ride` **[DEFERRED]**
- PARENT (guardianship link + child ACTIVE enrollment + `canTrack=true`) / ADMIN via explicit admin routes. Same shape as §4 `/me/ride` but for the specified child. 404 if not linked.
- This is the **only** tracking data a guardian receives — scoped to their linked children's trips/vehicles. Never fleet-wide.

### `GET /api/v1/me/children/{studentId}/fees` · `/history` · `/notifications` **[DEFERRED]**
- Mirror §4/§6 for a linked child; guardianship link + resource-specific authorization (transport reads also require ACTIVE enrollment; tracking additionally requires `canTrack`).

---

## 6. Fees & payments **[DEFERRED]**

### `GET /api/v1/me/fees`  (or `/me/children/{studentId}/fees`)
- STUDENT / PARENT(linked) / ADMIN. Returns the current term invoice with installments and derived balance.
```json
{
  "invoice": { "id":"01J...", "termCode":"FA26", "totalAmountPkr":55000, "currency":"PKR",
               "status":"PARTIAL", "paidAmountPkr":27000, "balancePkr":28000, "issuedAt":"..." },
  "installments": [
    { "id":"01J...", "number":1, "label":"Deposit to secure seat", "amountPkr":30000, "dueDate":"2026-08-15", "status":"PAID" },
    { "id":"01J...", "number":2, "label":"Before Mid-I", "amountPkr":15000, "dueDate":"2026-10-10", "status":"PENDING" }
  ]
}
```
- `paidAmountPkr`/`balancePkr`/`status` are **derived** from confirmed payments, not stored (fixes `feePaid`/`feeStatus`/`feeAmount` drift).

### `POST /api/v1/me/fees/payments` **[PROTOTYPE — manual confirm only]**
- STUDENT / PARENT(linked). Records a payment intent. Body: `{ "invoiceId":"01J...", "installmentId":"01J..."?, "amountPkr":15000, "method":"CASH" }`, `Idempotency-Key` required.
- 201 `{ "paymentId":"01J...", "status":"PENDING" }`.
- **No gateway is integrated.** A real charge is **not** taken. In production phase this becomes admin-confirmed or gateway-backed; until then it creates a `PENDING` payment an admin confirms. Must never be presented to the user as a completed transaction. See ADR‑009.
- 422 if amount exceeds balance; 403 if not the owner/linked guardian.

### `GET /api/v1/admin/fees/invoices` · `POST /api/v1/admin/payments/{paymentId}/confirm`
- ADMIN. List/search invoices (`?status=PARTIAL&termCode=FA26&cursor=`); confirm a pending payment (writes `Payment.status=CONFIRMED`, recomputes invoice status, emits `AuditEvent` + a `STATUS_CHANGE` notification).

---

## 7. Driver — assigned trip & operational actions **[DEFERRED]**

### `GET /api/v1/me/trip`  (alias `GET /api/v1/driver/current-trip`)
- DRIVER. Returns the caller's assigned trip for the current window (vehicle, route with ordered stops, rider manifest, live tracking view). 404/`{ "trip": null }` if no active assignment.
```json
{
  "trip": { "tripId":"01J...", "routeId":"01J...", "direction":"INBOUND", "serviceDate":"2026-10-11",
            "status":"IN_PROGRESS", "scheduledDepartureAt":"...", "currentStopSequence":7, "delayMinutes":0 },
  "vehicle": { "id":"01J...", "plateNumber":"Coaster # 7101", "seatCapacity":30 },
  "route": { "code":"R2", "name":"...", "stops":[ {"id","sequence","name","latitude","longitude","scheduledInboundTime"} ] },
  "manifest": [ { "studentId":"01J...", "fullName":"Hamza Tariq", "pickupStopId":"01J...",
                  "dropStopId":"01J...", "journeyStatus":"WAITING" } ],
  "occupancy": { "registeredCount":27, "onboardCount":12, "capacity":30, "percent":40 }
}
```
- The manifest exposes only riders on **this driver's** trip.

### `POST /api/v1/me/trip/status`
- DRIVER (own trip) / ADMIN. Advance trip lifecycle. Body: `{ "status":"BOARDING" | "IN_PROGRESS" | "COMPLETED", "occurredAt":"..."? }`, `Idempotency-Key`.
- 200 returns updated `trip`. 409 on an illegal transition (e.g. `COMPLETED → IN_PROGRESS`). Emits a `trip.status` WS event + `AuditEvent`.

### `POST /api/v1/me/trip/advance-stop`
- DRIVER (own trip). Body: `{ "stopSequence": 8 }`. Validates the stop is the next in order (or a documented skip). 200 with updated `currentStopSequence`. Emits `trip.progress`.

### `POST /api/v1/me/trip/boarding`  (see §8 for the shared boarding endpoint)
- Convenience alias for the driver's own trip; identical semantics/validation to §8.

### `POST /api/v1/me/trip/incidents`
- DRIVER (own trip). Body: `{ "type":"TRAFFIC", "severity":"MEDIUM", "message":"...", "latitude":?, "longitude":? }`. 201 `Incident`. Emits `incident.created` + notifies ADMIN. Replaces the ad-hoc `handleDriverIncident`.

---

## 8. Boarding & journey-status updates (shared operational write) **[DEFERRED]**

### `POST /api/v1/trips/{tripId}/boarding-events`
- DRIVER (assigned to `tripId`) / ADMIN. Records a boarding/alighting/absence.
- Body: `{ "studentId":"01J..." | "staffProfileId":"01J...", "riderType":"STUDENT", "stopId":"01J...", "event":"BOARDED", "source":"DRIVER", "occurredAt":"..." }`, `Idempotency-Key` **required**.
- 201 `{ "id":"01J...", "tripId", "studentId", "event":"BOARDED", "occurredAt", "journeyStatusNow":"BOARDED" }`.
- Validation: rider must be on the trip manifest; `stopId` must be on the trip's route; event transition allowed (§9). 422 on violation. 403 if the driver is not assigned to `tripId`.
- Emits `boarding.updated` (scoped) + a `STATUS_CHANGE` notification to the rider's guardians. Replaces `handleUpdateStudentStatus` / `handlePassengerStatusFromDriver`.
- **Batch:** `POST /api/v1/trips/{tripId}/boarding-events:batch` with `{ "events":[...] }` for a whole-stop scan (driver marks all at a stop). Same idempotency rules.

---

## 9. Allowed journey-status transitions **[DEFERRED enforcement]**

The enum and read-side derivation are implemented; the transition-validation write endpoints are not.

`BoardingEvent.event` per rider per trip:

```
(none) → WAITING → BOARDED → ALIGHTED
              ↘ ABSENT / NO_SHOW (terminal for the trip)
```
- `WAITING` may be set by SYSTEM at trip `BOARDING`.
- `BOARDED` requires a prior `WAITING` (or direct by DRIVER with reason).
- `ALIGHTED` requires `BOARDED`.
- `ABSENT`/`NO_SHOW` are terminal for that trip.
- Out-of-order writes return 409 with the current state. (Existing app allowed arbitrary mutation of one `journeyStatus` field with no history.)

---

## 10. Incidents & alerts (admin) **[DEFERRED]**

### `GET /api/v1/admin/incidents`  `?status=OPEN&severity=HIGH&tripId=&cursor=`
- ADMIN. Paginated. Item = full `Incident`.

### `POST /api/v1/admin/incidents/{id}/acknowledge` · `/resolve`
- ADMIN. Transitions `OPEN→ACKNOWLEDGED→RESOLVED`. 200 updated incident + `AuditEvent`. Emits `incident.updated`.

### `POST /api/v1/admin/notifications`
- ADMIN. Broadcast/targeted alert. Body: `{ "type":"DELAY", "severity":"MEDIUM", "title":"...", "body":"...", "audienceRole":"PARENT"?, "refs":{"tripId","routeId","vehicleId","studentId"}? }`. 201. Emits `notification.created` to the matched audience.
- Rate-limited (bulk-notification guard, §14).

---

## 11. Admin — fleet, routes, stops, people, trips, assignments **[DEFERRED]**

All ADMIN unless noted. **Target behavior:** mutations write `AuditEvent` and lists are cursor-paginated/filterable. Neither the Admin routes nor `AuditEvent` writers are implemented yet.

### Fleet
- `GET /api/v1/admin/vehicles` `?status=IN_SERVICE&cursor=` → `Vehicle[]`.
- `POST /api/v1/admin/vehicles` · `GET/PATCH /api/v1/admin/vehicles/{id}` · `DELETE .../{id}` (soft).
- `POST /api/v1/admin/vehicles/{id}/status` `{ "status":"MAINTENANCE", "reason":"..." }`.

### Routes & stops
- `GET /api/v1/admin/routes` `?isActive=true` → summary list.
- `POST /api/v1/admin/routes` · `GET/PATCH/DELETE /api/v1/admin/routes/{id}`.
- `GET /api/v1/admin/routes/{id}/stops` → ordered `RouteStop[]`.
- `POST /api/v1/admin/routes/{id}/stops` · `PATCH /api/v1/admin/stops/{stopId}` · `DELETE /api/v1/admin/stops/{stopId}`.
- `POST /api/v1/admin/routes/{id}/stops:reorder` `{ "orderedStopIds":[...] }` — atomic re-sequence (transaction; validates contiguity).

### People
- `GET /api/v1/admin/students` `?routeId=&enrollmentStatus=&q=&cursor=` → `StudentProfile[]` (+ active assignment summary).
- `POST /api/v1/admin/students` · `GET/PATCH /api/v1/admin/students/{id}`.
- `GET /api/v1/admin/drivers` · `POST` · `GET/PATCH /{id}`.
- `GET /api/v1/admin/guardians` · `POST /api/v1/admin/students/{id}/guardians` (link) · `DELETE /api/v1/admin/student-guardians/{linkId}`.

### Trips & assignment (crew/vehicle)
- `GET /api/v1/admin/trips` `?serviceDate=&routeId=&status=&direction=&cursor=`.
- `POST /api/v1/admin/trips` `{ "routeId", "serviceDate", "direction", "vehicleId"?, "driverId"?, "scheduledDepartureAt", "scheduledArrivalAt" }` — 409 on `UNIQUE(routeId, serviceDate, direction)` violation.
- `PATCH /api/v1/admin/trips/{id}/assignment` `{ "vehicleId"?, "driverId"? }` — crew/vehicle swap (validated against §9 invariants) + `AuditEvent`. Replaces the AI "breakdown_replace" mutation.
- `POST /api/v1/admin/trips/{id}/cancel` `{ "reason":"..." }` → `CANCELLED`, notifies affected riders/guardians.

### Ride assignments
- `GET /api/v1/admin/assignments` `?routeId=&studentId=&status=ACTIVE&cursor=`.
- `POST /api/v1/admin/assignments` `{ "studentId", "routeId", "pickupStopId", "dropStopId", "termId"? }` — 422 if stop∉route (invariant §9.1) or 409 if an active assignment exists.
- `PATCH /api/v1/admin/assignments/{id}` · `POST /api/v1/admin/assignments/{id}/end`.
- `POST /api/v1/admin/assignments:batch` `{ "operations":[...] }` — bulk reassignment (the AI "redistribution" action), atomic, one `AuditEvent` per change.

---

## 12. Route-change requests **[DEFERRED]**

### `POST /api/v1/me/route-change-requests`
- STUDENT / PARENT(linked). Body: `{ "requestedRouteId":"01J...", "requestedStopId":"01J...", "reason":"Address change" }`. Current assignment/stop are read server-side (never client-supplied names). 201 `{ "id", "status":"PENDING" }`.
- 422 if the requested stop is not on the requested route, or the student already has a pending request.

### `GET /api/v1/me/route-change-requests`
- STUDENT/PARENT(linked): own requests. 

### `GET /api/v1/admin/route-change-requests`  `?status=PENDING&cursor=`
- ADMIN. Paginated.

### `POST /api/v1/admin/route-change-requests/{id}/decide`
- ADMIN. Body: `{ "decision":"APPROVE" | "REJECT", "note":"..."? }`, `If-Match` for concurrency.
- On APPROVE: transactionally end the current `RideAssignment`, create the new one, set `status=APPROVED`, write `AuditEvent`, notify the student/guardian. 200 with the new assignment.
- On REJECT: `status=REJECTED` + notify. 409 if already decided.
- Fixes the existing bug where approval matched on the wrong key and reassigned nobody (audit).

### `POST /api/v1/admin/route-change-requests:batch-decide`
- ADMIN. `{ "ids":[...], "decision":"APPROVE" }` — atomic batch (existing `handleBatchProcess`).

---

## 13. Reports & operational summaries **[DEFERRED]**

### `GET /api/v1/admin/reports/ridership`  `?from=&to=&routeId=&groupBy=route|day`
- ADMIN. Aggregated ridership/utilization. `{ "series":[ { "key":"R2", "boardedCount":..., "tripCount":..., "avgUtilizationPercent":... } ] }`.

### `GET /api/v1/admin/reports/on-time-performance`  `?from=&to=&routeId=`
- `{ "series":[ { "routeCode":"R3", "avgDelayMinutes":6.2, "onTimePercent":71 } ] }`.

### `GET /api/v1/admin/reports/fee-collection`  `?termCode=FA26`
- `{ "totalBilledPkr":..., "collectedPkr":..., "outstandingPkr":..., "byStatus":{...} }`.

### `GET /api/v1/admin/summary` (command-center snapshot)
- One call for the admin dashboard header/HUD: `{ "activeTripCount", "vehicleCount", "registeredRiderCount", "fleetUtilizationPercent", "pendingRequestCount", "openIncidentCount", "fleetFreshness" }`. Replaces the client-side reductions in `App.tsx`.

- Reports are read-only aggregations; no export formats defined yet (CSV/PDF are future work, out of scope).

---

## 14. Rate limiting, CORS & protection **[IMPLEMENTED]**

| Operation class | Current limit | Notes |
|---|---|---|
| `GET /health` | Exempt | Liveness probes are never throttled |
| Login | 10 requests / 5 minutes / client IP | Independent route store; configurable via `AUTH_RATE_LIMIT_MAX` / `AUTH_RATE_LIMIT_WINDOW` |
| Refresh | 10 requests / 5 minutes / client IP | Independent route store, separate from login |
| Every other implemented route | 300 requests / minute / client IP | Global in-memory backstop, including logout |
| Deferred boarding/payment/broadcast limits | Not implemented | Target limits require their future endpoints |

- 429 responses use the standard `RATE_LIMITED` envelope and include `Retry-After`.
- Rate-limit stores are process-local memory. Counters reset on restart and are not shared across multiple API instances; no Redis or distributed limiter is used.
- There is **no account-level lockout, failure counter, exponential backoff, or per-user authenticated limit**. Login throttling is per client IP only.
- `TRUST_PROXY=false` is the secure default: `req.ip` is the immediate socket peer and `X-Forwarded-For` is ignored. To deploy behind a proxy, configure an explicit comma-separated allowlist of exact proxy IPs, CIDR ranges, or `loopback|linklocal|uniquelocal`. `true`, hop counts, hostnames, wildcards, and `/0` are refused at startup. With a trusted immediate peer, `req.ip` resolves to the right-most untrusted forwarded address, preventing a client from choosing a fresh rate-limit identity.
- CORS uses an exact-origin allowlist, `credentials: false`, and bearer authorization. Wildcards are refused in every environment. Development has a narrow loopback default when unset; production requires an explicit non-empty allowlist. CORS preflight is handled before the rate-limit hook and is not protected by the route limiter.
- **Audit limitation:** admin-mutation audit writes and structured authorization-failure audit logs are **not implemented**. The `AuditEvent` table exists but currently has no application writers. Normal 401/403 responses are not written to an audit log.

---

## 15. Endpoint summary (index)

| Group | Representative endpoints | Role | Status |
|---|---|---|---|
| Health | `/health` | public | **Implemented** |
| Auth/profile | `/auth/login`, `/auth/refresh`, `/auth/logout`, `/me` | public / any authenticated role | **Implemented** |
| Student ride | `/me/ride`, `/me/ride/history` (alias `/me/trips`), `/me/notifications` | STUDENT (**enrollment `ACTIVE`**, §2) | **Implemented** |
| Parent/children | `/me/children` | PARENT | **Implemented** (guardian foundation) |
| Parent/children | `/me/children/{id}/ride` (+fees/history/notifications) | PARENT, ADMIN | Deferred |
| Driver ops | `/me/trip`, `/me/trip/status`, `/me/trip/advance-stop`, `/me/trip/incidents` | DRIVER, ADMIN | Deferred |
| Boarding | `/trips/{tripId}/boarding-events` (+`:batch`) | DRIVER(assigned), ADMIN | Deferred |
| Fees | `/me/fees`, `/me/fees/payments`, `/admin/fees/invoices`, `/admin/payments/{id}/confirm` | STUDENT/PARENT/ADMIN | Deferred |
| Incidents/alerts | `/admin/incidents*`, `/admin/notifications` | ADMIN | Deferred |
| Fleet/routes/people/trips | `/admin/vehicles*`, `/admin/routes*`, `/admin/stops*`, `/admin/students*`, `/admin/drivers*`, `/admin/trips*`, `/admin/assignments*` | ADMIN | Deferred |
| Route-change | `/me/route-change-requests`, `/admin/route-change-requests*` | STUDENT/PARENT/ADMIN | Deferred |
| Reports | `/admin/reports/*`, `/admin/summary` | ADMIN | Deferred |
| Realtime | `/realtime/ticket`, WebSocket `/realtime` | scoped by role/resource | Deferred; see [`realtime-contract.md`](./realtime-contract.md) |

> **Design note:** endpoints model **domain operations and authorization boundaries**, not screens. Several React screens (AI recommendation drawer, what-if simulator, breakdown drill) are **admin decision-support** and are intentionally **not** given CRUD endpoints here; when an admin accepts such a suggestion it should resolve to a real domain write (`assignments:batch`, `trips/{id}/assignment`, `trips/{id}/cancel`) that is audited. See ADR‑009 / §7.6 of the domain model. These Admin writes and audit integration remain deferred.
