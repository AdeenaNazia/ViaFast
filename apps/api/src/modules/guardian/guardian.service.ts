// ─────────────────────────────────────────────────────────────────────────────
// Guardian authorization foundation (api-contract §2/§5, ADR-003/ADR-008).
//
// Three SEPARATE server-side checks, composed per resource by future Parent
// endpoints — never collapsed into one boolean:
//   1. GUARDIANSHIP — a `StudentGuardian` link between the caller's own
//      `GuardianProfile` (resolved from the authenticated user id, never from
//      request input) and the child. Missing link ⇒ 404, masking the existence
//      of other families' students (§1.4).
//   2. TRANSPORT ELIGIBILITY — the CHILD's `enrollmentStatus` must pass the same
//      ACTIVE-only allowlist as the Student surface (`isTransportEligible`).
//      Non-ACTIVE children stay listed in `/me/children` with their status, but
//      no active transport information may be disclosed. 403, status unnamed.
//   3. TRACKING PERMISSION — `canTrack` gates live tracking ONLY. A link with
//      `canTrack=false` still grants guardianship reads; it never blocks the
//      children list, fees, or notifications by itself.
//
// ADMIN access to child data belongs to explicit `/admin/*` endpoints (deferred);
// nothing here grants an implicit ADMIN bypass on Parent routes.
// ─────────────────────────────────────────────────────────────────────────────
import type { EnrollmentStatus, PrismaClient } from "../../../generated/prisma/client";
import type { AuthenticatedUser } from "../../common/auth-context";
import { AppError } from "../../errors/app-error";
import { isTransportEligible } from "../student/student.service";

export interface GuardianContext {
  guardianProfileId: string;
}

/**
 * Resolve the caller's OWN guardian profile from the authenticated user id.
 * Mirrors `requireStudentContext`: a PARENT-role account with no GuardianProfile
 * gets 403 because there is nothing to scope a query to. No request input is
 * consulted, so a client-supplied guardian id can never influence authorization.
 */
export async function requireGuardianContext(
  prisma: PrismaClient,
  user: AuthenticatedUser,
): Promise<GuardianContext> {
  const profile = await prisma.guardianProfile.findUnique({
    where: { userId: user.id },
    select: { id: true },
  });
  if (!profile) throw AppError.forbidden("No guardian profile is associated with this account.");
  return { guardianProfileId: profile.id };
}

export interface GuardianshipLink {
  id: string;
  relationship: string | null;
  isPrimary: boolean;
  canTrack: boolean;
}

/**
 * GUARDIANSHIP check: the link must exist between the caller's guardian profile
 * and the child. Denies with 404 (never 403) so the existence of an unlinked
 * student is not disclosed. Revocation is a hard delete of the link row, so this
 * re-read per request is what makes revocation immediate.
 */
export async function requireGuardianshipLink(
  prisma: PrismaClient,
  guardianProfileId: string,
  studentId: string,
): Promise<GuardianshipLink> {
  const link = await prisma.studentGuardian.findFirst({
    where: { studentId, guardianId: guardianProfileId },
    select: { id: true, relationship: true, isPrimary: true, canTrack: true },
  });
  if (!link) throw AppError.notFound("Resource not found.");
  return link;
}

/**
 * TRANSPORT check: re-read the child's CURRENT enrollment status and apply the
 * shared ACTIVE-only allowlist. Ineligible ⇒ 403 without naming the status, the
 * same discipline as the Student surface. Call AFTER the guardianship check so
 * an unlinked child is never distinguished from a nonexistent one.
 */
export async function requireChildTransportEligibility(
  prisma: PrismaClient,
  studentId: string,
): Promise<{ enrollmentStatus: EnrollmentStatus }> {
  const student = await prisma.studentProfile.findUnique({
    where: { id: studentId },
    select: { enrollmentStatus: true },
  });
  if (!student) throw AppError.notFound("Resource not found.");
  if (!isTransportEligible(student.enrollmentStatus)) {
    throw AppError.forbidden("This student is not eligible for active transport information.");
  }
  return { enrollmentStatus: student.enrollmentStatus };
}

/**
 * TRACKING check: `canTrack` authorizes live tracking only. Denied ⇒ 403 (the
 * link exists and is known to the caller; only the tracking permission is off).
 */
export function requireChildTrackingPermission(link: GuardianshipLink): void {
  if (!link.canTrack) {
    throw AppError.forbidden("Live tracking is not enabled for this student.");
  }
}

export interface GuardianChildItem {
  studentId: string;
  fullName: string;
  relationship: string | null;
  isPrimary: boolean;
  canTrack: boolean;
  enrollmentStatus: EnrollmentStatus;
}

/**
 * Only the caller's linked children, with enrollment status so a guardian can
 * see WHY transport access is unavailable for a non-ACTIVE child. Deliberately
 * excludes transport data (route, journey, vehicle) — those belong to the
 * deferred child-scoped ride endpoints behind the transport/tracking checks.
 */
export async function listGuardianChildren(
  prisma: PrismaClient,
  guardianProfileId: string,
): Promise<GuardianChildItem[]> {
  const links = await prisma.studentGuardian.findMany({
    where: { guardianId: guardianProfileId },
    select: {
      relationship: true,
      isPrimary: true,
      canTrack: true,
      createdAt: true,
      id: true,
      student: { select: { id: true, fullName: true, enrollmentStatus: true } },
    },
    orderBy: [{ createdAt: "asc" }, { id: "asc" }],
  });
  return links.map((link) => ({
    studentId: link.student.id,
    fullName: link.student.fullName,
    relationship: link.relationship,
    isPrimary: link.isPrimary,
    canTrack: link.canTrack,
    enrollmentStatus: link.student.enrollmentStatus,
  }));
}