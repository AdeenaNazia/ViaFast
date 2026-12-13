// ─────────────────────────────────────────────────────────────────────────────
// Configuration security tests: the CORS allowlist and the HS256 signing key.
//
// Two layers, deliberately separated:
//   • PURE tests call the exported `loadEnv(raw)` / `parseCorsOrigins` /
//     `buildCorsOptions` with synthetic environment objects. They never read the
//     developer's real `.env`, never use a real secret, and never touch a database
//     or a network service — `loadEnv` only validates, it does not connect.
//   • INTEGRATION tests drive the real app through `app.inject()` against the
//     isolated `viafast_test` database, using the deterministic allowlist that
//     vitest.config.ts injects, to prove the plugin actually reflects only listed
//     origins and that authenticated requests still work with an Origin header.
//
// Every signing key used here is generated per run with `randomBytes`, so no real
// or reusable secret appears in this file. Nothing is committed or printed.
// ─────────────────────────────────────────────────────────────────────────────
import { randomBytes } from "node:crypto";
import type { FastifyInstance } from "fastify";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";
import { UserRole, UserStatus } from "../generated/prisma/client";
import { buildApp } from "../src/app";
import {
  DEV_CORS_ORIGINS,
  MIN_ACCESS_TOKEN_SECRET_LENGTH,
  loadEnv,
  parseCorsOrigins,
} from "../src/config/env";
import { buildCorsOptions } from "../src/plugins/security";
import { signAccessToken } from "../src/security/tokens";

const runId = randomBytes(4).toString("hex");
/** Synthetic key material, generated per run. Never a real or reusable secret. */
const syntheticSecret = (): string => randomBytes(48).toString("base64url");

const TEST_DB_URL = "postgresql://test-user:test-password@localhost:5432/viafast_test";
const DEV_DB_URL = "postgresql://dev-user:dev-password@localhost:5432/viafast_dev";
const PROD_DB_URL = "postgresql://prod-user:prod-password@db.internal:5432/viafast";

const dbUrlFor = (nodeEnv: string): string =>
  nodeEnv === "test" ? TEST_DB_URL : nodeEnv === "production" ? PROD_DB_URL : DEV_DB_URL;

/**
 * A complete, valid raw environment; overrides replace individual variables.
 * Production gets a valid allowlist by default so a test about one guard is not
 * pre-empted by an unrelated one; pass `CORS_ALLOWED_ORIGINS` explicitly to opt out.
 */
function rawEnv(overrides: Record<string, string | undefined> = {}): NodeJS.ProcessEnv {
  const nodeEnv = overrides.NODE_ENV ?? "test";
  return {
    NODE_ENV: nodeEnv,
    DATABASE_URL: dbUrlFor(nodeEnv),
    ACCESS_TOKEN_SECRET: syntheticSecret(),
    ...(nodeEnv === "production" ? { CORS_ALLOWED_ORIGINS: "https://app.example.edu" } : {}),
    ...overrides,
  } as NodeJS.ProcessEnv;
}

/** Assert a refusal AND that the configured secret never appears in the message. */
function expectRefusal(raw: NodeJS.ProcessEnv, pattern: RegExp): string {
  let message = "";
  try {
    loadEnv(raw);
  } catch (error) {
    message = (error as Error).message;
  }
  expect(message, "expected loadEnv to refuse this configuration").toMatch(pattern);
  const secret = raw.ACCESS_TOKEN_SECRET?.trim();
  if (secret) expect(message).not.toContain(secret);
  return message;
}

const ALLOWED_ORIGIN = "http://localhost:5173"; // the allowlist vitest.config.ts injects

describe("CORS allowlist validation (pure, no database)", () => {
  it("accepts a valid explicit allowlist and preserves the exact strings and order", () => {
    expect(parseCorsOrigins("https://app.example.edu, http://localhost:3000")).toEqual([
      "https://app.example.edu",
      "http://localhost:3000",
    ]);
    expect(parseCorsOrigins("http://127.0.0.1:8080")).toEqual(["http://127.0.0.1:8080"]);
    expect(parseCorsOrigins("https://app.example.edu:8443")).toEqual([
      "https://app.example.edu:8443",
    ]);
    // Surrounding whitespace and stray separators are tolerated, not reflected.
    expect(parseCorsOrigins("  https://a.example ,, https://b.example  ")).toEqual([
      "https://a.example",
      "https://b.example",
    ]);
  });

  it("rejects a wildcard in EVERY environment, not just production", () => {
    // @fastify/cors collapses an allowlist containing "*" into the literal string
    // "*", which it returns for any request origin — so a dev wildcard would be a
    // silently fully-permissive policy.
    expect(() => parseCorsOrigins("*")).toThrow(/wildcard/i);
    expect(() => parseCorsOrigins("https://app.example.edu,*")).toThrow(/wildcard/i);
    expect(() => parseCorsOrigins("https://*.example.edu")).toThrow(/wildcard/i);
    for (const nodeEnv of ["development", "test", "production"] as const) {
      expectRefusal(
        rawEnv({ NODE_ENV: nodeEnv, CORS_ALLOWED_ORIGINS: "*" }),
        /wildcard/i,
      );
    }
  });

  it("rejects malformed origins that could never match a browser Origin header", () => {
    const malformed = [
      "localhost:3000", // no scheme
      "http://localhost:3000/", // trailing slash
      "https://app.example.edu/login", // path
      "https://app.example.edu?q=1", // query
      "https://app.example.edu#frag", // fragment
      "https://user:pass@app.example.edu", // embedded credentials
      "ftp://app.example.edu", // wrong scheme
      "http://", // no host
      "null", // sandboxed-iframe origin
      "http://local host:3000", // whitespace inside
      "http://localhost:99999", // port out of range
      "not a url at all",
    ];
    for (const entry of malformed) {
      expect(() => parseCorsOrigins(entry), entry).toThrow(/CORS_ALLOWED_ORIGINS/);
      // The same entry must also be refused through the full config loader.
      expect(() => loadEnv(rawEnv({ CORS_ALLOWED_ORIGINS: entry })), entry).toThrow(
        /CORS_ALLOWED_ORIGINS/,
      );
    }
  });

  it("requires at least one explicit origin in production", () => {
    expectRefusal(
      rawEnv({ NODE_ENV: "production", CORS_ALLOWED_ORIGINS: "" }),
      /at least one explicit origin in production/i,
    );
    expectRefusal(
      rawEnv({ NODE_ENV: "production", CORS_ALLOWED_ORIGINS: undefined }),
      /at least one explicit origin in production/i,
    );
  });

  it("accepts a valid production configuration", () => {
    const configured = loadEnv(
      rawEnv({
        NODE_ENV: "production",
        CORS_ALLOWED_ORIGINS: "https://app.example.edu,https://admin.example.edu",
      }),
    );
    expect(configured.isProduction).toBe(true);
    expect(configured.corsOrigins).toEqual([
      "https://app.example.edu",
      "https://admin.example.edu",
    ]);
    expect(configured.corsOrigins).not.toContain("*");
    expect(configured.ephemeralAccessTokenSecret).toBe(false);
  });

  it("defaults development to the documented loopback allowlist when unset", () => {
    const configured = loadEnv(
      rawEnv({ NODE_ENV: "development", CORS_ALLOWED_ORIGINS: undefined }),
    );
    expect(configured.corsOrigins).toEqual([...DEV_CORS_ORIGINS]);
    expect(configured.corsOrigins.length).toBeGreaterThan(0);
    expect(configured.corsOrigins).not.toContain("*");
    // Both hostname spellings, because a browser treats them as different origins.
    expect(configured.corsOrigins).toContain("http://localhost:3000");
    expect(configured.corsOrigins).toContain("http://127.0.0.1:3000");
    for (const origin of configured.corsOrigins) {
      expect(origin.startsWith("http://localhost:") || origin.startsWith("http://127.0.0.1:")).toBe(
        true,
      );
    }
  });

  it("honours an explicit empty allowlist as 'CORS disabled', even in development", () => {
    const configured = loadEnv(rawEnv({ NODE_ENV: "development", CORS_ALLOWED_ORIGINS: "" }));
    expect(configured.corsOrigins).toEqual([]);
  });

  it("keeps the test environment deterministic: unset means disabled, never a wildcard", () => {
    const configured = loadEnv(rawEnv({ NODE_ENV: "test", CORS_ALLOWED_ORIGINS: undefined }));
    expect(configured.corsOrigins).toEqual([]);
    expect(buildCorsOptions(configured.corsOrigins).origin).toBe(false);
  });

  it("never resolves to a permissive policy in any environment", () => {
    for (const nodeEnv of ["development", "test", "production"] as const) {
      const configured = loadEnv(rawEnv({ NODE_ENV: nodeEnv }));
      const options = buildCorsOptions(configured.corsOrigins);
      expect(options.origin).not.toBe("*");
      expect(options.credentials).toBe(false);
      if (Array.isArray(options.origin)) expect(options.origin).not.toContain("*");
    }
  });
});

describe("CORS plugin options (pure)", () => {
  it("disables CORS for an empty allowlist rather than falling back to a wildcard", () => {
    const options = buildCorsOptions([]);
    expect(options.origin).toBe(false);
    expect(options.credentials).toBe(false);
  });

  it("passes an explicit allowlist through unchanged and keeps bearer auth usable", () => {
    const origins = ["https://app.example.edu", "http://localhost:3000"];
    const options = buildCorsOptions(origins);
    expect(options.origin).toEqual(origins);
    // `authorization` must stay allowed: with credentials off, the bearer header is
    // the only authentication channel and it is a non-simple request header.
    expect(options.allowedHeaders).toContain("authorization");
    expect(options.methods).toContain("OPTIONS");
    expect(options.credentials).toBe(false);
  });

  it("does not enable credentialed CORS, which this bearer-token architecture never uses", () => {
    expect(buildCorsOptions([]).credentials).toBe(false);
    expect(buildCorsOptions([ALLOWED_ORIGIN]).credentials).toBe(false);
  });
});

describe("ACCESS_TOKEN_SECRET validation (pure, no database)", () => {
  it("refuses to start in production when the secret is missing", () => {
    expectRefusal(
      rawEnv({ NODE_ENV: "production", ACCESS_TOKEN_SECRET: undefined }),
      /required in production/i,
    );
    // And it must never silently substitute a generated key in production.
    expectRefusal(
      rawEnv({ NODE_ENV: "production", ACCESS_TOKEN_SECRET: undefined }),
      /never falls back to a generated key/i,
    );
  });

  it("refuses a too-short production secret", () => {
    const short = syntheticSecret().slice(0, MIN_ACCESS_TOKEN_SECRET_LENGTH - 1);
    expect(short.length).toBe(31);
    expectRefusal(
      rawEnv({ NODE_ENV: "production", ACCESS_TOKEN_SECRET: short }),
      /at least 32 characters/i,
    );
  });

  it("refuses a known placeholder or the public test key in production", () => {
    expectRefusal(
      rawEnv({
        NODE_ENV: "production",
        ACCESS_TOKEN_SECRET: "test-only-access-secret-not-for-production-000000",
      }),
      /placeholder or public test value/i,
    );
  });

  it("accepts a valid production secret and marks it non-ephemeral", () => {
    const secret = syntheticSecret();
    const configured = loadEnv(
      rawEnv({
        NODE_ENV: "production",
        ACCESS_TOKEN_SECRET: secret,
        CORS_ALLOWED_ORIGINS: "https://app.example.edu",
      }),
    );
    expect(configured.ephemeralAccessTokenSecret).toBe(false);
    expect(configured.accessTokenSecret).toBe(secret);
    expect(configured.accessTokenSecret.length).toBeGreaterThanOrEqual(
      MIN_ACCESS_TOKEN_SECRET_LENGTH,
    );
  });

  it("enforces the minimum length in development and test too, not only production", () => {
    // A key shorter than 256 bits cannot sign HS256 at all; failing at startup is
    // clearer than an opaque error on the first login.
    const short = syntheticSecret().slice(0, MIN_ACCESS_TOKEN_SECRET_LENGTH - 1);
    for (const nodeEnv of ["development", "test"] as const) {
      expectRefusal(rawEnv({ NODE_ENV: nodeEnv, ACCESS_TOKEN_SECRET: short }), /at least 32/i);
    }
  });

  it("accepts exactly the minimum length in every environment", () => {
    const exact = randomBytes(24).toString("base64url").slice(0, MIN_ACCESS_TOKEN_SECRET_LENGTH);
    expect(exact.length).toBe(MIN_ACCESS_TOKEN_SECRET_LENGTH);
    for (const nodeEnv of ["development", "test", "production"] as const) {
      const configured = loadEnv(
        rawEnv({ NODE_ENV: nodeEnv, ACCESS_TOKEN_SECRET: exact }),
      );
      expect(configured.accessTokenSecret).toBe(exact);
    }
  });

  it("refuses a secret that is set but blank instead of silently generating one", () => {
    for (const nodeEnv of ["development", "test", "production"] as const) {
      expectRefusal(rawEnv({ NODE_ENV: nodeEnv, ACCESS_TOKEN_SECRET: "   " }), /set but empty/i);
    }
  });

  it("trims surrounding whitespace so a stray newline cannot change the key", () => {
    const secret = syntheticSecret();
    const configured = loadEnv(rawEnv({ ACCESS_TOKEN_SECRET: `  ${secret}\n` }));
    expect(configured.accessTokenSecret).toBe(secret);
  });

  it("generates an EPHEMERAL random key in development when unset, and warns without printing it", () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    try {
      const first = loadEnv(rawEnv({ NODE_ENV: "development", ACCESS_TOKEN_SECRET: undefined }));
      const second = loadEnv(rawEnv({ NODE_ENV: "development", ACCESS_TOKEN_SECRET: undefined }));
      expect(first.ephemeralAccessTokenSecret).toBe(true);
      expect(first.accessTokenSecret.length).toBeGreaterThanOrEqual(MIN_ACCESS_TOKEN_SECRET_LENGTH);
      // Random, not a hard-coded constant: two loads must differ.
      expect(first.accessTokenSecret).not.toBe(second.accessTokenSecret);
      expect(warn).toHaveBeenCalled();
      const printed = warn.mock.calls.map((call) => call.join(" ")).join("\n");
      expect(printed).toMatch(/EPHEMERAL/);
      expect(printed).not.toContain(first.accessTokenSecret);
      expect(printed).not.toContain(second.accessTokenSecret);
    } finally {
      warn.mockRestore();
    }
  });

  it("uses the SAME validated key material for signing and verification", () => {
    const secret = syntheticSecret();
    const configured = loadEnv(rawEnv({ ACCESS_TOKEN_SECRET: secret }));
    expect(configured.accessTokenSecretBytes).toEqual(new TextEncoder().encode(secret));
    expect(new TextDecoder().decode(configured.accessTokenSecretBytes)).toBe(
      configured.accessTokenSecret,
    );
  });

  it("keeps the test database safety net intact while validating configuration", () => {
    expectRefusal(
      rawEnv({ NODE_ENV: "test", DATABASE_URL: PROD_DB_URL }),
      /requires a dedicated test database/i,
    );
  });
});

describe("CORS and authentication through the real app", () => {
  let app: FastifyInstance;
  let ipSeq = 0;
  const uniqueIp = (): string => {
    const n = ++ipSeq;
    return `10.9.${Math.floor(n / 250) % 250}.${(n % 250) + 1}`;
  };
  let userId: string;
  let token: string;

  const request = (
    method: "GET" | "OPTIONS" | "POST",
    url: string,
    origin?: string,
    extra: Record<string, string> = {},
  ) =>
    app.inject({
      method,
      url,
      remoteAddress: uniqueIp(),
      headers: { ...(origin ? { origin } : {}), ...extra },
    });

  beforeAll(async () => {
    app = await buildApp({ logger: false });
    await app.ready();
    const user = await app.prisma.user.create({
      data: {
        email: `cors-${runId}@viafast.test`,
        primaryRole: UserRole.ADMIN,
        status: UserStatus.ACTIVE,
      },
      select: { id: true },
    });
    userId = user.id;
    token = (await signAccessToken(userId)).token;
  }, 120_000);

  afterAll(async () => {
    try {
      await app.prisma.refreshToken.deleteMany({ where: { userId } });
      await app.prisma.user.deleteMany({ where: { id: userId } });
    } finally {
      await app.close();
    }
  }, 120_000);

  it("reflects an exactly-listed origin and never sends Allow-Credentials", async () => {
    const res = await request("GET", "/health", ALLOWED_ORIGIN);
    expect(res.statusCode).toBe(200);
    expect(res.headers["access-control-allow-origin"]).toBe(ALLOWED_ORIGIN);
    expect(res.headers["access-control-allow-credentials"]).toBeUndefined();
  });

  it("sends no Allow-Origin header for an unexpected origin", async () => {
    const unexpected = [
      "https://evil.example",
      "http://localhost:5173.evil.example", // suffix trick
      "http://evil.example.localhost:5173",
      "http://localhost:5174", // different port
      "http://127.0.0.1:5173", // different hostname spelling, not listed
      "https://localhost:5173", // different scheme
      "null",
    ];
    for (const origin of unexpected) {
      const res = await request("GET", "/health", origin);
      expect(res.headers["access-control-allow-origin"], origin).toBeUndefined();
      expect(res.headers["access-control-allow-credentials"], origin).toBeUndefined();
    }
  });

  it("sends no Allow-Origin header when the request has no Origin at all", async () => {
    const res = await request("GET", "/health");
    expect(res.statusCode).toBe(200);
    expect(res.headers["access-control-allow-origin"]).toBeUndefined();
  });

  it("answers an allowed preflight with the configured methods and headers", async () => {
    const res = await request("OPTIONS", "/api/v1/auth/login", ALLOWED_ORIGIN, {
      "access-control-request-method": "POST",
      "access-control-request-headers": "authorization,content-type",
    });
    expect(res.statusCode).toBe(204); // @fastify/cors default optionsSuccessStatus
    expect(res.headers["access-control-allow-origin"]).toBe(ALLOWED_ORIGIN);
    expect(res.headers["access-control-allow-methods"]).toContain("POST");
    expect(res.headers["access-control-allow-headers"]).toContain("authorization");
    expect(res.headers["access-control-max-age"]).toBe("600");
    expect(res.headers["access-control-allow-credentials"]).toBeUndefined();
  });

  it("does not grant an unlisted origin a successful preflight", async () => {
    const res = await request("OPTIONS", "/api/v1/auth/login", "https://evil.example", {
      "access-control-request-method": "POST",
      "access-control-request-headers": "authorization,content-type",
    });
    // The server still answers the OPTIONS request, but without an Allow-Origin
    // grant the browser refuses to let the page read the response or send the
    // real request. CORS is a browser-enforced control, not an authz check.
    expect(res.statusCode).toBe(204);
    expect(res.headers["access-control-allow-origin"]).toBeUndefined();
    expect(res.headers["access-control-allow-credentials"]).toBeUndefined();
  });

  it("keeps authenticated requests working when an Origin header is present", async () => {
    const res = await request("GET", "/api/v1/me", ALLOWED_ORIGIN, {
      authorization: `Bearer ${token}`,
    });
    expect(res.statusCode).toBe(200);
    expect(res.json().user.id).toBe(userId);
    expect(res.headers["access-control-allow-origin"]).toBe(ALLOWED_ORIGIN);

    // The same request from an unlisted origin still succeeds at the HTTP layer
    // (CORS is enforced by the browser, not the server) but gets no CORS grant.
    const crossOrigin = await request("GET", "/api/v1/me", "https://evil.example", {
      authorization: `Bearer ${token}`,
    });
    expect(crossOrigin.statusCode).toBe(200);
    expect(crossOrigin.headers["access-control-allow-origin"]).toBeUndefined();
  });

  it("still rejects a missing or invalid bearer token with the documented 401", async () => {
    const anonymous = await request("GET", "/api/v1/me", ALLOWED_ORIGIN);
    expect(anonymous.statusCode).toBe(401);
    expect(anonymous.json().error.code).toBe("UNAUTHENTICATED");

    const bad = await request("GET", "/api/v1/me", ALLOWED_ORIGIN, {
      authorization: "Bearer not-a-real-token",
    });
    expect(bad.statusCode).toBe(401);
    expect(bad.json().error.code).toBe("UNAUTHENTICATED");
  });
});
