// ─────────────────────────────────────────────────────────────────────────────
// Proxy trust boundary and rate-limit identity tests.
//
// The threat model: @fastify/rate-limit's default keyGenerator is
// `normalizeIP(req.ip)`, so whatever Fastify resolves as `req.ip` IS the rate-limit
// identity. If forwarded headers are trusted from an unverified peer, a caller can
// pick a new identity per request and the credential lockout is worthless.
//
// Three layers:
//   • PURE tests call `parseTrustedProxies` / `loadEnv` with synthetic environments.
//     No database, no network, no real `.env`.
//   • RESOLUTION tests drive a throwaway app carrying a test-only observation route
//     that returns `req.ip` / `req.ips`, so the exact identity can be asserted rather
//     than inferred from a 429.
//   • BEHAVIOUR tests drive the real `/api/v1/auth/login` limiter to prove identity
//     consistency, that spoofed headers cannot bypass or hijack a bucket, and that
//     unrelated clients behind one proxy do not share an identity.
//
// All addresses are synthetic: RFC 5737 documentation ranges (192.0.2.0/24,
// 198.51.100.0/24, 203.0.113.0/24), RFC 3849 (2001:db8::/32), loopback and private
// ranges. Nothing here contacts a production service.
// ─────────────────────────────────────────────────────────────────────────────
import { randomBytes } from "node:crypto";
import type { FastifyInstance, FastifyServerOptions } from "fastify";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { UserRole, UserStatus } from "../generated/prisma/client";
import { buildApp } from "../src/app";
import { env, loadEnv, parseTrustedProxies } from "../src/config/env";
import { hashPassword } from "../src/security/password";

const runId = randomBytes(4).toString("hex");

// ── pure-config helpers ───────────────────────────────────────────────────────
const dbUrlFor = (nodeEnv: string): string =>
  nodeEnv === "test"
    ? "postgresql://test-user:test-password@localhost:5432/viafast_test"
    : nodeEnv === "production"
      ? "postgresql://prod-user:prod-password@db.internal:5432/viafast"
      : "postgresql://dev-user:dev-password@localhost:5432/viafast_dev";

function rawEnv(overrides: Record<string, string | undefined> = {}): NodeJS.ProcessEnv {
  const nodeEnv = overrides.NODE_ENV ?? "test";
  return {
    NODE_ENV: nodeEnv,
    DATABASE_URL: dbUrlFor(nodeEnv),
    ACCESS_TOKEN_SECRET: randomBytes(48).toString("base64url"),
    ...(nodeEnv === "production" ? { CORS_ALLOWED_ORIGINS: "https://app.example.edu" } : {}),
    ...overrides,
  } as NodeJS.ProcessEnv;
}

// ── app helpers ───────────────────────────────────────────────────────────────
const PROBE_PATH = "/__test/client-ip";
const LOGIN_PATH = "/api/v1/auth/login";
const TRUSTED_LOOPBACK_PROXY = "127.0.0.1";

let ipSeq = 0;
/** A unique synthetic client address, so buckets never leak between tests. */
const clientIp = (): string => `203.0.113.${(++ipSeq % 250) + 1}`;

/**
 * A throwaway app plus a test-only route exposing exactly what the limiter keys on.
 * The route exists only on this instance; it is never part of the real API surface.
 */
async function buildProbeApp(
  trustProxy?: FastifyServerOptions["trustProxy"],
): Promise<FastifyInstance> {
  const app = await buildApp({ logger: false, trustProxy });
  app.get(PROBE_PATH, async (request) => ({ ip: request.ip, ips: request.ips ?? null }));
  await app.ready();
  return app;
}

async function withApp<T>(
  trustProxy: FastifyServerOptions["trustProxy"],
  fn: (app: FastifyInstance) => Promise<T>,
): Promise<T> {
  const app = await buildProbeApp(trustProxy);
  try {
    return await fn(app);
  } finally {
    await app.close();
  }
}

const probe = (app: FastifyInstance, remoteAddress: string, headers: Record<string, string> = {}) =>
  app.inject({ method: "GET", url: PROBE_PATH, remoteAddress, headers });

/** Fire login attempts until the limiter trips; returns the observed status codes. */
async function exhaustAuthLimit(
  app: FastifyInstance,
  remoteAddress: string,
  headers: Record<string, string> = {},
): Promise<number[]> {
  const codes: number[] = [];
  for (let attempt = 0; attempt <= env.authRateLimitMax; attempt++) {
    const res = await app.inject({
      method: "POST",
      url: LOGIN_PATH,
      remoteAddress,
      headers,
      payload: { identifier: `nobody-${runId}@viafast.test`, password: "not-the-password" },
    });
    codes.push(res.statusCode);
    if (res.statusCode === 429) break;
  }
  return codes;
}

const loginOnce = (
  app: FastifyInstance,
  remoteAddress: string,
  headers: Record<string, string> = {},
) =>
  app.inject({
    method: "POST",
    url: LOGIN_PATH,
    remoteAddress,
    headers,
    payload: { identifier: `nobody-${runId}@viafast.test`, password: "not-the-password" },
  });

// ─────────────────────────────────────────────────────────────────────────────
describe("TRUST_PROXY validation (pure, no database)", () => {
  it("defaults to no proxy trust, so forwarded headers are ignored", () => {
    for (const raw of ["false", "FALSE", " False ", "", "   "]) {
      expect(parseTrustedProxies(raw), raw).toEqual([]);
    }
    // Unset must behave identically to an explicit "false".
    expect(loadEnv(rawEnv({ TRUST_PROXY: undefined })).trustProxy).toBe(false);
    expect(loadEnv(rawEnv({ TRUST_PROXY: "false" })).trustProxy).toBe(false);
  });

  it("refuses 'true' — trusting every peer makes the rate-limit identity client-chosen", () => {
    for (const raw of ["true", "TRUE", " True "]) {
      expect(() => parseTrustedProxies(raw), raw).toThrow(/TRUST_PROXY=true is refused/i);
    }
  });

  it("refuses a hop count, which cannot verify the immediate peer", () => {
    for (const raw of ["0", "1", "2", "10"]) {
      expect(() => parseTrustedProxies(raw), raw).toThrow(/hop count/i);
    }
  });

  it("accepts exact IPv4 and IPv6 proxy addresses", () => {
    expect(parseTrustedProxies("127.0.0.1")).toEqual(["127.0.0.1"]);
    expect(parseTrustedProxies("10.0.0.5")).toEqual(["10.0.0.5"]);
    expect(parseTrustedProxies("::1")).toEqual(["::1"]);
    expect(parseTrustedProxies("2001:db8::1")).toEqual(["2001:db8::1"]);
  });

  it("accepts CIDR ranges with a usable prefix", () => {
    expect(parseTrustedProxies("10.0.0.0/8")).toEqual(["10.0.0.0/8"]);
    expect(parseTrustedProxies("192.168.0.0/16")).toEqual(["192.168.0.0/16"]);
    expect(parseTrustedProxies("127.0.0.1/32")).toEqual(["127.0.0.1/32"]);
    expect(parseTrustedProxies("fd00::/8")).toEqual(["fd00::/8"]);
    expect(parseTrustedProxies("::1/128")).toEqual(["::1/128"]);
  });

  it("accepts proxy-addr's named ranges and normalises their case", () => {
    // proxy-addr matches these case-SENSITIVELY, so "Loopback" must be normalised or
    // it would silently never expand into 127.0.0.1/8 + ::1/128.
    expect(parseTrustedProxies("loopback")).toEqual(["loopback"]);
    expect(parseTrustedProxies("linklocal")).toEqual(["linklocal"]);
    expect(parseTrustedProxies("uniquelocal")).toEqual(["uniquelocal"]);
    expect(parseTrustedProxies("Loopback")).toEqual(["loopback"]);
    expect(parseTrustedProxies("UNIQUELOCAL")).toEqual(["uniquelocal"]);
  });

  it("preserves a comma-separated allowlist exactly, in order", () => {
    expect(parseTrustedProxies(" 127.0.0.1 , 10.0.0.0/8 ,, ::1 ")).toEqual([
      "127.0.0.1",
      "10.0.0.0/8",
      "::1",
    ]);
  });

  it("refuses hostnames, wildcards and anything that is not a fixed address", () => {
    const malformed = [
      "proxy.internal",
      "localhost",
      "*",
      "10.0.0.*",
      "10.0.0.0/8,*",
      "http://127.0.0.1",
      "127.0.0.1:8080",
      "not an address",
      "999.1.1.1",
      "10.0.0",
      "gggg::1",
    ];
    for (const entry of malformed) {
      expect(() => parseTrustedProxies(entry), entry).toThrow(/TRUST_PROXY/);
      expect(() => loadEnv(rawEnv({ TRUST_PROXY: entry })), entry).toThrow(/TRUST_PROXY/);
    }
  });

  it("refuses a prefix that would trust every address or is out of range", () => {
    const bad = ["0.0.0.0/0", "::/0", "10.0.0.0/33", "::1/129", "10.0.0.0/-1", "10.0.0.0/"];
    for (const entry of bad) {
      expect(() => parseTrustedProxies(entry), entry).toThrow(/TRUST_PROXY/);
    }
    expect(() => parseTrustedProxies("0.0.0.0/0")).toThrow(/trust every address/i);
  });

  it("refuses netmask notation, which is easy to misread as a prefix length", () => {
    expect(() => parseTrustedProxies("10.0.0.0/255.0.0.0")).toThrow(/numeric CIDR prefix/i);
  });

  it("hands Fastify exactly the validated allowlist", () => {
    const configured = loadEnv(rawEnv({ TRUST_PROXY: "127.0.0.1,10.0.0.0/8" }));
    expect(configured.trustProxy).toEqual(["127.0.0.1", "10.0.0.0/8"]);
    // Never the trust-everything boolean, in any environment.
    for (const nodeEnv of ["development", "test", "production"] as const) {
      expect(loadEnv(rawEnv({ NODE_ENV: nodeEnv })).trustProxy).toBe(false);
    }
  });

  it("refuses unsafe values in EVERY environment — no dev or test loophole", () => {
    for (const nodeEnv of ["development", "test", "production"] as const) {
      for (const unsafe of ["true", "1", "proxy.internal", "0.0.0.0/0"]) {
        expect(
          () => loadEnv(rawEnv({ NODE_ENV: nodeEnv, TRUST_PROXY: unsafe })),
          `${nodeEnv}/${unsafe}`,
        ).toThrow(/TRUST_PROXY/);
      }
    }
  });

  it("keeps the test-database safety net intact while validating proxy config", () => {
    expect(() =>
      loadEnv(
        rawEnv({
          NODE_ENV: "test",
          DATABASE_URL: "postgresql://u:p@localhost:5432/viafast_dev",
          TRUST_PROXY: "127.0.0.1",
        }),
      ),
    ).toThrow(/dedicated test database/i);
  });
});

// ─────────────────────────────────────────────────────────────────────────────
describe("direct connections: forwarded headers are ignored", () => {
  let app: FastifyInstance;

  beforeAll(async () => {
    app = await buildProbeApp(); // test env leaves TRUST_PROXY unset => false
    await app.ready();
  }, 120_000);

  afterAll(async () => {
    await app.close();
  }, 120_000);

  it("resolves the socket peer, not X-Forwarded-For", async () => {
    const peer = clientIp();
    const res = await probe(app, peer, { "x-forwarded-for": "192.0.2.99" });
    expect(res.statusCode).toBe(200);
    expect(res.json().ip).toBe(peer);
  });

  it("ignores every other forwarded-IP header convention", async () => {
    const peer = clientIp();
    const res = await probe(app, peer, {
      "x-forwarded-for": "192.0.2.99",
      "x-real-ip": "192.0.2.98",
      "x-client-ip": "192.0.2.97",
      forwarded: "for=192.0.2.96;proto=https",
      "x-forwarded": "192.0.2.95",
      "cf-connecting-ip": "192.0.2.94",
    });
    expect(res.json().ip).toBe(peer);
  });

  it("rotating spoofed X-Forwarded-For values cannot escape the auth rate limit", async () => {
    const peer = clientIp();
    const codes: number[] = [];
    for (let attempt = 0; attempt <= env.authRateLimitMax; attempt++) {
      const res = await loginOnce(app, peer, { "x-forwarded-for": clientIp() });
      codes.push(res.statusCode);
      if (res.statusCode === 429) break;
    }
    expect(codes).toContain(429);
    expect(codes.filter((c) => c === 401).length).toBe(env.authRateLimitMax);
  });

  it("two peers sending an identical X-Forwarded-For do not share a bucket", async () => {
    const shared = "192.0.2.200";
    const peerA = clientIp();
    const peerB = clientIp();
    expect(await exhaustAuthLimit(app, peerA, { "x-forwarded-for": shared })).toContain(429);
    const res = await loginOnce(app, peerB, { "x-forwarded-for": shared });
    expect(res.statusCode).toBe(401);
  });

  it("cannot hijack another peer's exhausted bucket by naming it in X-Forwarded-For", async () => {
    const victim = clientIp();
    expect(await exhaustAuthLimit(app, victim)).toContain(429);
    const attacker = clientIp();
    const res = await loginOnce(app, attacker, { "x-forwarded-for": victim });
    expect(res.statusCode).toBe(401);
  });

  it("buckets IPv6 clients per /64, so address rotation inside one subnet is limited", async () => {
    const sameSubnetA = "2001:db8:1:1::1";
    const sameSubnetB = "2001:db8:1:1::2";
    const otherSubnet = "2001:db8:2:2::1";
    expect(await exhaustAuthLimit(app, sameSubnetA)).toContain(429);
    // Same /64 => the same identity => already limited.
    expect((await loginOnce(app, sameSubnetB)).statusCode).toBe(429);
    // A different /64 is a different identity.
    expect((await loginOnce(app, otherSubnet)).statusCode).toBe(401);
  });

  it("never throttles the liveness probe, even from one address", async () => {
    const peer = clientIp();
    for (let i = 0; i < 20; i++) {
      const res = await app.inject({ method: "GET", url: "/health", remoteAddress: peer });
      expect(res.statusCode).toBe(200);
    }
  });

  it("returns the documented RATE_LIMITED envelope with Retry-After", async () => {
    const peer = clientIp();
    let limited: Awaited<ReturnType<typeof loginOnce>> | undefined;
    for (let attempt = 0; attempt <= env.authRateLimitMax; attempt++) {
      const res = await loginOnce(app, peer);
      if (res.statusCode === 429) {
        limited = res;
        break;
      }
    }
    expect(limited).toBeDefined();
    const body = limited!.json();
    expect(body.error.code).toBe("RATE_LIMITED");
    expect(body.error.requestId).toBeTruthy();
    expect(limited!.headers["retry-after"]).toBeTruthy();
    expect(limited!.headers["x-request-id"]).toBeTruthy();
  });
});

// ─────────────────────────────────────────────────────────────────────────────
describe("a trusted proxy resolves the real client", () => {
  let app: FastifyInstance;

  beforeAll(async () => {
    app = await buildProbeApp([TRUSTED_LOOPBACK_PROXY]);
    await app.ready();
  }, 120_000);

  afterAll(async () => {
    await app.close();
  }, 120_000);

  it("takes the client address from X-Forwarded-For when the peer is trusted", async () => {
    const client = clientIp();
    const res = await probe(app, TRUSTED_LOOPBACK_PROXY, { "x-forwarded-for": client });
    expect(res.statusCode).toBe(200);
    expect(res.json().ip).toBe(client);
  });

  it("gives unrelated clients behind one proxy distinct rate-limit identities", async () => {
    const clientA = clientIp();
    const clientB = clientIp();
    const viaProxy = { "x-forwarded-for": clientA };
    expect(await exhaustAuthLimit(app, TRUSTED_LOOPBACK_PROXY, viaProxy)).toContain(429);
    // Same socket peer, different forwarded client => a different bucket.
    const res = await loginOnce(app, TRUSTED_LOOPBACK_PROXY, { "x-forwarded-for": clientB });
    expect(res.statusCode).toBe(401);
  });

  it("uses the right-most UNTRUSTED address, so a spoofed left-most entry loses", async () => {
    // A client that prepends a fake entry produces "fake, real" once the proxy
    // appends the true peer. The fake entry must never become the identity.
    const spoofed = "192.0.2.123";
    const real = clientIp();
    const res = await probe(app, TRUSTED_LOOPBACK_PROXY, {
      "x-forwarded-for": `${spoofed}, ${real}`,
    });
    expect(res.json().ip).toBe(real);
    expect(res.json().ip).not.toBe(spoofed);
  });

  it("does not let an untrusted peer claim to be a trusted proxy", async () => {
    const attacker = clientIp();
    const res = await probe(app, attacker, { "x-forwarded-for": TRUSTED_LOOPBACK_PROXY });
    expect(res.json().ip).toBe(attacker);
  });

  it("ignores forwarded headers from an untrusted peer even if they look internal", async () => {
    const attacker = clientIp();
    const res = await probe(app, attacker, {
      "x-forwarded-for": "10.0.0.1, 127.0.0.1",
      "x-real-ip": "127.0.0.1",
    });
    expect(res.json().ip).toBe(attacker);
  });

  it("applies the auth limit per resolved client, not per proxy socket", async () => {
    const client = clientIp();
    const codes = await exhaustAuthLimit(app, TRUSTED_LOOPBACK_PROXY, {
      "x-forwarded-for": client,
    });
    expect(codes).toContain(429);
    // The proxy itself must not end up locked out for every other client.
    const other = await loginOnce(app, TRUSTED_LOOPBACK_PROXY, {
      "x-forwarded-for": clientIp(),
    });
    expect(other.statusCode).toBe(401);
  });

  it("still authenticates a real login through the trusted proxy", async () => {
    const password = randomBytes(18).toString("base64url");
    const email = `proxy-${runId}@viafast.test`;
    const user = await app.prisma.user.create({
      data: {
        email,
        primaryRole: UserRole.ADMIN,
        status: UserStatus.ACTIVE,
        passwordHash: await hashPassword(password),
      },
      select: { id: true },
    });
    try {
      const res = await app.inject({
        method: "POST",
        url: LOGIN_PATH,
        remoteAddress: TRUSTED_LOOPBACK_PROXY,
        headers: { "x-forwarded-for": clientIp() },
        payload: { identifier: email, password },
      });
      expect(res.statusCode).toBe(200);
      const body = res.json();
      expect(body.accessToken).toBeTruthy();
      expect(body.refreshToken).toBeTruthy();
      expect(body.user.id).toBe(user.id);
      // No secret material in the response.
      expect(res.body).not.toContain(password);
    } finally {
      await app.prisma.refreshToken.deleteMany({ where: { userId: user.id } });
      await app.prisma.user.deleteMany({ where: { id: user.id } });
    }
  });
});

// ─────────────────────────────────────────────────────────────────────────────
describe("CIDR, named-range and multi-hop trust boundaries", () => {
  it("trusts a proxy inside a configured CIDR range", async () => {
    await withApp(["10.0.0.0/8"], async (app) => {
      const client = clientIp();
      const res = await probe(app, "10.1.2.3", { "x-forwarded-for": client });
      expect(res.json().ip).toBe(client);
      // A peer outside the range is not trusted.
      const outside = clientIp();
      const other = await probe(app, outside, { "x-forwarded-for": "192.0.2.55" });
      expect(other.json().ip).toBe(outside);
    });
  });

  it("expands the 'loopback' named range into a working boundary", async () => {
    await withApp(["loopback"], async (app) => {
      const client = clientIp();
      const res = await probe(app, "127.0.0.1", { "x-forwarded-for": client });
      expect(res.json().ip).toBe(client);
      const attacker = clientIp();
      const spoof = await probe(app, attacker, { "x-forwarded-for": "192.0.2.77" });
      expect(spoof.json().ip).toBe(attacker);
    });
  });

  it("walks a chain of trusted proxies and stops at the first untrusted address", async () => {
    await withApp(["127.0.0.1", "10.0.0.0/8"], async (app) => {
      const client = clientIp();
      // socket=127.0.0.1 (trusted) -> 10.1.2.3 (trusted) -> client (untrusted)
      const res = await probe(app, "127.0.0.1", {
        "x-forwarded-for": `${client}, 10.1.2.3`,
      });
      expect(res.json().ip).toBe(client);
    });
  });

  it("stops at an untrusted hop even when a deeper hop is trusted", async () => {
    await withApp(["127.0.0.1", "10.0.0.0/8"], async (app) => {
      // socket=127.0.0.1 (trusted) -> 192.0.2.44 (UNTRUSTED) -> 10.1.2.3 (trusted).
      // Resolution must stop at 192.0.2.44 and never reach the trusted-looking tail.
      const res = await probe(app, "127.0.0.1", {
        "x-forwarded-for": "10.1.2.3, 192.0.2.44",
      });
      expect(res.json().ip).toBe("192.0.2.44");
    });
  });

  it("handles repeated X-Forwarded-For headers without trusting an untrusted peer", async () => {
    await withApp([TRUSTED_LOOPBACK_PROXY], async (app) => {
      const attacker = clientIp();
      const res = await app.inject({
        method: "GET",
        url: PROBE_PATH,
        remoteAddress: attacker,
        headers: { "x-forwarded-for": ["192.0.2.10", "192.0.2.11"] as unknown as string },
      });
      expect(res.json().ip).toBe(attacker);
    });
  });

  it("falls back to the socket peer when a trusted proxy sends no forwarded header", async () => {
    await withApp([TRUSTED_LOOPBACK_PROXY], async (app) => {
      const res = await probe(app, TRUSTED_LOOPBACK_PROXY);
      expect(res.json().ip).toBe(TRUSTED_LOOPBACK_PROXY);
    });
  });

  it("keeps unrelated clients separate under a CIDR boundary too", async () => {
    await withApp(["10.0.0.0/8"], async (app) => {
      const clientA = clientIp();
      expect(
        await exhaustAuthLimit(app, "10.1.2.3", { "x-forwarded-for": clientA }),
      ).toContain(429);
      const res = await loginOnce(app, "10.1.2.3", { "x-forwarded-for": clientIp() });
      expect(res.statusCode).toBe(401);
    });
  });
});