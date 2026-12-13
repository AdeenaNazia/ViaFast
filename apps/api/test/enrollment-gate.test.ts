// ─────────────────────────────────────────────────────────────────────────────
// Enrollment-status authorization gate (api-contract §2 layer 2, domain-model §2.1).
//
// domain-model §2.1 makes `ACTIVE` the ONLY status that means "riding in the current
// term" — `APPROVED` is explicitly "seat granted, NOT YET RIDING". So the Student
// transport surface is gated on an allowlist of exactly one value, enforced in
// `requireStudentContext` (the shared Student-context layer every route calls) and
// mirrored by `GET /me` when it decides whether to attach `activeAssignment`.
//
// Each fixture student below is given the SAME complete transport context — an ACTIVE
// assignment, today's trips, boarding events, a vehicle, a driver and a personally
// addressed notification — so a missing gate would return real route/vehicle/driver
// data rather than an empty payload. The ineligible statuses are then asserted to
// receive the documented 403 envelope with NONE of that data in the response text.
//
// Runs through `app.inject()` (no real sockets) against the isolated `viafast_test`
// database created by test/global-setup.ts. Fixtures are synthetic, namespaced by a
// per-run id, and deleted in `afterAll`; nothing here ever touches `viafast_dev`.
// Every request uses a UNIQUE source IP so per-IP rate-limit counters cannot leak
// between tests (same discipline as auth.test.ts / student.test.ts).
// ─────────────────────────────────────────────────────────────────────────────
import { randomUUID } from "node:crypto";
import type { FastifyInstance } from "fastify";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import {
  AssignmentStatus,
  BoardingEventType,
  BoardingSource,
  DriverStatus,
  EnrollmentStatus,
  NotificationType,
  RiderType,
  Severity,
  TripDirection,
  TripStatus,
  UserRole,
  UserStatus,
  VehicleType,
} from "../generated/prisma/client";
import { buildApp } from "../src/app";
import { campusServiceDate } from "../src/common/time";
import { isTransportEligible } from "../src/modules/student/student.service";
import { signAccessToken } from "../src/security/tokens";

const runId = randomUUID().slice(0, 8);
/** Unique, run-scoped id for every fixture row. */
const fid = (name: string): string => `${runId}-${name}`;
const emailOf = (name: string): string => `${name}-${runId}@viafast.test`;
const DAY_MS = 86_400_000;
const TODAY = campusServiceDate();
const daysAgo = (n: number): Date => new Date(TODAY.getTime() - n * DAY_MS);
/** A `@db.Time` value: the UTC epoch anchored at a wall-clock time. */
const clock = (h: number, m: number): Date => new Date(Date.UTC(1970, 0, 1, h, m, 0));

const STUDENT_URLS = [
  "/api/v1/me/ride",
  "/api/v1/me/ride/history",
  "/api/v1/me/trips",
  "/api/v1/me/notifications",
] as const;

// ── distinctive fixture strings; if any of these appears in a 403 body, the gate
//    leaked transport data. They are deliberately unique to this run. ──────────
const ROUTE_CODE = `EG-${runId}`;
const ROUTE_NAME = `Eligibility Corridor ${runId}`;
const PLATE_NUMBER = `PLT-EG-${runId}`;
const DRIVER_NAME = `Eligibility Driver ${runId}`;
const DRIVER_PHONE = "+923007654321";
const DRIVER_LICENSE = `LIC-EG-${runId}`;
const STOP_NAMES = [
  `Eligibility Gate ${runId}`,
  `Eligibility Midtown ${runId}`,
  `Eligibility Block C ${runId}`,
];

/** One fixture student per `EnrollmentStatus` value, all with identical transport data. */
const VARIANTS = [
  { key: "active", status: EnrollmentStatus.ACTIVE },
  { key: "approved", status: EnrollmentStatus.APPROVED },
  { key: "pending", status: EnrollmentStatus.PENDING },
  { key: "suspended", status: EnrollmentStatus.SUSPENDED },
  { key: "withdrawn", status: EnrollmentStatus.WITHDRAWN },
] as const;

interface StudentFixture {
  key: string;
  status: EnrollmentStatus;
  userId: string;
  token: string;
  profileId: string;
  studentNumber: string;
  fullName: string;
  assignmentId: string;
  notificationId: string;
  notificationTitle: string;
}

let app: FastifyInstance;
let ipSeq = 0;
const uniqueIp = (): string => {
  const n = ++ipSeq;
  return `10.7.${Math.floor(n / 250) % 250}.${(n % 250) + 1}`;
};

const students = new Map<string, StudentFixture>();
const byStatus = (status: EnrollmentStatus): StudentFixture => {
  const found = [...students.values()].find((s) => s.status === status);
  if (!found) throw new Error(`no fixture for ${status}`);
  return found;
};

const allUserIds: string[] = [];
const tripIds: string[] = [];
const notificationIds: string[] = [];
let termId: string;
let routeId: string;
let stopIds: string[] = [];
let vehicleId: string;
let driverProfileId: string;
let todayInboundTripId: string;
let todayReturnTripId: string;
let pastTripId: string;
let orphanToken: string; // STUDENT role, ACTIVE user, NO StudentProfile row
let parentToken: string; // PARENT role
let adminToken: string; // ADMIN role

/** Strings that must never appear in a response to an ineligible Student. */
function transportSecrets(): string[] {
  const secrets = [
    ROUTE_CODE,
    ROUTE_NAME,
    PLATE_NUMBER,
    DRIVER_NAME,
    DRIVER_PHONE,
    DRIVER_LICENSE,
    ...STOP_NAMES,
    todayInboundTripId,
    todayReturnTripId,
    pastTripId,
    routeId,
    vehicleId,
    driverProfileId,
    ...stopIds,
  ];
  for (const s of students.values()) {
    secrets.push(s.assignmentId, s.notificationId, s.notificationTitle, s.fullName);
  }
  return secrets.filter((v): v is string => typeof v === "string" && v.length > 0);
}

beforeAll(async () => {
  app = await buildApp({ logger: false });
  await app.ready();

  // ── shared transport fixture ────────────────────────────────────────────────
  termId = (
    await app.prisma.term.create({
      data: {
        id: fid("term"),
        code: `TERM-EG-${runId}`,
        name: "Eligibility Term",
        startDate: daysAgo(30),
        endDate: new Date(TODAY.getTime() + 60 * DAY_MS),
      },
      select: { id: true },
    })
  ).id;

  routeId = (
    await app.prisma.route.create({
      data: { id: fid("route"), code: ROUTE_CODE, name: ROUTE_NAME, colorHex: "#7B1FA2" },
      select: { id: true },
    })
  ).id;

  const stops = await app.prisma.routeStop.createManyAndReturn({
    data: STOP_NAMES.map((name, i) => ({
      id: fid(`stop-${i + 1}`),
      routeId,
      sequence: i + 1,
      name,
      latitude: 24.86 + i * 0.01,
      longitude: 67.0 + i * 0.01,
      distanceFromOriginKm: i * 4.2,
      scheduledInboundTime: clock(7, 30 + i * 15),
      scheduledReturnTime: clock(16, 0 - i * 15),
    })),
    select: { id: true, sequence: true },
  });
  stopIds = stops.sort((a, b) => a.sequence - b.sequence).map((s) => s.id);

  const driverUserId = (
    await app.prisma.user.create({
      data: { email: emailOf("eg-driver"), primaryRole: UserRole.DRIVER, status: UserStatus.ACTIVE },
      select: { id: true },
    })
  ).id;
  allUserIds.push(driverUserId);

  vehicleId = (
    await app.prisma.vehicle.create({
      data: {
        id: fid("veh"),
        plateNumber: PLATE_NUMBER,
        vehicleType: VehicleType.COASTER,
        seatCapacity: 22,
      },
      select: { id: true },
    })
  ).id;

  driverProfileId = (
    await app.prisma.driverProfile.create({
      data: {
        id: fid("drv"),
        userId: driverUserId,
        fullName: DRIVER_NAME,
        phoneE164: DRIVER_PHONE,
        licenseNumber: DRIVER_LICENSE,
        ratingAvg: 4.6,
        employmentStatus: DriverStatus.ACTIVE,
      },
      select: { id: true },
    })
  ).id;

  const trips = await app.prisma.trip.createManyAndReturn({
    data: [
      {
        id: fid("trip-today-in"), routeId, serviceDate: TODAY, direction: TripDirection.INBOUND,
        vehicleId, driverId: driverProfileId, status: TripStatus.BOARDING, delayMinutes: 3,
        scheduledDepartureAt: new Date(TODAY.getTime() + 7 * 3_600_000),
        scheduledArrivalAt: new Date(TODAY.getTime() + 8.5 * 3_600_000),
      },
      {
        id: fid("trip-today-ret"), routeId, serviceDate: TODAY, direction: TripDirection.RETURN,
        vehicleId, driverId: driverProfileId, status: TripStatus.SCHEDULED, delayMinutes: 0,
        scheduledDepartureAt: new Date(TODAY.getTime() + 15.5 * 3_600_000),
        scheduledArrivalAt: new Date(TODAY.getTime() + 17 * 3_600_000),
      },
      {
        id: fid("trip-past"), routeId, serviceDate: daysAgo(3), direction: TripDirection.INBOUND,
        vehicleId, driverId: driverProfileId, status: TripStatus.COMPLETED, delayMinutes: 0,
        scheduledDepartureAt: new Date(daysAgo(3).getTime() + 7 * 3_600_000),
        scheduledArrivalAt: new Date(daysAgo(3).getTime() + 8.5 * 3_600_000),
      },
    ],
    select: { id: true },
  });
  tripIds.push(...trips.map((t) => t.id));
  todayInboundTripId = fid("trip-today-in");
  todayReturnTripId = fid("trip-today-ret");
  pastTripId = fid("trip-past");

  // ── one student per enrollment status, each fully provisioned ───────────────
  const boardingEvents: Array<Record<string, unknown>> = [];
  const notifications: Array<Record<string, unknown>> = [];

  for (const variant of VARIANTS) {
    const user = await app.prisma.user.create({
      data: {
        email: emailOf(`eg-${variant.key}`),
        primaryRole: UserRole.STUDENT,
        status: UserStatus.ACTIVE,
      },
      select: { id: true },
    });
    allUserIds.push(user.id);

    const profile = await app.prisma.studentProfile.create({
      data: {
        id: fid(`sp-${variant.key}`),
        userId: user.id,
        studentNumber: `EG-${variant.key}-${runId}`,
        fullName: `Eligibility ${variant.key} ${runId}`,
        department: "Computer Science",
        semester: "Fall 2026",
        enrollmentStatus: variant.status,
      },
      select: { id: true },
    });

    const assignment = await app.prisma.rideAssignment.create({
      data: {
        id: fid(`ra-${variant.key}`),
        riderType: RiderType.STUDENT,
        studentId: profile.id,
        routeId,
        pickupStopId: stopIds[1]!,
        dropStopId: stopIds[2]!,
        termId,
        status: AssignmentStatus.ACTIVE,
        effectiveFrom: daysAgo(10),
        effectiveTo: null,
      },
      select: { id: true },
    });

    // Today's run is still OPEN for this rider (BOARDED, never alighted) — which is
    // why `/me/ride/history` is NOT purely historical: without the gate it would
    // disclose the current day's vehicle plate and pickup stop name.
    boardingEvents.push(
      {
        id: fid(`be-today-${variant.key}`), tripId: todayInboundTripId, riderType: RiderType.STUDENT,
        studentId: profile.id, stopId: stopIds[1]!, event: BoardingEventType.BOARDED,
        source: BoardingSource.DRIVER, occurredAt: new Date(TODAY.getTime() + 7.2 * 3_600_000),
      },
      {
        id: fid(`be-past-1-${variant.key}`), tripId: pastTripId, riderType: RiderType.STUDENT,
        studentId: profile.id, stopId: stopIds[1]!, event: BoardingEventType.BOARDED,
        source: BoardingSource.DRIVER, occurredAt: new Date(daysAgo(3).getTime() + 7.2 * 3_600_000),
      },
      {
        id: fid(`be-past-2-${variant.key}`), tripId: pastTripId, riderType: RiderType.STUDENT,
        studentId: profile.id, stopId: stopIds[2]!, event: BoardingEventType.ALIGHTED,
        source: BoardingSource.DRIVER, occurredAt: new Date(daysAgo(3).getTime() + 8.2 * 3_600_000),
      },
    );

    const notificationTitle = `Eligibility notice ${variant.key} ${runId}`;
    notifications.push({
      id: fid(`not-${variant.key}`),
      type: NotificationType.INFO,
      severity: Severity.LOW,
      title: notificationTitle,
      body: `Body of ${notificationTitle}`,
      audienceRole: UserRole.STUDENT,
      studentId: profile.id,
      routeId: null,
      tripId: null,
      createdAt: new Date(Date.now() - 5 * 60_000),
    });

    students.set(variant.key, {
      key: variant.key,
      status: variant.status,
      userId: user.id,
      token: (await signAccessToken(user.id)).token,
      profileId: profile.id,
      studentNumber: `EG-${variant.key}-${runId}`,
      fullName: `Eligibility ${variant.key} ${runId}`,
      assignmentId: assignment.id,
      notificationId: fid(`not-${variant.key}`),
      notificationTitle,
    });
  }

  await app.prisma.boardingEvent.createMany({ data: boardingEvents as never });
  const createdNotifications = await app.prisma.notification.createManyAndReturn({
    data: notifications as never,
    select: { id: true },
  });
  notificationIds.push(...createdNotifications.map((n) => n.id));

  // ── non-Student / profile-less callers ──────────────────────────────────────
  const orphanUserId = (
    await app.prisma.user.create({
      data: { email: emailOf("eg-orphan"), primaryRole: UserRole.STUDENT, status: UserStatus.ACTIVE },
      select: { id: true },
    })
  ).id;
  const parentUserId = (
    await app.prisma.user.create({
      data: { email: emailOf("eg-parent"), primaryRole: UserRole.PARENT, status: UserStatus.ACTIVE },
      select: { id: true },
    })
  ).id;
  const adminUserId = (
    await app.prisma.user.create({
      data: { email: emailOf("eg-admin"), primaryRole: UserRole.ADMIN, status: UserStatus.ACTIVE },
      select: { id: true },
    })
  ).id;
  allUserIds.push(orphanUserId, parentUserId, adminUserId);

  orphanToken = (await signAccessToken(orphanUserId)).token;
  parentToken = (await signAccessToken(parentUserId)).token;
  adminToken = (await signAccessToken(adminUserId)).token;
}, 180_000);

afterAll(async () => {
  try {
    // Delete in FK-safe order (many of these relations are onDelete: Restrict).
    await app.prisma.notificationRead.deleteMany({
      where: { id: { startsWith: `${runId}-` } },
    });
    await app.prisma.notification.deleteMany({ where: { id: { in: notificationIds } } });
    await app.prisma.boardingEvent.deleteMany({ where: { id: { startsWith: `${runId}-` } } });
    await app.prisma.trip.deleteMany({ where: { id: { in: tripIds } } });
    await app.prisma.rideAssignment.deleteMany({ where: { id: { startsWith: `${runId}-` } } });
    await app.prisma.routeStop.deleteMany({ where: { routeId } });
    await app.prisma.route.deleteMany({ where: { id: routeId } });
    await app.prisma.vehicle.deleteMany({ where: { id: vehicleId } });
    await app.prisma.driverProfile.deleteMany({ where: { id: driverProfileId } });
    await app.prisma.studentProfile.deleteMany({ where: { id: { startsWith: `${runId}-` } } });
    await app.prisma.term.deleteMany({ where: { id: termId } });
    await app.prisma.user.deleteMany({ where: { id: { in: allUserIds } } });
  } finally {
    await app.close();
  }
}, 180_000);

/** GET with the caller's bearer token and a fresh source IP. */
async function get(url: string, token: string | null) {
  return app.inject({
    method: "GET",
    url,
    remoteAddress: uniqueIp(),
    ...(token ? { headers: { authorization: `Bearer ${token}` } } : {}),
  });
}

const INELIGIBLE = VARIANTS.filter((v) => v.status !== EnrollmentStatus.ACTIVE);

/** Assert the documented 403 envelope AND that no transport data rode along with it. */
async function expectRefusedWithNoLeak(res: Awaited<ReturnType<typeof get>>): Promise<void> {
  expect(res.statusCode).toBe(403);
  expect(res.headers["x-request-id"]).toBeTruthy();
  const body = res.json() as { error?: { code?: string; message?: string; requestId?: string } };
  expect(body.error).toMatchObject({ code: "FORBIDDEN" });
  expect(body.error?.requestId).toBeTruthy();
  // The message must not disclose WHICH status the account has (§4: avoid exposing
  // unnecessary details about the account status).
  expect(body.error?.message).not.toMatch(/WITHDRAWN|SUSPENDED|PENDING|APPROVED/i);
  for (const secret of transportSecrets()) {
    expect(res.body).not.toContain(secret);
  }
}

describe("Enrollment eligibility predicate (pure, no database)", () => {
  it("treats ACTIVE as the only transport-eligible enrollment status", () => {
    // Membership is asserted deliberately: adding a value to the enum must break
    // this test so the allowlist in student.service.ts gets reviewed, rather than
    // silently becoming eligible or ineligible by accident.
    expect([...Object.values(EnrollmentStatus)].sort()).toEqual([
      "ACTIVE",
      "APPROVED",
      "PENDING",
      "SUSPENDED",
      "WITHDRAWN",
    ]);
    for (const status of Object.values(EnrollmentStatus)) {
      expect(isTransportEligible(status)).toBe(status === EnrollmentStatus.ACTIVE);
    }
  });

  it("fails closed on a value that is not a valid enrollment status", () => {
    // The database enum cannot store these, so the guarantee is checked directly:
    // an allowlist means an unknown value is ineligible by construction.
    expect(isTransportEligible("NOT_A_REAL_STATUS" as EnrollmentStatus)).toBe(false);
    expect(isTransportEligible("active" as EnrollmentStatus)).toBe(false);
    expect(isTransportEligible("" as EnrollmentStatus)).toBe(false);
    expect(isTransportEligible(undefined as unknown as EnrollmentStatus)).toBe(false);
    expect(isTransportEligible(null as unknown as EnrollmentStatus)).toBe(false);
  });
});

describe("Eligible (ACTIVE) Student keeps full access", () => {
  const active = () => byStatus(EnrollmentStatus.ACTIVE);

  it("1. can access every Student transport endpoint", async () => {
    for (const url of STUDENT_URLS) {
      const res = await get(url, active().token);
      expect(res.statusCode, url).toBe(200);
    }
  });

  it("2. retrieves their assigned current ride, including vehicle, driver and stops", async () => {
    const res = await get("/api/v1/me/ride", active().token);
    expect(res.statusCode).toBe(200);
    const body = res.json();

    expect(body.student).toMatchObject({
      studentProfileId: active().profileId,
      studentNumber: active().studentNumber,
      enrollmentStatus: "ACTIVE",
    });
    expect(body.term).toMatchObject({ id: termId });
    expect(body.assignment).toMatchObject({
      id: active().assignmentId,
      routeId,
      pickupStop: { id: stopIds[1]!, name: STOP_NAMES[1]! },
      dropStop: { id: stopIds[2]!, name: STOP_NAMES[2]! },
    });
    expect(body.assignment.route).toMatchObject({ code: ROUTE_CODE, name: ROUTE_NAME });
    expect(body.trips.inbound).toMatchObject({
      tripId: todayInboundTripId,
      direction: "INBOUND",
      vehicle: { plateNumber: PLATE_NUMBER },
      driver: { fullName: DRIVER_NAME },
    });
    expect(body.trips.return).toMatchObject({ tripId: todayReturnTripId, direction: "RETURN" });
    // `journeyStatus` is the LATEST BoardingEvent type for the current trip (§4.4).
    expect(body.journeyStatus).toBe("BOARDED");
  });

  it("3. retrieves their history, including the still-open current-day trip", async () => {
    const res = await get("/api/v1/me/ride/history", active().token);
    expect(res.statusCode).toBe(200);
    const rows = res.json().data as Array<Record<string, unknown>>;
    const byTrip = new Map(rows.map((r) => [r.tripId as string, r]));

    // Past trip: boarded + alighted => COMPLETED.
    expect(byTrip.get(pastTripId)).toMatchObject({
      routeCode: ROUTE_CODE,
      plateNumber: PLATE_NUMBER,
      outcome: "COMPLETED",
    });
    // Today's trip: boarded, never alighted => still IN_PROGRESS. This is the
    // evidence that history is not purely historical, so gating it is not
    // "indiscriminate blocking of historical information".
    expect(byTrip.get(todayInboundTripId)).toMatchObject({
      routeCode: ROUTE_CODE,
      plateNumber: PLATE_NUMBER,
      pickupStopName: STOP_NAMES[1]!,
      outcome: "IN_PROGRESS",
    });
  });

  it("4. retrieves their notifications", async () => {
    const res = await get("/api/v1/me/notifications", active().token);
    expect(res.statusCode).toBe(200);
    const rows = res.json().data as Array<{ id: string; title: string }>;
    expect(rows.map((r) => r.id)).toContain(active().notificationId);
    expect(rows.find((r) => r.id === active().notificationId)?.title).toBe(
      active().notificationTitle,
    );
  });

  it("sees activeAssignment on GET /me", async () => {
    const res = await get("/api/v1/me", active().token);
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.student).toMatchObject({ enrollmentStatus: "ACTIVE" });
    expect(body.activeAssignment).toMatchObject({
      id: active().assignmentId,
      routeId,
      pickupStopId: stopIds[1]!,
      dropStopId: stopIds[2]!,
    });
  });
});

describe("Ineligible Students are refused", () => {
  it("5. WITHDRAWN Student cannot retrieve active ride information", async () => {
    await expectRefusedWithNoLeak(await get("/api/v1/me/ride", byStatus(EnrollmentStatus.WITHDRAWN).token));
  });

  it("6. SUSPENDED Student cannot retrieve active ride information", async () => {
    await expectRefusedWithNoLeak(await get("/api/v1/me/ride", byStatus(EnrollmentStatus.SUSPENDED).token));
  });

  it("refuses every other non-ACTIVE status on /me/ride (APPROVED, PENDING)", async () => {
    // domain-model §2.1: APPROVED = "seat granted, not yet riding"; PENDING has not
    // been approved. Neither may see active transport information.
    for (const variant of [EnrollmentStatus.APPROVED, EnrollmentStatus.PENDING]) {
      await expectRefusedWithNoLeak(await get("/api/v1/me/ride", byStatus(variant).token));
    }
  });

  it("7. leaks no vehicle, driver, route, pickup or tracking information on any endpoint", async () => {
    for (const variant of INELIGIBLE) {
      const student = byStatus(variant.status);
      for (const url of STUDENT_URLS) {
        const res = await get(url, student.token);
        expect(res.statusCode, `${variant.key} ${url}`).toBe(403);
        // Tracking is never implemented in this phase, but assert the word cannot
        // appear either, so a future tracking payload cannot leak through a 403.
        expect(res.body.toLowerCase()).not.toContain("tracking");
        for (const secret of transportSecrets()) {
          expect(res.body, `${variant.key} ${url} leaked ${secret}`).not.toContain(secret);
        }
      }
    }
  });

  it("8. cannot bypass the gate through the /me/trips alias or /me/ride/history", async () => {
    for (const variant of INELIGIBLE) {
      const student = byStatus(variant.status);
      for (const url of ["/api/v1/me/trips", "/api/v1/me/ride/history"]) {
        await expectRefusedWithNoLeak(await get(url, student.token));
      }
      // Query variations must not change the outcome either.
      await expectRefusedWithNoLeak(await get("/api/v1/me/trips?limit=1", student.token));
      await expectRefusedWithNoLeak(
        await get("/api/v1/me/ride/history?limit=100&from=2020-01-01", student.token),
      );
    }
  });

  it("9. cannot bypass the gate through the notification endpoint", async () => {
    for (const variant of INELIGIBLE) {
      await expectRefusedWithNoLeak(
        await get("/api/v1/me/notifications", byStatus(variant.status).token),
      );
    }
  });

  it("10. resolves enrollment from the authenticated profile, never from client input", async () => {
    const withdrawn = byStatus(EnrollmentStatus.WITHDRAWN);
    const active = byStatus(EnrollmentStatus.ACTIVE);

    // A WITHDRAWN caller naming an ACTIVE student's ids stays refused: nothing in
    // the query string can widen the gate.
    for (const url of [
      `/api/v1/me/ride?studentId=${active.profileId}`,
      `/api/v1/me/trips?studentId=${active.profileId}`,
      `/api/v1/me/notifications?studentId=${active.profileId}`,
    ]) {
      const res = await get(url, withdrawn.token);
      expect(res.statusCode, url).toBe(403);
      expect(res.json().error.code).toBe("FORBIDDEN");
      expect(res.body).not.toContain(active.assignmentId);
      expect(res.body).not.toContain(active.notificationTitle);
    }

    // And an ACTIVE caller naming a WITHDRAWN student's id still gets ONLY their own
    // data — the query parameter is ignored, not honoured.
    const ride = await get(`/api/v1/me/ride?studentId=${withdrawn.profileId}`, active.token);
    expect(ride.statusCode).toBe(200);
    expect(ride.json().student).toMatchObject({
      studentProfileId: active.profileId,
      enrollmentStatus: "ACTIVE",
    });
    expect(ride.json().assignment.id).toBe(active.assignmentId);

    const notifications = await get(
      `/api/v1/me/notifications?studentId=${withdrawn.profileId}`,
      active.token,
    );
    expect(notifications.statusCode).toBe(200);
    const ids = (notifications.json().data as Array<{ id: string }>).map((r) => r.id);
    expect(ids).toContain(active.notificationId);
    expect(ids).not.toContain(withdrawn.notificationId);
  });

  it("re-reads enrollment status per request rather than trusting the issued token", async () => {
    const pending = byStatus(EnrollmentStatus.PENDING);
    // Same token throughout: only the DATABASE row changes.
    expect((await get("/api/v1/me/ride", pending.token)).statusCode).toBe(403);
    try {
      await app.prisma.studentProfile.update({
        where: { id: pending.profileId },
        data: { enrollmentStatus: EnrollmentStatus.ACTIVE },
      });
      expect((await get("/api/v1/me/ride", pending.token)).statusCode).toBe(200);

      await app.prisma.studentProfile.update({
        where: { id: pending.profileId },
        data: { enrollmentStatus: EnrollmentStatus.SUSPENDED },
      });
      expect((await get("/api/v1/me/ride", pending.token)).statusCode).toBe(403);
    } finally {
      await app.prisma.studentProfile.update({
        where: { id: pending.profileId },
        data: { enrollmentStatus: EnrollmentStatus.PENDING },
      });
    }
    expect((await get("/api/v1/me/ride", pending.token)).statusCode).toBe(403);
  });
});

describe("Regression and edge cases", () => {
  it("11. a STUDENT-role account with no StudentProfile keeps the existing safe 403", async () => {
    for (const url of STUDENT_URLS) {
      const res = await get(url, orphanToken);
      expect(res.statusCode, url).toBe(403);
      const body = res.json();
      expect(body.error.code).toBe("FORBIDDEN");
      // The pre-existing message, unchanged by the enrollment gate.
      expect(body.error.message).toMatch(/not linked to a student record/i);
    }
  });

  it("12. non-Student roles are still refused by the role gate, not the enrollment gate", async () => {
    for (const token of [parentToken, adminToken]) {
      for (const url of STUDENT_URLS) {
        const res = await get(url, token);
        expect(res.statusCode, url).toBe(403);
        const body = res.json();
        expect(body.error.code).toBe("FORBIDDEN");
        expect(body.error.message).toMatch(/role/i);
        for (const secret of transportSecrets()) expect(res.body).not.toContain(secret);
      }
    }
  });

  it("keeps GET /me reachable for ineligible Students but omits activeAssignment", async () => {
    // /me is the any-role identity surface and the only place a Student can read
    // their OWN enrollmentStatus, so it must not 403 — otherwise a suspended
    // Student could not see why they lost access. The one piece of active transport
    // information it carries is dropped instead, reusing the documented
    // "key absent, not null" shape (api-contract §3).
    for (const variant of INELIGIBLE) {
      const student = byStatus(variant.status);
      const res = await get("/api/v1/me", student.token);
      expect(res.statusCode, variant.key).toBe(200);
      const body = res.json();
      expect(body.student).toMatchObject({
        id: student.profileId,
        studentNumber: student.studentNumber,
        enrollmentStatus: variant.status,
      });
      expect(body).not.toHaveProperty("activeAssignment");
      expect(res.body).not.toContain(student.assignmentId);
      expect(res.body).not.toContain(routeId);
      expect(res.body).not.toContain(PLATE_NUMBER);
      expect(res.body).not.toContain(DRIVER_NAME);
    }
  });

  it("leaves GET /me unchanged for callers without a StudentProfile", async () => {
    for (const token of [parentToken, adminToken]) {
      const res = await get("/api/v1/me", token);
      expect(res.statusCode).toBe(200);
      const body = res.json();
      expect(body.user).toBeTruthy();
      expect(body).not.toHaveProperty("student");
      expect(body).not.toHaveProperty("activeAssignment");
    }
  });

  it("does not modify any enrollment status or transport record while refusing", async () => {
    const before = await app.prisma.studentProfile.findMany({
      where: { id: { startsWith: `${runId}-` } },
      select: { id: true, enrollmentStatus: true, updatedAt: true },
      orderBy: { id: "asc" },
    });
    const assignmentsBefore = await app.prisma.rideAssignment.findMany({
      where: { id: { startsWith: `${runId}-` } },
      select: { id: true, status: true, deletedAt: true },
      orderBy: { id: "asc" },
    });

    for (const variant of INELIGIBLE) {
      for (const url of STUDENT_URLS) await get(url, byStatus(variant.status).token);
    }

    const after = await app.prisma.studentProfile.findMany({
      where: { id: { startsWith: `${runId}-` } },
      select: { id: true, enrollmentStatus: true, updatedAt: true },
      orderBy: { id: "asc" },
    });
    const assignmentsAfter = await app.prisma.rideAssignment.findMany({
      where: { id: { startsWith: `${runId}-` } },
      select: { id: true, status: true, deletedAt: true },
      orderBy: { id: "asc" },
    });

    // Compared as plain values: the gate must be a pure read, never a write.
    expect(after.map((r) => [r.id, r.enrollmentStatus, r.updatedAt.getTime()])).toEqual(
      before.map((r) => [r.id, r.enrollmentStatus, r.updatedAt.getTime()]),
    );
    expect(assignmentsAfter).toEqual(assignmentsBefore);
  });

  it("14/15. does not disturb the fixtures the other suites rely on", async () => {
    // The ACTIVE fixture must still work after every status flip above, proving this
    // file leaves the shared eligibility rule in its original state.
    const active = byStatus(EnrollmentStatus.ACTIVE);
    expect((await get("/api/v1/me/ride", active.token)).statusCode).toBe(200);
    expect((await get("/api/v1/me/ride/history", active.token)).statusCode).toBe(200);
    expect((await get("/api/v1/me/notifications", active.token)).statusCode).toBe(200);
  });
});
