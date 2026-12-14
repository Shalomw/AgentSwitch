import { strict as assert } from "node:assert";
import { execFileSync } from "node:child_process";
import { createHash, createPublicKey, generateKeyPairSync, verify, X509Certificate } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync, statSync } from "node:fs";
import { createServer, type Server } from "node:http";
import { createServer as createH2, constants, type Http2Server, type IncomingHttpHeaders } from "node:http2";
import { request as httpsRequest } from "node:https";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { connect as tlsConnect } from "node:tls";
import { join } from "node:path";
import { after, before, describe, it } from "node:test";
import { ApnsClient, type ApnsKey } from "../src/apns.ts";
import { HANDLE_MAX_S, newPhone, openHandle, parseSecrets, phoneSecret, proofHolds, revokeProof, sealHandle, type Secrets } from "../src/handles.ts";
import { Limits } from "../src/limits.ts";
import { listener } from "../src/listen.ts";
import { Revoked } from "../src/revoked.ts";
import { relay, type RelayOptions } from "../src/server.ts";

const secrets: Secrets = parseSecrets(`1:${Buffer.alloc(32, 1).toString("base64")},2:${Buffer.alloc(32, 2).toString("base64")}`, undefined);
const NOW = 1_765_400_000_000;
const TOKEN = "ab".repeat(32);

describe("a phone's permission", () => {
  it("is derived, not kept: the same id gives the same secret, in its epoch", () => {
    const { phone, secret } = newPhone(secrets, Buffer.alloc(16, 7));
    assert.equal(phone, `2${Buffer.alloc(16, 7).toString("base64url")}`);
    assert.deepEqual(phoneSecret(secrets, phone), secret);
    const older = parseSecrets(`1:${Buffer.alloc(32, 1).toString("base64")}`, undefined);
    assert.equal(phoneSecret(older, phone), null, "an epoch the relay no longer has");
    assert.equal(phoneSecret(secrets, "x" + phone.slice(1)), null);
  });

  it("makes handles only its holder can, for one phone, for a while", () => {
    const { phone, secret } = newPhone(secrets);
    const until = NOW / 1000 + 30 * 24 * 3600;
    const handle = sealHandle(secret, phone, { kind: "alert", token: TOKEN.toUpperCase(), env: "production", until });
    assert.deepEqual(openHandle(secrets, handle, NOW), { phone, kind: "alert", token: TOKEN, env: "production", until });
    // Another phone's id on the same sealed part: its secret, and the id it is bound to, differ.
    const other = newPhone(secrets).phone;
    assert.equal(openHandle(secrets, handle.replace(phone, other), NOW), "bad-handle");
    const blob = handle.split(".")[2]!;
    const flipped = Buffer.from(blob, "base64url");
    flipped[20] = flipped[20]! ^ 1;
    assert.equal(openHandle(secrets, `h1.${phone}.${flipped.toString("base64url")}`, NOW), "bad-handle");
    assert.equal(openHandle(secrets, handle, until * 1000), "expired");
    const tooLong = sealHandle(secret, phone, { kind: "alert", token: TOKEN, env: "production", until: NOW / 1000 + HANDLE_MAX_S + 3600 });
    assert.equal(openHandle(secrets, tooLong, NOW), "bad-handle");
    assert.equal(openHandle(secrets, sealHandle(secret, phone, { kind: "alert", token: "zz", env: "production", until }), NOW), "bad-handle");
    assert.equal(openHandle(secrets, 42, NOW), "bad-handle");
    assert.equal(openHandle(secrets, "h2" + handle.slice(2), NOW), "bad-handle");
  });

  it("is given up only with the proof its secret makes", () => {
    const { phone, secret } = newPhone(secrets);
    assert.ok(proofHolds(secrets, phone, revokeProof(secret, phone).toString("base64url")));
    assert.ok(!proofHolds(secrets, phone, revokeProof(Buffer.alloc(32), phone).toString("base64url")));
    assert.ok(!proofHolds(secrets, phone, 7));
  });

  it("reads its master secrets with their epochs", () => {
    assert.throws(() => parseSecrets("", undefined), /none/);
    assert.throws(() => parseSecrets(`1:${Buffer.alloc(16).toString("base64")}`, undefined), /shorter than 32/);
    assert.throws(() => parseSecrets(`0:${Buffer.alloc(32).toString("base64")}`, undefined), /epoch 1-9/);
    assert.throws(() => parseSecrets(`1:${Buffer.alloc(32).toString("base64")}`, "2"), /no secret for epoch 2/);
    assert.equal(parseSecrets(`1:${Buffer.alloc(32).toString("base64url")},3:${Buffer.alloc(32, 3).toString("base64")}`, "1").epoch, 1);
  });
});

describe("the formats the phone and the service share (ios-app/Tests/Fixtures/push/vectors.json)", () => {
  const v = JSON.parse(readFileSync(new URL("../../ios-app/Tests/Fixtures/push/vectors.json", import.meta.url), "utf8")) as {
    relay: {
      secrets: string;
      phones: { cases: { random: string; phone: string; secret: string }[] };
      handles: { cases: { phone: string; secret: string; nonce: string; plaintext: string; body: { kind: "alert" | "start" | "activity"; token: string; env: "sandbox" | "production"; until: number }; handle: string }[] };
      revoke: { cases: { phone: string; proof: string }[] };
    };
  };
  const s = parseSecrets(v.relay.secrets, undefined);

  it("a phone's secret", () => {
    for (const c of v.relay.phones.cases) assert.equal(phoneSecret(s, c.phone)?.toString("base64url"), c.secret);
  });
  it("a handle: made the same, read the same", () => {
    for (const c of v.relay.handles.cases) {
      assert.equal(sealHandle(Buffer.from(c.secret, "base64url"), c.phone, c.body, Buffer.from(c.nonce, "base64")), c.handle);
      assert.deepEqual(openHandle(s, c.handle, (c.body.until - 3600) * 1000), { phone: c.phone, ...c.body });
    }
  });
  it("a proof", () => {
    for (const c of v.relay.revoke.cases) assert.ok(proofHolds(s, c.phone, c.proof));
  });
});

describe("limits", () => {
  it("a burst, then as fast as they fill again", () => {
    let now = 0;
    const l = new Limits(2, 1, () => now);
    assert.ok(l.take("a").ok);
    assert.ok(l.take("a").ok);
    const third = l.take("a");
    assert.ok(!third.ok && third.afterMs === 1000);
    assert.ok(l.take("b").ok, "each caller its own");
    now = 1000;
    assert.ok(l.take("a").ok);
    now = 10_000;
    l.sweep();
    assert.equal(l.size, 0);
  });
});

/** Apple as far as a relay sees it: HTTP/2 (without TLS here), what came, what to say. */
type Seen = { headers: IncomingHttpHeaders; body: string };
function fakeApple(answer: (seen: Seen, n: number) => { status: number; body?: object; headers?: Record<string, string> }) {
  const seen: Seen[] = [];
  const server: Http2Server = createH2();
  server.on("stream", (stream, headers) => {
    const chunks: Buffer[] = [];
    stream.on("data", (c: Buffer) => chunks.push(c));
    stream.on("end", () => {
      const s = { headers, body: Buffer.concat(chunks).toString("utf8") };
      seen.push(s);
      const a = answer(s, seen.length);
      stream.respond({ [constants.HTTP2_HEADER_STATUS]: a.status, ...(a.headers ?? {}) });
      stream.end(a.body ? JSON.stringify(a.body) : undefined);
    });
  });
  return { server, seen };
}

describe("the relay", () => {
  const pair = generateKeyPairSync("ec", { namedCurve: "prime256v1" });
  const key: ApnsKey = { keyId: "ABCDE12345", teamId: "TEAM123456", key: pair.privateKey.export({ type: "pkcs8", format: "pem" }).toString() };
  let answers: (seen: Seen, n: number) => { status: number; body?: object; headers?: Record<string, string> } = () => ({ status: 200 });
  const apple = fakeApple((s, n) => answers(s, n));
  let http: Server;
  let base = "";
  let apns: ApnsClient;
  let stateDir = "";
  let revoked: Revoked;
  let clock = NOW;
  let options: RelayOptions;

  before(async () => {
    await new Promise<void>((done) => apple.server.listen(0, "127.0.0.1", done));
    const origin = `http://127.0.0.1:${(apple.server.address() as AddressInfo).port}`;
    apns = new ApnsClient({ key, origins: { production: origin, sandbox: origin }, now: () => clock, log: () => {} });
    stateDir = mkdtempSync(join(tmpdir(), "relay-state-"));
    revoked = new Revoked(stateDir, () => clock);
    options = { secrets, topic: "com.agentswitch.ios", apns, revoked, trustProxy: true, version: "test", now: () => clock, limits: { phones: { burst: 3, perSecond: 0.0001 }, pushesByPhone: { burst: 4, perSecond: 0.0001 } } };
    const r = relay(options);
    http = createServer(r.handle);
    await new Promise<void>((done) => http.listen(0, "127.0.0.1", done));
    base = `http://127.0.0.1:${(http.address() as AddressInfo).port}`;
  });
  after(async () => {
    apns.close();
    await new Promise((done) => http.close(done));
    await new Promise((done) => apple.server.close(done));
    rmSync(stateDir, { recursive: true, force: true });
  });

  const post = async (path: string, body: unknown, headers: Record<string, string> = {}) => {
    const res = await fetch(`${base}${path}`, { method: "POST", headers: { "content-type": "application/json", ...headers }, body: typeof body === "string" ? body : JSON.stringify(body) });
    const text = await res.text();
    return { status: res.status, headers: res.headers, body: text ? JSON.parse(text) as Record<string, unknown> : null };
  };
  let callers = 0;
  const phone = async (from = `203.0.113.${++callers}`) => {
    const r = await post("/v1/phones", {}, { "x-forwarded-for": `10.0.0.9, ${from}` });
    assert.equal(r.status, 200);
    return { phone: r.body!.phone as string, secret: Buffer.from(r.body!.secret as string, "base64url") };
  };
  const until = () => Math.floor(clock / 1000) + 30 * 24 * 3600;

  it("says it is there", async () => {
    const res = await fetch(`${base}/v1/health`);
    assert.deepEqual(await res.json(), { ok: true, version: "test", pushing: true });
    assert.equal((await fetch(`${base}/nothing`)).status, 404);
    assert.equal((await fetch(`${base}/v1/push`)).status, 405);
  });

  it("passes a notification on to Apple as it came, signed with the team's key", async () => {
    const p = await phone();
    const handle = sealHandle(p.secret, p.phone, { kind: "alert", token: TOKEN, env: "production", until: until() });
    const payload = { aps: { alert: { title: "AgentSwitch", body: "有新提醒" }, "mutable-content": 1 }, e2e: { v: 1, k: "96d41aaf", s: "c2VhbGVk" } };
    answers = () => ({ status: 200 });
    const r = await post("/v1/push", { handle, priority: 10, payload, collapseId: "c1", expiration: 0 });
    assert.deepEqual([r.status, r.body], [200, { sent: true }]);
    const s = apple.seen.at(-1)!;
    assert.equal(s.headers[":path"], `/3/device/${TOKEN}`);
    assert.equal(s.headers["apns-topic"], "com.agentswitch.ios");
    assert.equal(s.headers["apns-push-type"], "alert");
    assert.equal(s.headers["apns-priority"], "10");
    assert.equal(s.headers["apns-collapse-id"], "c1");
    assert.equal(s.headers["apns-expiration"], "0");
    assert.equal(s.body, JSON.stringify(payload));
    const [head, claims, sig] = String(s.headers.authorization).replace("bearer ", "").split(".");
    assert.deepEqual(JSON.parse(Buffer.from(head!, "base64url").toString()), { alg: "ES256", kid: "ABCDE12345" });
    assert.deepEqual(JSON.parse(Buffer.from(claims!, "base64url").toString()), { iss: "TEAM123456", iat: Math.floor(clock / 1000) });
    assert.ok(verify("sha256", Buffer.from(`${head}.${claims}`), { key: createPublicKey(key.key), dsaEncoding: "ieee-p1363" }, Buffer.from(sig!, "base64url")));
  });

  it("sends a Live Activity's push to its own topic, and each handle only its kind", async () => {
    const p = await phone();
    const activity = sealHandle(p.secret, p.phone, { kind: "activity", token: TOKEN, env: "sandbox", until: until() });
    const start = sealHandle(p.secret, p.phone, { kind: "start", token: TOKEN, env: "sandbox", until: until() });
    const alert = sealHandle(p.secret, p.phone, { kind: "alert", token: TOKEN, env: "sandbox", until: until() });
    const update = { aps: { event: "update", timestamp: 1, "content-state": { v: 1, k: "x", s: "y" } } };
    assert.deepEqual((await post("/v1/push", { handle: activity, priority: 5, payload: update })).body, { sent: true });
    const s = apple.seen.at(-1)!;
    assert.equal(s.headers["apns-topic"], "com.agentswitch.ios.push-type.liveactivity");
    assert.equal(s.headers["apns-push-type"], "liveactivity");
    assert.deepEqual((await post("/v1/push", { handle: start, priority: 10, payload: update })).body, { error: "wrong-kind" });
    assert.deepEqual((await post("/v1/push", { handle: alert, priority: 10, payload: update })).body, { error: "wrong-kind" });
    assert.deepEqual((await post("/v1/push", { handle: activity, priority: 10, payload: { aps: {} } })).body, { error: "wrong-kind" });
  });

  it("refuses what it cannot pass on", async () => {
    const p = await phone();
    const handle = sealHandle(p.secret, p.phone, { kind: "alert", token: TOKEN, env: "production", until: until() });
    const n = apple.seen.length;
    const big = { aps: { alert: "x" }, e2e: "y".repeat(4096) };
    assert.deepEqual([(await post("/v1/push", { handle, priority: 10, payload: big })).status], [413]);
    assert.deepEqual((await post("/v1/push", { handle, priority: 7, payload: { aps: {} } })).body, { error: "bad-priority" });
    assert.deepEqual((await post("/v1/push", { handle, priority: 10, payload: [] })).body, { error: "bad-payload" });
    assert.deepEqual((await post("/v1/push", { handle, priority: 10, payload: { aps: {} }, collapseId: "x".repeat(65) })).body, { error: "bad-collapse-id" });
    assert.deepEqual((await post("/v1/push", { handle, priority: 10, payload: { aps: {} }, expiration: -1 })).body, { error: "bad-expiration" });
    assert.deepEqual((await post("/v1/push", "{not json")).body, { error: "bad-json" });
    assert.deepEqual((await post("/v1/push", { handle: "h1.nope.nope", priority: 10, payload: { aps: {} } })).body, { error: "bad-handle" });
    const old = sealHandle(p.secret, p.phone, { kind: "alert", token: TOKEN, env: "production", until: Math.floor(clock / 1000) - 1 });
    const r = await post("/v1/push", { handle: old, priority: 10, payload: { aps: {} } });
    assert.deepEqual([r.status, r.body], [410, { error: "expired" }]);
    assert.equal(apple.seen.length, n, "none of them reached Apple");
  });

  it("says when Apple has let a token go, and asks Apple again with a new token once", async () => {
    const p = await phone();
    const handle = sealHandle(p.secret, p.phone, { kind: "alert", token: TOKEN, env: "production", until: until() });
    answers = () => ({ status: 410, body: { reason: "Unregistered" } });
    assert.deepEqual((await post("/v1/push", { handle, priority: 10, payload: { aps: {} } })).body, { sent: false, gone: true });
    let asked = 0;
    answers = () => (++asked === 1 ? { status: 403, body: { reason: "ExpiredProviderToken" } } : { status: 200 });
    const before = apple.seen.length;
    clock += 1000;
    const r = await post("/v1/push", { handle, priority: 10, payload: { aps: {} } });
    assert.deepEqual(r.body, { sent: true });
    assert.equal(apple.seen.length - before, 2);
    assert.notEqual(apple.seen.at(-1)!.headers.authorization, apple.seen.at(-2)!.headers.authorization);
    answers = () => ({ status: 500, body: { reason: "InternalServerError" } });
    const failed = await post("/v1/push", { handle, priority: 10, payload: { aps: {} } });
    assert.deepEqual([failed.status, failed.body], [502, { sent: false, reason: "InternalServerError" }]);
    answers = () => ({ status: 200 });
  });

  it("gives a phone's permission up, and remembers that over a restart", async () => {
    const p = await phone();
    const handle = sealHandle(p.secret, p.phone, { kind: "alert", token: TOKEN, env: "production", until: until() });
    assert.deepEqual((await post("/v1/phones/revoke", { phone: p.phone, proof: revokeProof(Buffer.alloc(32), p.phone).toString("base64url") })).body, { error: "bad-proof" });
    assert.equal((await post("/v1/phones/revoke", { phone: p.phone, proof: revokeProof(p.secret, p.phone).toString("base64url") })).status, 204);
    const r = await post("/v1/push", { handle, priority: 10, payload: { aps: {} } });
    assert.deepEqual([r.status, r.body], [410, { error: "revoked" }]);
    const file = join(stateDir, "revoked.json");
    assert.equal(statSync(file).mode & 0o777, 0o600);
    assert.ok(Object.keys(JSON.parse(readFileSync(file, "utf8")) as object).includes(p.phone));
    assert.ok(new Revoked(stateDir, () => clock).has(p.phone));
    // Kept bounded: past the most, a permission is not given up (it expires).
    const few = new Revoked(null, () => clock, 1);
    few.add("1x");
    assert.ok(few.full);
    assert.ok(!new Revoked(stateDir, () => clock + HANDLE_MAX_S * 1000 + 1).has(p.phone), "let go once no handle could last");
  });

  it("limits how often a caller asks", async () => {
    const p = await phone("198.51.100.7");
    const handle = sealHandle(p.secret, p.phone, { kind: "alert", token: TOKEN, env: "production", until: until() });
    const codes: number[] = [];
    for (let i = 0; i < 5; i++) codes.push((await post("/v1/push", { handle, priority: 10, payload: { aps: {} } })).status);
    assert.deepEqual(codes, [200, 200, 200, 200, 429]);
    for (let i = 0; i < 2; i++) await phone("198.51.100.8");
    const third = await phone("198.51.100.8");
    assert.ok(third.phone);
    const r = await post("/v1/phones", {}, { "x-forwarded-for": "198.51.100.8" });
    assert.equal(r.status, 429);
    assert.ok(Number(r.headers.get("retry-after")) >= 1);
  });

  it("without Apple's key, gives permissions but pushes nothing", async () => {
    const r = relay({ ...options, apns: null });
    const server = createServer(r.handle);
    await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
    const at = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
    try {
      const made = await (await fetch(`${at}/v1/phones`, { method: "POST" })).json() as { phone: string; secret: string };
      const handle = sealHandle(Buffer.from(made.secret, "base64url"), made.phone, { kind: "alert", token: TOKEN, env: "production", until: until() });
      const res = await fetch(`${at}/v1/push`, { method: "POST", body: JSON.stringify({ handle, priority: 10, payload: { aps: {} } }) });
      assert.deepEqual([res.status, await res.json()], [503, { error: "no-apns-key" }]);
      assert.match(r.counts() ?? "", /phones:new=1 refused:no-apns-key=1/);
      assert.equal(r.counts(), null);
    } finally {
      await new Promise((done) => server.close(done));
    }
  });
});

describe("HTTPS of its own (no domain name)", () => {
  const dir = mkdtempSync(join(tmpdir(), "relay-tls-"));
  const cert = join(dir, "cert.pem"), key = join(dir, "key.pem"), otherKey = join(dir, "other.pem");
  before(() => {
    const run = (...args: string[]) => execFileSync("openssl", args, { stdio: ["ignore", "ignore", "pipe"] });
    run("ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", key);
    run("ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", otherKey);
    run("req", "-new", "-x509", "-key", key, "-out", cert, "-days", "30", "-sha256", "-subj", "/CN=AgentSwitch push relay");
  });
  after(() => rmSync(dir, { recursive: true, force: true }));

  it("is HTTP without a certificate, HTTPS with one, and says its fingerprint", async () => {
    assert.equal(listener({}, () => {}).fingerprint, null);
    assert.throws(() => listener({ TLS_CERT_FILE: cert }, () => {}), /go together/);
    assert.throws(() => listener({ TLS_CERT_FILE: cert, TLS_KEY_FILE: otherKey }, () => {}), /not the key/);
    const r = relay({ secrets, topic: "com.agentswitch.ios", apns: null, revoked: new Revoked(null), trustProxy: false, version: "t" });
    const { server, fingerprint } = listener({ TLS_CERT_FILE: cert, TLS_KEY_FILE: key }, r.handle);
    const der = new X509Certificate(readFileSync(cert)).raw;
    assert.equal(fingerprint, createHash("sha256").update(der).digest("hex"));
    await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
    const port = (server.address() as AddressInfo).port;
    try {
      // What a Mac does: no authority asked, the certificate's own fingerprint compared.
      const shown = await new Promise<string>((done, fail) => {
        const socket = tlsConnect({ host: "127.0.0.1", port, rejectUnauthorized: false }, () => {
          done(createHash("sha256").update(socket.getPeerX509Certificate()!.raw).digest("hex"));
          socket.end();
        });
        socket.on("error", fail);
      });
      assert.equal(shown, fingerprint);
      const health = await new Promise<{ status: number; body: string }>((done, fail) => {
        const req = httpsRequest({ host: "127.0.0.1", port, path: "/v1/health", ca: readFileSync(cert), checkServerIdentity: () => undefined }, (res) => {
          let body = "";
          res.on("data", (c) => { body += c; });
          res.on("end", () => done({ status: res.statusCode ?? 0, body }));
        });
        req.on("error", fail);
        req.end();
      });
      assert.equal(health.status, 200);
      assert.equal((JSON.parse(health.body) as { ok: boolean }).ok, true);
    } finally {
      await new Promise((done) => server.close(done));
    }
  });
});
