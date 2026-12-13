// ─────────────────────────────────────────────────────────────────────────────
// Typed environment configuration + startup validation (Phase 4, Section 3).
//
// Guarantees:
//   • Every required variable is present and well-formed BEFORE the app starts.
//   • Production refuses to boot on missing/weak secrets or an empty CORS allowlist.
//   • A wildcard origin is refused in EVERY environment, not just production:
//     @fastify/cors collapses an allowlist array containing "*" into the literal
//     string "*", which it then returns for ANY request origin. Allowing "*" in
//     dev would therefore be a silently fully-permissive policy, not a dev shortcut.
//   • Every configured origin is validated as an exact `scheme://host[:port]`.
//     @fastify/cors matches allowlist entries byte-for-byte, so a typo (missing
//     scheme, trailing slash, a path, a glob) would silently never match and look
//     like "CORS is broken" rather than "CORS is misconfigured".
//   • Proxy trust is an explicit address allowlist, never a global boolean.
//     `TRUST_PROXY=true` is REFUSED: Fastify maps it to "trust every peer", which
//     makes `req.ip` the left-most X-Forwarded-For entry — i.e. fully client-chosen,
//     so any caller could mint a fresh rate-limit identity per request. Hop counts
//     are refused for the same reason (they cannot verify the immediate peer).
//     Only exact IPs, CIDR ranges and proxy-addr's named ranges are accepted, and
//     `req.ip` then resolves to the right-most UNTRUSTED address, which a client
//     cannot forge past a trusted proxy.
//   • ACCESS_TOKEN_SECRET must be >= 32 characters (256 bits, the HS256 minimum) in
//     EVERY environment. Production additionally refuses placeholders and never
//     falls back to a generated key; dev/test fall back to an EPHEMERAL random key
//     (warned, never printed) so tokens simply do not survive a restart rather than
//     using a known constant.
//   • NODE_ENV=test HARD-REQUIRES a database whose name contains "test", so the
//     suite can never run against viafast_dev (Section 11).
//   • Nothing here is exposed through API responses or logs (Section 3/9). Error
//     messages may name an ORIGIN (not a secret) but never the signing key.
// ─────────────────────────────────────────────────────────────────────────────
import "dotenv/config";
import { randomBytes } from "node:crypto";
import { isIP } from "node:net";
import { z } from "zod";

const DURATION_RE = /^(\d+)([smhd])$/;
const UNIT_SECONDS = { s: 1, m: 60, h: 3600, d: 86400 } as const;

/** HS256 needs >= 256 bits of key material; shorter keys fail at signing time. */
export const MIN_ACCESS_TOKEN_SECRET_LENGTH = 32;

const KNOWN_WEAK_SECRETS = new Set([
  "changeme",
  "change_me",
  "secret",
  "dev",
  "development",
  "password",
  "viafast",
  "viafast_dev_only",
  "access_token_secret",
  // The deterministic key vitest.config.ts injects. It is public (committed), so it
  // must never be accepted as a production signing key.
  "test-only-access-secret-not-for-production-000000",
]);

/**
 * Loopback origins used ONLY when `NODE_ENV=development` and `CORS_ALLOWED_ORIGINS`
 * is unset. The React app's dev script is `vite --port=3000`; 5173 is Vite's own
 * default. Both hostname spellings are listed because a browser treats
 * `localhost` and `127.0.0.1` as DIFFERENT origins.
 *
 * This is a narrow, explicit, non-wildcard allowlist — not a permissive fallback.
 * Setting `CORS_ALLOWED_ORIGINS=""` explicitly disables CORS even in development,
 * and production never uses this default (it requires a configured list).
 */
export const DEV_CORS_ORIGINS: readonly string[] = Object.freeze([
  "http://localhost:3000",
  "http://127.0.0.1:3000",
  "http://localhost:5173",
  "http://127.0.0.1:5173",
]);

const ALLOWED_ORIGIN_PROTOCOLS = new Set(["http:", "https:"]);

/**
 * Parse and validate a comma-separated origin allowlist. Pure and exported so the
 * rules are testable without booting an app. Throws on the first malformed entry,
 * naming the offending ORIGIN (never a secret).
 */
export function parseCorsOrigins(raw: string): string[] {
  return raw
    .split(",")
    .map((entry) => entry.trim())
    .filter(Boolean)
    .map((entry) => {
      if (entry.includes("*")) {
        throw new Error(
          `CORS_ALLOWED_ORIGINS must not contain a wildcard (got "${entry}"). List exact ` +
            "origins: @fastify/cors turns an allowlist containing '*' into a literal '*' " +
            "that it returns for every request origin.",
        );
      }
      let url: URL;
      try {
        url = new URL(entry);
      } catch {
        throw new Error(
          `CORS_ALLOWED_ORIGINS entry "${entry}" is not a valid absolute URL (expected scheme://host[:port]).`,
        );
      }
      if (!ALLOWED_ORIGIN_PROTOCOLS.has(url.protocol)) {
        throw new Error(
          `CORS_ALLOWED_ORIGINS entry "${entry}" must use http:// or https:// (got "${url.protocol}").`,
        );
      }
      if (url.username !== "" || url.password !== "") {
        throw new Error(`CORS_ALLOWED_ORIGINS entry "${entry}" must not embed credentials.`);
      }
      if (url.pathname !== "/" || url.search !== "" || url.hash !== "") {
        throw new Error(
          `CORS_ALLOWED_ORIGINS entry "${entry}" must be scheme://host[:port] with no path, query or fragment.`,
        );
      }
      if (entry.endsWith("/") || /\s/.test(entry)) {
        throw new Error(
          `CORS_ALLOWED_ORIGINS entry "${entry}" must not contain whitespace or a trailing slash; ` +
            "a browser's Origin header never has either, so the entry could never match.",
        );
      }
      // Keep the EXACT configured string: @fastify/cors compares it byte-for-byte
      // with the request's Origin header, and URL normalization would add a slash.
      return entry;
    });
}

/**
 * Named ranges `@fastify/proxy-addr` expands into CIDR lists. It matches them
 * case-SENSITIVELY (`Object.hasOwn(IP_RANGES, val)`), so accepted input is normalised
 * to these exact spellings — otherwise `Loopback` would silently never expand.
 *   loopback    127.0.0.1/8, ::1/128        (a proxy on the same host)
 *   linklocal   169.254.0.0/16, fe80::/10
 *   uniquelocal 10/8, 172.16/12, 192.168/16, fc00::/7
 */
const TRUSTED_PROXY_RANGE_NAMES = new Set(["loopback", "linklocal", "uniquelocal"]);

/**
 * Parse `TRUST_PROXY` into the exact set of proxy addresses to trust. Pure and
 * exported so the boundary is testable without booting an app.
 *
 * Returns `[]` for "no proxy" (the secure direct-connection default). Throws on
 * `true`, on a hop count, and on any entry that is not an exact IP, a CIDR range with
 * a usable prefix, or a known named range. `/0` is refused because it would trust
 * every address — `@fastify/proxy-addr` rejects it too, but failing here gives a
 * clear startup message instead of a TypeError from inside the dependency.
 */
export function parseTrustedProxies(raw: string): string[] {
  const value = raw.trim();
  if (value === "" || value.toLowerCase() === "false") return [];

  if (value.toLowerCase() === "true") {
    throw new Error(
      "TRUST_PROXY=true is refused: it trusts every peer, so any client could send " +
        "X-Forwarded-For and choose a fresh rate-limit identity per request. List the " +
        'exact proxy addresses instead, e.g. TRUST_PROXY="127.0.0.1" or TRUST_PROXY="10.0.0.0/8".',
    );
  }
  if (/^\d+$/.test(value)) {
    throw new Error(
      `TRUST_PROXY="${value}" is a hop count, which is refused: it cannot verify the ` +
        "immediate peer, so a directly-connected client could supply enough hops to " +
        "spoof its address. List exact proxy addresses instead.",
    );
  }

  return value
    .split(",")
    .map((entry) => entry.trim())
    .filter(Boolean)
    .map((entry) => {
      const named = entry.toLowerCase();
      if (TRUSTED_PROXY_RANGE_NAMES.has(named)) return named;

      const slash = entry.lastIndexOf("/");
      const address = slash === -1 ? entry : entry.slice(0, slash);
      const family = isIP(address);
      if (family === 0) {
        throw new Error(
          `TRUST_PROXY entry "${entry}" is not an IP address, a CIDR range, or one of ` +
            "loopback|linklocal|uniquelocal. Hostnames and wildcards are not accepted: " +
            "the trust boundary must be a fixed, auditable set of addresses.",
        );
      }
      if (slash === -1) return entry; // exact host address

      const prefix = entry.slice(slash + 1);
      // Digits only: this also rejects netmask notation (10.0.0.0/255.0.0.0), which
      // proxy-addr accepts but which is easy to misread as a prefix length.
      if (!/^\d+$/.test(prefix)) {
        throw new Error(
          `TRUST_PROXY entry "${entry}" must use a numeric CIDR prefix (e.g. 10.0.0.0/8).`,
        );
      }
      const bits = Number(prefix);
      const max = family === 6 ? 128 : 32;
      if (bits < 1 || bits > max) {
        throw new Error(
          `TRUST_PROXY entry "${entry}" has an unusable prefix /${prefix}; it must be ` +
            `1..${max}. /0 would trust every address and is refused.`,
        );
      }
      return entry;
    });
}

export function parseDurationSeconds(value: string, field: string): number {
  const match = DURATION_RE.exec(value.trim());
  if (!match) {
    throw new Error(`${field} must be a duration like "900s", "15m", "12h" or "30d" (received "${value}")`);
  }
  const amount = Number.parseInt(match[1] as string, 10);
  const unit = match[2] as keyof typeof UNIT_SECONDS;
  const seconds = amount * UNIT_SECONDS[unit];
  if (!Number.isFinite(seconds) || seconds <= 0) {
    throw new Error(`${field} must be a positive, non-zero duration`);
  }
  return seconds;
}

function databaseNameOf(url: string): string {
  try {
    return new URL(url).pathname.replace(/^\//, "");
  } catch {
    return "";
  }
}

const Duration = z
  .string()
  .refine((v) => DURATION_RE.test(v.trim()), {
    message: 'must be a duration <number><unit> where unit is one of s|m|h|d (e.g. "15m")',
  });

const RawEnv = z.object({
  NODE_ENV: z.enum(["development", "test", "production"]).default("development"),
  HOST: z.string().min(1).default("127.0.0.1"),
  PORT: z.coerce.number().int().min(0).max(65535).default(8080),
  LOG_LEVEL: z
    .enum(["fatal", "error", "warn", "info", "debug", "trace", "silent"])
    .default("info"),
  DATABASE_URL: z
    .string()
    .refine((v) => v.startsWith("postgresql://") || v.startsWith("postgres://"), {
      message: "must be a postgresql:// connection string",
    }),
  ACCESS_TOKEN_SECRET: z.string().optional(),
  ACCESS_TOKEN_TTL: Duration.default("15m"),
  REFRESH_TOKEN_TTL: Duration.default("30d"),
  TOKEN_ISSUER: z.string().min(1).default("viafast-api"),
  TOKEN_AUDIENCE: z.string().min(1).default("viafast-clients"),
  // `undefined` (unset) and `""` (explicitly disabled) are deliberately distinct:
  // unset in development falls back to DEV_CORS_ORIGINS, an explicit empty string
  // turns CORS off everywhere.
  CORS_ALLOWED_ORIGINS: z.string().optional(),
  // "false" (default) = direct connections, forwarded headers ignored. Otherwise a
  // comma-separated allowlist of exact proxy IPs / CIDR ranges / named ranges.
  // "true" and hop counts are refused by parseTrustedProxies, not by Zod, so the
  // startup error can explain WHY they are unsafe.
  TRUST_PROXY: z.string().default("false"),
  // Stricter limiter for the credential-handling routes (login/refresh). Lower it
  // in tests to exercise 429 deterministically.
  AUTH_RATE_LIMIT_MAX: z.coerce.number().int().min(1).max(100000).default(10),
  AUTH_RATE_LIMIT_WINDOW: Duration.default("5m"),
});

export interface Env {
  readonly nodeEnv: "development" | "test" | "production";
  readonly isProduction: boolean;
  readonly isTest: boolean;
  readonly isDevelopment: boolean;
  readonly host: string;
  readonly port: number;
  readonly logLevel: string;
  readonly databaseUrl: string;
  readonly databaseName: string;
  /** HS256 signing key material. Never log or return this. */
  readonly accessTokenSecret: string;
  /** The SAME key as `accessTokenSecret`, encoded once; sign and verify both use it. */
  readonly accessTokenSecretBytes: Uint8Array;
  readonly accessTokenTtlSeconds: number;
  readonly refreshTokenTtlSeconds: number;
  readonly tokenIssuer: string;
  readonly tokenAudience: string;
  /** Validated exact origins. Empty means CORS is disabled (never a wildcard). */
  readonly corsOrigins: readonly string[];
  /**
   * Fastify `trustProxy`. `false` = direct connections only: `req.ip` is the socket
   * peer and X-Forwarded-* is ignored. A non-empty array = trust exactly these proxy
   * addresses; `req.ip` becomes the right-most UNTRUSTED address in X-Forwarded-For,
   * so a client cannot forge its rate-limit identity past a trusted proxy.
   * Never `true` — that would trust every peer.
   */
  readonly trustProxy: false | string[];
  readonly authRateLimitMax: number;
  readonly authRateLimitWindowMs: number;
  /** True when a random dev/test secret was generated because none was configured. */
  readonly ephemeralAccessTokenSecret: boolean;
}

function describeIssues(error: z.ZodError): string {
  return error.issues
    .map((issue) => `  - ${issue.path.join(".") || "(root)"}: ${issue.message}`)
    .join("\n");
}

export function loadEnv(raw: NodeJS.ProcessEnv = process.env): Env {
  const parsed = RawEnv.safeParse(raw);
  if (!parsed.success) {
    throw new Error(`Invalid environment configuration:\n${describeIssues(parsed.error)}`);
  }
  const v = parsed.data;
  const isProduction = v.NODE_ENV === "production";
  const isTest = v.NODE_ENV === "test";

  const databaseName = databaseNameOf(v.DATABASE_URL);

  // Section 11 safety net: the test suite must never touch a non-test database.
  if (isTest && !/test/i.test(databaseName)) {
    throw new Error(
      `NODE_ENV=test requires a dedicated test database whose name contains "test" ` +
        `(got "${databaseName || "<unknown>"}"). Refusing to start.`,
    );
  }

  // Unset in development => the documented loopback allowlist, so the React dev
  // server can call the API out of the box. Unset in test => disabled (the suite
  // drives the app with `inject()` and sets its own allowlist when it needs one).
  // Unset in production => hard error below. An explicit "" always means disabled.
  const originList =
    v.CORS_ALLOWED_ORIGINS === undefined && v.NODE_ENV === "development"
      ? DEV_CORS_ORIGINS.join(",")
      : (v.CORS_ALLOWED_ORIGINS ?? "");
  const origins = parseCorsOrigins(originList);
  if (isProduction && origins.length === 0) {
    throw new Error(
      "CORS_ALLOWED_ORIGINS must list at least one explicit origin in production.",
    );
  }

  // Proxy trust boundary. Validated before anything can serve a request, so an
  // unsafe or malformed value aborts startup rather than silently weakening the
  // per-IP rate limiter.
  const trustedProxies = parseTrustedProxies(v.TRUST_PROXY);

  const accessTokenTtlSeconds = parseDurationSeconds(v.ACCESS_TOKEN_TTL, "ACCESS_TOKEN_TTL");
  const refreshTokenTtlSeconds = parseDurationSeconds(v.REFRESH_TOKEN_TTL, "REFRESH_TOKEN_TTL");
  if (accessTokenTtlSeconds < 60 || accessTokenTtlSeconds > 3600) {
    throw new Error("ACCESS_TOKEN_TTL must be between 60s and 1h (3600s).");
  }
  if (refreshTokenTtlSeconds <= accessTokenTtlSeconds) {
    throw new Error("REFRESH_TOKEN_TTL must be strictly greater than ACCESS_TOKEN_TTL.");
  }
  if (refreshTokenTtlSeconds > 90 * 86400) {
    throw new Error("REFRESH_TOKEN_TTL must be at most 90d.");
  }

  // Trim so a stray newline/space in `.env` cannot silently change the key material.
  const configuredSecret = v.ACCESS_TOKEN_SECRET;
  let accessTokenSecret = (configuredSecret ?? "").trim();
  let ephemeralAccessTokenSecret = false;

  if (configuredSecret !== undefined && accessTokenSecret === "") {
    // Explicitly set but blank is a configuration mistake, not "unset": refusing is
    // clearer than silently substituting a generated key the operator never asked for.
    throw new Error(
      "ACCESS_TOKEN_SECRET is set but empty. Provide a random string of at least " +
        `${MIN_ACCESS_TOKEN_SECRET_LENGTH} characters, or remove the variable entirely ` +
        "to use the ephemeral development fallback.",
    );
  }

  if (accessTokenSecret === "") {
    if (isProduction) {
      throw new Error(
        "ACCESS_TOKEN_SECRET is required in production and must be a cryptographically " +
          `random string of at least ${MIN_ACCESS_TOKEN_SECRET_LENGTH} characters. ` +
          "Production never falls back to a generated key. Refusing to start.",
      );
    }
    accessTokenSecret = randomBytes(32).toString("base64url");
    ephemeralAccessTokenSecret = true;
    // Deliberately does NOT print the secret value.
    console.warn(
      "[env] ACCESS_TOKEN_SECRET not set — generated an EPHEMERAL random secret for " +
        `${v.NODE_ENV}. Issued tokens will NOT survive a restart. Set a stable secret in .env.`,
    );
  } else {
    // Enforced in EVERY environment: a shorter key cannot sign HS256 at all, and
    // failing here gives a clear startup error instead of an opaque runtime one.
    if (accessTokenSecret.length < MIN_ACCESS_TOKEN_SECRET_LENGTH) {
      throw new Error(
        `ACCESS_TOKEN_SECRET must be at least ${MIN_ACCESS_TOKEN_SECRET_LENGTH} characters ` +
          `(256 bits) for HS256; the configured value has ${accessTokenSecret.length}. ` +
          'Generate one with: node -e "console.log(require(\'crypto\').randomBytes(48).toString(\'base64url\'))"',
      );
    }
    if (isProduction && KNOWN_WEAK_SECRETS.has(accessTokenSecret.toLowerCase())) {
      throw new Error(
        "ACCESS_TOKEN_SECRET is a known placeholder or public test value and must not be " +
          "used in production. Generate a fresh random key.",
      );
    }
  }

  const authRateLimitWindowSeconds = parseDurationSeconds(
    v.AUTH_RATE_LIMIT_WINDOW,
    "AUTH_RATE_LIMIT_WINDOW",
  );

  return Object.freeze({
    nodeEnv: v.NODE_ENV,
    isProduction,
    isTest,
    isDevelopment: v.NODE_ENV === "development",
    host: v.HOST,
    port: v.PORT,
    logLevel: v.LOG_LEVEL,
    databaseUrl: v.DATABASE_URL,
    databaseName,
    accessTokenSecret,
    accessTokenSecretBytes: new TextEncoder().encode(accessTokenSecret),
    accessTokenTtlSeconds,
    refreshTokenTtlSeconds,
    tokenIssuer: v.TOKEN_ISSUER,
    tokenAudience: v.TOKEN_AUDIENCE,
    corsOrigins: Object.freeze(origins),
    trustProxy: trustedProxies.length > 0 ? trustedProxies : false,
    authRateLimitMax: v.AUTH_RATE_LIMIT_MAX,
    authRateLimitWindowMs: authRateLimitWindowSeconds * 1000,
    ephemeralAccessTokenSecret,
  });
}

/** Process-wide validated configuration. Loading this module validates eagerly. */
export const env: Env = loadEnv();
