// ─────────────────────────────────────────────────────────────────────────────
// Guardian self-service endpoints (api-contract §5). PARENT-only; identity is
// resolved server-side from the authenticated user's `GuardianProfile.userId`.
// There is deliberately NO ADMIN bypass here — admin access to child data goes
// through separate `/admin/*` endpoints (deferred), never through Parent routes.
//
// Child-scoped ride/history/fees/notifications endpoints are NOT implemented in
// this phase; when added they must compose `requireGuardianshipLink` (404) +
// `requireChildTransportEligibility` (403) + `requireChildTrackingPermission`
// (tracking only) from guardian.service.ts.
// ─────────────────────────────────────────────────────────────────────────────
import type { FastifyInstance } from "fastify";
import { UserRole } from "../../../generated/prisma/client";
import { authenticate, requireRole } from "../../security/guards";
import { listGuardianChildren, requireGuardianContext } from "./guardian.service";

const GUARDIAN_GUARDS = [authenticate, requireRole(UserRole.PARENT)];

export async function guardianRoutes(app: FastifyInstance): Promise<void> {
  app.get("/me/children", { preHandler: GUARDIAN_GUARDS }, async (request, reply) => {
    const context = await requireGuardianContext(app.prisma, request.user!);
    const data = await listGuardianChildren(app.prisma, context.guardianProfileId);
    return reply.code(200).send({ data });
  });
}