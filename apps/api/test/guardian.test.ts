// ─────────────────────────────────────────────────────────────────────────────
// Guardian authorization foundation tests (api-contract §2/§5).
//
// Covers: linked/unlinked guardians, multiple children and multiple guardians,
// non-ACTIVE enrollment (listed but transport-blocked), canTrack=false (tracking
// only, never guardianship), the new default-false canTrack column, suspended
// guardian accounts, revoked links (hard delete ⇒ immediate loss of access),
// orphan PARENT accounts, role gates with NO admin bypass, and PII minimization.
//
// Child-scoped ride/history/fees endpoints are deferred, so the three resolver
// checks are exercised directly against app.prisma; /me/children is exercised
// through the real HTTP layer via app.inject(). Runs against viafast_test only.
// ─────────────────────────────────────────────────────────────────────────────
import { randomUUID } from "node:crypto";
import type { FastifyInstance } from "fastify";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { EnrollmentStatus, UserRole, UserStatus } from "../generated/prisma/client";
import { buildApp } from "../src/app";
import type { AuthenticatedUser } from "../src/common/auth-context";
import {
  listGuardianChildren,
  requireChildTrackingPermission,
  requireChildTransportEligibility,
  requireGuardianContext,
  requireGuardianshipLink,
} from "../src/modules/guardian/guardian.service";
import { signAccessToken } from "../src/security/tokens";

const runId = randomUUID().slice(0, 8);
const fid = (name: string): string => `${runId}-${name}`;
const emailOf = (name: string): string => `${name}-${runId}@viafast.test`;

let app: FastifyInstance;
let ipSeq = 0;
const uniqueIp = (): string => `10.3.0.${++ipSeq}`;

const allUserIds: string[] = [];
const allStudentIds: string[] = [];
const allGuardianIds: string[] = [];

let studentAId: string; // ACTIVE, linked to guardian1 (canTrack=true) and guardian3 (default)
let studentBId: string; // SUSPENDED, linked to guardian1 (canTrack=false)
let studentCId: string; // ACTIVE, linked to nobody in this suite

let guardian1UserId: string;
let guardian1ProfileId: string;
let guardian1Token: string;
let guardian2UserId: string; // linked to no child
let guardian2Token: string;
let guardian3UserId: string; // second guardian of A; link created WITHOUT canTrack
let guardian3ProfileId: string;
let guardian3Token: string;
let suspendedGuardianToken: string; // PARENT account, status SUSPENDED, linked to A
let orphanParentToken: string; // PARENT account, no GuardianProfile
let studentAToken: string; // STUDENT role — must be refused on Parent routes
let adminToken: string; // ADMIN role — NO implicit bypass on Parent routes

let guardian1User: AuthenticatedUser;
let linkAId: string;
let linkBId: string;
let guardian3LinkAId: string;

async function makeUser(name: string, role: UserRole, status: UserStatus = UserStatus.ACTIVE): Promise<string> {
  const user = await app.prisma.user.create({
    data: { id: fid(`usr-${name}`), email: emailOf(name), primaryRole: role, status },
    select: { id: true },
  });
  allUserIds.push(user.id);
  return user.id;
}

async function makeStudent(name: string, fullName: string, enrollmentStatus: EnrollmentStatus, userId?: string): Promise<string> {
  const profile = await app.prisma.studentProfile.create({
    data: {
      id: fid(`sp-${name}`), userId, studentNumber: `S-${name}-${runId}`, fullName,
      department: "Computer Science", semester: "Fall 2026", enrollmentStatus,
    },
    select: { id: true },
  });
  allStudentIds.push(profile.id);
  return profile.id;
}

async function makeGuardian(name: string, userId: string): Promise<string> {
  const profile = await app.prisma.guardianProfile.create({
    data: { id: fid(`gp-${name}`), userId, fullName: `Guardian ${name}` },
    select: { id: true },
  });
  allGuardianIds.push(profile.id);
  return profile.id;
}

beforeAll(async () => {
  app = await buildApp({ logger: false });
  await app.ready();

  const studentAUserId = await makeUser("student-a", UserRole.STUDENT);
  studentAId = await makeStudent("a", "Ayesha Guardian-Test", EnrollmentStatus.ACTIVE, studentAUserId);
  studentBId = await makeStudent("b", "Bilal Guardian-Test", EnrollmentStatus.SUSPENDED);
  studentCId = await makeStudent("c", "Cyrus Guardian-Test", EnrollmentStatus.ACTIVE);
  studentAToken = (await signAccessToken(studentAUserId)).token;

  guardian1UserId = await makeUser("guardian-1", UserRole.PARENT);
  guardian1ProfileId = await makeGuardian("1", guardian1UserId);
  guardian1Token = (await signAccessToken(guardian1UserId)).token;
  guardian1User = { id: guardian1UserId, email: emailOf("guardian-1"), primaryRole: UserRole.PARENT, status: UserStatus.ACTIVE };

  guardian2UserId = await makeUser("guardian-2", UserRole.PARENT);
  await makeGuardian("2", guardian2UserId);
  guardian2Token = (await signAccessToken(guardian2UserId)).token;

  guardian3UserId = await makeUser("guardian-3", UserRole.PARENT);
  guardian3ProfileId = await makeGuardian("3", guardian3UserId);
  guardian3Token = (await signAccessToken(guardian3UserId)).token;

  const suspendedUserId = await makeUser("guardian-suspended", UserRole.PARENT, UserStatus.SUSPENDED);
  const suspendedProfileId = await makeGuardian("suspended", suspendedUserId);
  suspendedGuardianToken = (await signAccessToken(suspendedUserId)).token;

  const orphanUserId = await makeUser("orphan-parent", UserRole.PARENT);
  orphanParentToken = (await signAccessToken(orphanUserId)).token;

  const adminUserId = await makeUser("admin", UserRole.ADMIN);
  adminToken = (await signAccessToken(adminUserId)).token;

  linkAId = (
    await app.prisma.studentGuardian.create({
      data: { id: fid("sg-1a"), studentId: studentAId, guardianId: guardian1ProfileId, relationship: "Mother", isPrimary: true, canTrack: true },
      select: { id: true },
    })
  ).id;
  linkBId = (
    await app.prisma.studentGuardian.create({
      data: { id: fid("sg-1b"), studentId: studentBId, guardianId: guardian1ProfileId, relationship: "Father", isPrimary: false, canTrack: false },
      select: { id: true },
    })
  ).id;
  // Deliberately OMIT canTrack: the migrated column default must be false.
  guardian3LinkAId = (
    await app.prisma.studentGuardian.create({
      data: { id: fid("sg-3a"), studentId: studentAId, guardianId: guardian3ProfileId, relationship: "Guardian", isPrimary: false },
      select: { id: true },
    })
  ).id;
  await app.prisma.studentGuardian.create({
    data: { id: fid("sg-sa"), studentId: studentAId, guardianId: suspendedProfileId, canTrack: true },
  });
}, 180_000);

afterAll(async () => {
  try {
    await app.prisma.studentGuardian.deleteMany({ where: { id: { startsWith: `${runId}-` } } });
    await app.prisma.guardianProfile.deleteMany({ where: { id: { in: allGuardianIds } } });
    await app.prisma.studentProfile.deleteMany({ where: { id: { in: allStudentIds } } });
    await app.prisma.refreshToken.deleteMany({ where: { userId: { in: allUserIds } } });
    await app.prisma.user.deleteMany({ where: { id: { in: allUserIds } } });
  } finally {
    await app.close();
  }
}, 180_000);

async function get(url: string, token?: string) {
  return app.inject({
    method: "GET",
    url,
    remoteAddress: uniqueIp(),
    ...(token ? { headers: { authorization: `Bearer ${token}` } } : {}),
  });
}

type ChildItem = {
  studentId: string;
  fullName: string;
  relationship: string | null;
  isPrimary: boolean;
  canTrack: boolean;
  enrollmentStatus: string;
};

describe("guardian authorization foundation", () => {
  it("1. returns only linked children with enrollment status and the exact contract item shape", async () => {
    const res = await get("/api/v1/me/children", guardian1Token);
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.data).toHaveLength(2);
    const byId = new Map<string, ChildItem>(body.data.map((c: ChildItem) => [c.studentId, c]));
    expect([...byId.keys()].sort()).toEqual([studentAId, studentBId].sort());
    expect(Object.keys(body.data[0]).sort()).toEqual([
      "canTrack", "enrollmentStatus", "fullName", "isPrimary", "relationship", "studentId",
    ]);
    expect(byId.get(studentAId)).toEqual({
      studentId: studentAId, fullName: "Ayesha Guardian-Test", relationship: "Mother",
      isPrimary: true, canTrack: true, enrollmentStatus: "ACTIVE",
    });
    // Non-ACTIVE children stay listed WITH their status (policy 3).
    expect(byId.get(studentBId)).toEqual({
      studentId: studentBId, fullName: "Bilal Guardian-Test", relationship: "Father",
      isPrimary: false, canTrack: false, enrollmentStatus: "SUSPENDED",
    });
  });

  it("2. applies the migrated default: a link created without canTrack gets false", async () => {
    const row = await app.prisma.studentGuardian.findUnique({ where: { id: guardian3LinkAId }, select: { canTrack: true } });
    expect(row!.canTrack).toBe(false);
    const res = await get("/api/v1/me/children", guardian3Token);
    expect(res.statusCode).toBe(200);
    expect(res.json().data).toEqual([
      { studentId: studentAId, fullName: "Ayesha Guardian-Test", relationship: "Guardian", isPrimary: false, canTrack: false, enrollmentStatus: "ACTIVE" },
    ]);
  });

  it("3. returns an empty list for a guardian with no links", async () => {
    const res = await get("/api/v1/me/children", guardian2Token);
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ data: [] });
  });

  it("4. isolates children across guardians and supports multiple guardians per child", async () => {
    const g1 = (await get("/api/v1/me/children", guardian1Token)).json();
    const g3 = (await get("/api/v1/me/children", guardian3Token)).json();
    // guardian1 has A and B but never C (unlinked).
    expect(g1.data.map((c: ChildItem) => c.studentId)).not.toContain(studentCId);
    // guardian3 shares A with guardian1 but sees none of guardian1's other children.
    expect(g3.data.map((c: ChildItem) => c.studentId)).toEqual([studentAId]);
    expect(g1.data.map((c: ChildItem) => c.studentId)).toContain(studentAId);
  });

  it("5. resolves the guardian context only from the authenticated user's own profile", async () => {
    const context = await requireGuardianContext(app.prisma, guardian1User);
    expect(context.guardianProfileId).toBe(guardian1ProfileId);
    const orphanUser: AuthenticatedUser = { id: fid("usr-orphan-parent"), email: emailOf("orphan-parent"), primaryRole: UserRole.PARENT, status: UserStatus.ACTIVE };
    await expect(requireGuardianContext(app.prisma, orphanUser)).rejects.toMatchObject({ statusCode: 403, code: "FORBIDDEN" });
  });

  it("6. separates guardianship from canTrack: a canTrack=false link still grants guardianship", async () => {
    const linkB = await requireGuardianshipLink(app.prisma, guardian1ProfileId, studentBId);
    expect(linkB.id).toBe(linkBId);
    expect(linkB.canTrack).toBe(false);
    // Tracking permission is a SEPARATE check and denies on canTrack=false.
    expect(() => requireChildTrackingPermission(linkB)).toThrowError(
      expect.objectContaining({ statusCode: 403, code: "FORBIDDEN" }),
    );
    const linkA = await requireGuardianshipLink(app.prisma, guardian1ProfileId, studentAId);
    expect(() => requireChildTrackingPermission(linkA)).not.toThrow();
  });

  it("7. masks unlinked and nonexistent children with 404, never 403", async () => {
    await expect(requireGuardianshipLink(app.prisma, guardian1ProfileId, studentCId)).rejects.toMatchObject({ statusCode: 404, code: "NOT_FOUND" });
    await expect(requireGuardianshipLink(app.prisma, guardian1ProfileId, fid("sp-does-not-exist"))).rejects.toMatchObject({ statusCode: 404, code: "NOT_FOUND" });
  });

  it("8. blocks transport for non-ACTIVE children using the shared ACTIVE-only allowlist", async () => {
    await expect(requireChildTransportEligibility(app.prisma, studentAId)).resolves.toEqual({ enrollmentStatus: "ACTIVE" });
    await expect(requireChildTransportEligibility(app.prisma, studentBId)).rejects.toMatchObject({ statusCode: 403, code: "FORBIDDEN" });
    // The 403 message must not name the enrollment status.
    await expect(requireChildTransportEligibility(app.prisma, studentBId)).rejects.not.toThrowError(/SUSPENDED/);
  });

  it("9. refuses a suspended guardian account at the authentication layer", async () => {
    const res = await get("/api/v1/me/children", suspendedGuardianToken);
    expect(res.statusCode).toBe(401);
  });

  it("10. enforces the PARENT role gate with no admin bypass and no unauthenticated access", async () => {
    expect((await get("/api/v1/me/children", studentAToken)).statusCode).toBe(403);
    expect((await get("/api/v1/me/children", adminToken)).statusCode).toBe(403);
    expect((await get("/api/v1/me/children")).statusCode).toBe(401);
    const orphan = await get("/api/v1/me/children", orphanParentToken);
    expect(orphan.statusCode).toBe(403);
  });

  it("11. exposes no identity or contact material beyond the contract item", async () => {
    const res = await get("/api/v1/me/children", guardian1Token);
    expect(res.statusCode).toBe(200);
    for (const forbidden of ["userId", "phoneE164", "studentNumber", "guardianId", "passwordHash", "email"]) {
      expect(res.body).not.toContain(forbidden);
    }
    expect(res.body).not.toContain(guardian3UserId);
    expect(res.body).not.toContain(studentCId);
  });

  // Runs LAST: revocation mutates shared fixtures.
  it("12. revokes access immediately when the link is hard-deleted", async () => {
    const before = (await get("/api/v1/me/children", guardian3Token)).json();
    expect(before.data.map((c: ChildItem) => c.studentId)).toEqual([studentAId]);

    await app.prisma.studentGuardian.delete({ where: { id: guardian3LinkAId } });

    const after = (await get("/api/v1/me/children", guardian3Token)).json();
    expect(after.data).toEqual([]);
    await expect(requireGuardianshipLink(app.prisma, guardian3ProfileId, studentAId)).rejects.toMatchObject({ statusCode: 404 });
    // The other guardian's link to the same child is unaffected.
    const g1 = (await get("/api/v1/me/children", guardian1Token)).json();
    expect(g1.data.map((c: ChildItem) => c.studentId)).toContain(studentAId);
    // listGuardianChildren is scoped to the caller's profile, never a client id.
    expect(await listGuardianChildren(app.prisma, guardian3ProfileId)).toEqual([]);
  });
});