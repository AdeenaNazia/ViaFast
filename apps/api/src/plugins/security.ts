// ─────────────────────────────────────────────────────────────────────────────
// HTTP security (Phase 4, Section 10): security headers (helmet), an explicit
// CORS allowlist, and rate limiting. The global limiter is a coarse backstop;
// credential routes apply a stricter per-route limit via `config.rateLimit`.
// In-memory store only — no Redis (ADR scope / single node).
//
// The CORS policy is built by the pure, exported `buildCorsOptions` so it can be
// asserted directly in tests; the allowlist itself is validated in config/env.ts.
// ─────────────────────────────────────────────────────────────────────────────
import cors from "@fastify/cors";
import type { FastifyCorsOptions } from "@fastify/cors";
import helmet from "@fastify/helmet";
import rateLimit from "@fastify/rate-limit";
import type { FastifyInstance, FastifyRequest } from "fastify";
import fp from "fastify-plugin";
import { env } from "../config/env";
import { AppError } from "../errors/app-error";

const GLOBAL_RATE_LIMIT_MAX = 300;
const GLOBAL_RATE_LIMIT_WINDOW_MS = 60_000; // 1 minute

/**
 * Deliberate CORS policy, derived only from the validated allowlist.
 *
 * • An empty allowlist means `origin: false` — CORS disabled, same-origin only.
 *   There is no permissive fallback: `config/env.ts` refuses a wildcard in every
 *   environment, because @fastify/cors turns an allowlist containing "*" into a
 *   literal "*" that it returns for ANY request origin.
 * • A non-empty allowlist is matched byte-for-byte, so only an exactly-listed
 *   origin is reflected. An unlisted origin gets NO Access-Control-Allow-Origin
 *   header at all (the plugin omits it rather than echoing the request).
 * • `credentials: false` is intentional, not an oversight. This API authenticates
 *   with a bearer token in the `Authorization` header and returns the opaque
 *   refresh token in a JSON body — it sets no cookie and uses no HTTP auth or TLS
 *   client certificate. `Access-Control-Allow-Credentials` governs exactly those
 *   three things, none of which this architecture uses, so enabling it would grant
 *   a capability nothing needs. Bearer auth works with it off as long as
 *   `authorization` stays in `allowedHeaders` (it does). Re-enable only if a
 *   cookie-based refresh transport is actually adopted.
 */
export function buildCorsOptions(corsOrigins: readonly string[]): FastifyCorsOptions {
  return {
    origin: corsOrigins.length > 0 ? [...corsOrigins] : false,
    credentials: false,
    methods: ["GET", "POST", "PATCH", "DELETE", "OPTIONS"],
    allowedHeaders: ["authorization", "content-type", "idempotency-key", "if-match"],
    maxAge: 600,
  };
}

export const securityPlugin = fp(
  async (app: FastifyInstance) => {
    await app.register(helmet, { global: true });

    await app.register(cors, buildCorsOptions(env.corsOrigins));

    await app.register(rateLimit, {
      global: true,
      max: GLOBAL_RATE_LIMIT_MAX,
      timeWindow: GLOBAL_RATE_LIMIT_WINDOW_MS,
      // Liveness probes must never be throttled.
      allowList: (req: FastifyRequest) => req.url.split("?")[0] === "/health",
      // @fastify/rate-limit THROWS whatever this returns. Returning an AppError
      // routes it through the centralized handler, producing the standard
      // RATE_LIMITED envelope (§1.4). The plugin already sets the Retry-After
      // header before throwing, so we do not set it again here.
      errorResponseBuilder: (_req: FastifyRequest, context: { after: string }) =>
        AppError.rateLimited(undefined, `Too many requests. Retry after ${context.after}.`),
    });
  },
  { name: "security" },
);
