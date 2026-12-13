// ─────────────────────────────────────────────────────────────────────────────
// SEC-2 regression: notification ref FKs are ON DELETE RESTRICT.
//
// Before the 20261207120000_notification_refs_restrict migration the four
// Notification ref FKs were ON DELETE SET NULL: hard-deleting a referenced
// trip/route/vehicle/student silently nulled the ref and converted a targeted
// notification into an untargeted broadcast visible to every eligible Student.
// These tests prove the database now REFUSES such deletes (P2003), the refs
// survive intact, visibility is unchanged, and deletion still works once the
// referencing notifications are removed (Restrict, not a permanent block).
//
// Runs against the isolated `viafast_test` database only; fixtures are
// namespaced by a per-run id and cleaned up in afterAll.
// ─────────────────────────────────────────────────────────────────────────────
import { randomUUID } from "node:crypto";
import type { FastifyInstance } from "fastify";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import {
  AssignmentStatus,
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
import { signAccessToken } from "../src/security/tokens";

const runId = randomUUID().slice(0, 8);
const fid = (name: string): string => `${runId}-${name}`;
const TODAY = campusServiceDate();

let app: FastifyInstance;
let ipSeq = 0;
const uniqueIp = (): string => `10.2.0.${++ipSeq}`;

let userId: string;
let studentProfileId: string;
let studentToken: string;
let routeMainId: string; // carries today's trip + the student's assignment
let routeBareId: string; // no trips: isolates the route-ref FK from Trip's own Restrict
let stopId: string;
let vehicleId: string;
let tripId: string;
let assignmentId: string;
let nTrip: string;
let nRoute: string;
let nVehicle: string;
let nStudent: string;
let nBroadcast: string;

beforeAll(async () => {
  app = await buildApp({ logger: false });
  await app.ready();

  userId = (
    await app.prisma.user.create({
      data: { id: fid("usr"), email: `refs-${runId}@viafast.test`, primaryRole: UserRole.STUDENT, status: UserStatus.ACTIVE },
      select: { id: true },
    })
  ).id;
  studentToken = (await signAccessToken(userId)).token;

  studentProfileId = (
    await app.prisma.studentProfile.create({
      data: {
        id: fid("sp"), userId, studentNumber: `S-REFS-${runId}`, fullName: "Refs Test",
        department: "Computer Science", semester: "Fall 2026", enrollmentStatus: EnrollmentStatus.ACTIVE,
      },
      select: { id: true },
    })
  ).id;

  routeMainId = (
    await app.prisma.route.create({
      data: { id: fid("route-main"), code: `RM-${runId}`, name: "Refs Corridor", colorHex: "#1B5E20" },
      select: { id: true },
    })
  ).id;
  routeBareId = (
    await app.prisma.route.create({
      data: { id: fid("route-bare"), code: `RB-${runId}`, name: "Bare Corridor", colorHex: "#0D47A1" },
      select: { id: true },
    })
  ).id;

  stopId = (
    await app.prisma.routeStop.create({
      data: {
        id: fid("stop"), routeId: routeMainId, sequence: 1, name: "Refs Gate",
        latitude: 24.86, longitude: 67.0, distanceFromOriginKm: 0,
      },
      select: { id: true },
    })
  ).id;

  vehicleId = (
    await app.prisma.vehicle.create({
      data: { id: fid("veh"), plateNumber: `PLT-REFS-${runId}`, vehicleType: VehicleType.COASTER, seatCapacity: 22 },
      select: { id: true },
    })
  ).id;

  tripId = (
    await app.prisma.trip.create({
      data: {
        id: fid("trip"), routeId: routeMainId, serviceDate: TODAY, direction: TripDirection.INBOUND,
        vehicleId, status: TripStatus.SCHEDULED,
        scheduledDepartureAt: new Date(TODAY.getTime() + 7 * 3_600_000),
        scheduledArrivalAt: new Date(TODAY.getTime() + 8 * 3_600_000),
      },
      select: { id: true },
    })
  ).id;

  assignmentId = (
    await app.prisma.rideAssignment.create({
      data: {
        id: fid("ra"), riderType: RiderType.STUDENT, studentId: studentProfileId,
        routeId: routeMainId, pickupStopId: stopId, dropStopId: stopId,
        status: AssignmentStatus.ACTIVE, effectiveFrom: new Date(TODAY.getTime() - 10 * 86_400_000), effectiveTo: null,
      },
      select: { id: true },
    })
  ).id;

  const base = (id: string, title: string) => ({
    id, type: NotificationType.INFO, severity: Severity.LOW, title, body: `Body of ${title}`, audienceRole: null,
  });
  await app.prisma.notification.createMany({
    data: [
      { ...base(fid("not-trip"), "Trip-scoped alert"), tripId },
      { ...base(fid("not-route"), "Route-scoped alert"), routeId: routeBareId },
      { ...base(fid("not-vehicle"), "Vehicle-scoped alert"), vehicleId },
      { ...base(fid("not-student"), "Personally addressed"), studentId: studentProfileId },
      { ...base(fid("not-broadcast"), "Untargeted broadcast") },
    ],
  });
  nTrip = fid("not-trip");
  nRoute = fid("not-route");
  nVehicle = fid("not-vehicle");
  nStudent = fid("not-student");
  nBroadcast = fid("not-broadcast");
}, 180_000);

afterAll(async () => {
  try {
    // FK-safe order; deleteMany keeps this idempotent after test 5's deletions.
    await app.prisma.notificationRead.deleteMany({ where: { notificationId: { startsWith: `${runId}-` } } });
    await app.prisma.notification.deleteMany({ where: { id: { startsWith: `${runId}-` } } });
    await app.prisma.trip.deleteMany({ where: { id: { startsWith: `${runId}-` } } });
    await app.prisma.rideAssignment.deleteMany({ where: { id: { startsWith: `${runId}-` } } });
    await app.prisma.routeStop.deleteMany({ where: { id: { startsWith: `${runId}-` } } });
    await app.prisma.route.deleteMany({ where: { id: { startsWith: `${runId}-` } } });
    await app.prisma.vehicle.deleteMany({ where: { id: { startsWith: `${runId}-` } } });
    await app.prisma.studentProfile.deleteMany({ where: { id: { startsWith: `${runId}-` } } });
    await app.prisma.refreshToken.deleteMany({ where: { userId } });
    await app.prisma.user.deleteMany({ where: { id: userId } });
  } finally {
    await app.close();
  }
}, 180_000);

async function get(url: string, token: string) {
  return app.inject({ method: "GET", url, remoteAddress: uniqueIp(), headers: { authorization: `Bearer ${token}` } });
}

describe("notification ref FK policy (SEC-2)", () => {
  it("1. refuses to hard-delete a trip referenced by a notification and keeps the ref", async () => {
    await expect(app.prisma.trip.delete({ where: { id: tripId } })).rejects.toMatchObject({ code: "P2003" });
    const row = await app.prisma.notification.findUnique({ where: { id: nTrip }, select: { tripId: true } });
    expect(row!.tripId).toBe(tripId);
  });

  it("2. refuses to hard-delete a route referenced by a notification and keeps the ref", async () => {
    // routeBareId has no trips, so a failure here can only come from the notification FK.
    await expect(app.prisma.route.delete({ where: { id: routeBareId } })).rejects.toMatchObject({ code: "P2003" });
    const row = await app.prisma.notification.findUnique({ where: { id: nRoute }, select: { routeId: true } });
    expect(row!.routeId).toBe(routeBareId);
  });

  it("3. refuses to hard-delete a vehicle referenced by a notification and keeps the ref", async () => {
    await expect(app.prisma.vehicle.delete({ where: { id: vehicleId } })).rejects.toMatchObject({ code: "P2003" });
    const row = await app.prisma.notification.findUnique({ where: { id: nVehicle }, select: { vehicleId: true } });
    expect(row!.vehicleId).toBe(vehicleId);
  });

  it("4. refuses to hard-delete a student profile referenced by a notification and keeps the ref", async () => {
    await expect(app.prisma.studentProfile.delete({ where: { id: studentProfileId } })).rejects.toMatchObject({ code: "P2003" });
    const row = await app.prisma.notification.findUnique({ where: { id: nStudent }, select: { studentId: true } });
    expect(row!.studentId).toBe(studentProfileId);
  });

  it("5. keeps API visibility unchanged after the refused deletes (no broadcast conversion)", async () => {
    const res = await get("/api/v1/me/notifications?limit=100", studentToken);
    expect(res.statusCode).toBe(200);
    const ids = res.json().data.map((n: { id: string }) => n.id);
    // The vehicle-scoped alert still resolves through today's trip on the active
    // route — it was NOT nulled into an untargeted broadcast by the delete attempts.
    expect(ids).toContain(nVehicle);
    expect(ids).toContain(nTrip);
    expect(ids).toContain(nStudent);
    expect(ids).toContain(nBroadcast);
    // The bare-corridor alert remains scoped to its own route, not broadcast.
    expect(ids).not.toContain(nRoute);
  });

  it("6. allows deletion once the referencing notifications are removed (Restrict, not a block)", async () => {
    await app.prisma.notification.deleteMany({ where: { id: { in: [nTrip, nRoute, nVehicle, nStudent] } } });
    await app.prisma.trip.delete({ where: { id: tripId } });
    await app.prisma.vehicle.delete({ where: { id: vehicleId } });
    await app.prisma.route.delete({ where: { id: routeBareId } });
    await app.prisma.rideAssignment.delete({ where: { id: assignmentId } });
    await app.prisma.studentProfile.delete({ where: { id: studentProfileId } });
    // The untargeted broadcast is unaffected by any of the deletions.
    const broadcast = await app.prisma.notification.findUnique({ where: { id: nBroadcast }, select: { id: true } });
    expect(broadcast!.id).toBe(nBroadcast);
  });
});