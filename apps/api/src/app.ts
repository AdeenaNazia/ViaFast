// ─────────────────────────────────────────────────────────────────────────────
// Application factory (Phase 4, Section 2). Builds and returns a fully-configured
// Fastify instance WITHOUT listening, so tests can drive it via `app.inject()`
// (no real sockets) and `server.ts` can bind it to a port. Cross-cutting concerns
// are registered once, in order: prisma → request-id → security (helmet/cors/rate
// limit) → centralized error handling → routes. Auth/me/student live under
// `/api/v1` (api-contract §1.1); `/health` is an unversioned infra probe at the root.
// ─────────────────────────────────────────────────────────────────────────────
import { randomUUID } from "node:crypto";
import Fastify, { type FastifyInstance, type FastifyServerOptions } from "fastify";
import { env } from "./config/env";
import { healthRoutes } from "./modules/health/health.routes";
import { authRoutes } from "./modules/auth/auth.routes";
import { meRoutes } from "./modules/users/me.routes";
import { studentRoutes } from "./modules/student/student.routes";
import { guardianRoutes } from "./modules/guardian/guardian.routes";
import { registerErrorHandling } from "./plugins/error-handler";
import { prismaPlugin } from "./plugins/prisma";
import { requestContextPlugin } from "./plugins/request-context";
import { securityPlugin } from "./plugins/security";

const API_PREFIX = "/api/v1";
const BODY_LIMIT_BYTES = 1_048_576; // 1 MiB — bounds JSON parse / Argon2 input size.

export interface BuildAppOptions {
  /** Override the logger (tests pass `false` to stay silent). Defaults to env.LOG_LEVEL. */
  logger?: FastifyServerOptions["logger"];
  /**
   * Override the proxy trust boundary. Tests pass an explicit allowlist to exercise
   * trusted-proxy resolution without mutating process.env. Defaults to env.TRUST_PROXY,
   * which is `false` (direct connections) unless exact proxy addresses are configured.
   */
  trustProxy?: FastifyServerOptions["trustProxy"];
}

export async function buildApp(options: BuildAppOptions = {}): Promise<FastifyInstance> {
  const app = Fastify({
    // Fresh, server-generated correlation id per request; client ids are ignored
    // (see request-context plugin) to avoid log injection.
    genReqId: () => `req_${randomUUID()}`,
    bodyLimit: BODY_LIMIT_BYTES,
    // Forwarded headers are ignored unless exact proxy addresses are configured.
    // This is what makes the per-IP rate-limit identity unspoofable: with `false`,
    // `req.ip` is the socket peer; with an allowlist, it is the right-most address
    // that is NOT a trusted proxy. Never `true` (env.ts refuses it).
    trustProxy: options.trustProxy ?? env.trustProxy,
    logger: options.logger ?? { level: env.logLevel },
  });

  await app.register(prismaPlugin);
  await app.register(requestContextPlugin);
  await app.register(securityPlugin);
  registerErrorHandling(app);

  await app.register(healthRoutes);
  await app.register(authRoutes, { prefix: API_PREFIX });
  await app.register(meRoutes, { prefix: API_PREFIX });
  await app.register(studentRoutes, { prefix: API_PREFIX });
  await app.register(guardianRoutes, { prefix: API_PREFIX });

  return app;
}
