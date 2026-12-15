/** Pushing to the paired iPhones through a relay (docs/push-v0.md): what a push says sealed for the phone alone, in
 *  the formats the phone and the relay check too (vectors.json); how this Mac pushes, set on it alone; what each phone
 *  told, sealed at rest; and what is pushed when — against a stand-in of the relay. */

import { createCipheriv, randomBytes } from "node:crypto";
import { mkdirSync, mkdtempSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { createServer as createHttpsServer } from "node:https";
import { createServer as createNetServer, type AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { inflateRawSync } from "node:zlib";
import { Hono } from "hono";
import { afterEach, describe, expect, it } from "vitest";
import type { LiveEnd, LiveRow, LiveSnapshot } from "../src/api/live.js";
import { mountPush } from "../src/api/push.js";
import { probeRelay } from "../src/push/relayTls.js";
import { ensureTls } from "../src/remote/tls.js";
import { markRemote } from "../src/core/caller.js";
import { ALERT_GAP_MS, BURST, MESSAGE_MS, Pusher, QUIET_MS, REFILL_MS, REFRESH_MS, relaySend, type PushRooms, type RelayAnswer } from "../src/push/pusher.js";
import { kidOf, openEnvelope, opaque, seal, type Envelope } from "../src/push/seal.js";
import { PushSettings, PushSettingsError, relayAddress } from "../src/push/settings.js";
import { FRONT_MS, PushTargets, type Sealer } from "../src/push/targets.js";
import type { Message } from "../src/rooms/store.js";
import { remoteAllowed } from "../src/remote/routes.js";
import { openValue, sealValue } from "../src/vault/seal.js";

const home = () => mkdtempSync(join(tmpdir(), "agentswitch-push-"));
const VAULT = Buffer.alloc(32, 7);
const sealer: Sealer = { seal: (t) => sealValue(VAULT, t, "push-target"), open: (t) => openValue([VAULT], t, "push-target") };
const RELAY = "https://push.example.com";
const PIN = "ab".repeat(32);
const PHONE_KEY = Buffer.alloc(32, 9);
/** A handle made with another permit than `handle`'s. */
const ofNewPermit = (n: number) => `h1.2${"C".repeat(22)}.${String(n).padStart(2, "0")}${"B".repeat(60)}`;
const handle = (n: number) => `h1.1${"A".repeat(22)}.${String(n).padStart(2, "0")}${"B".repeat(60)}`;

const closers: (() => void)[] = [];
afterEach(() => { for (const c of closers.splice(0)) c(); });

const targetsAt = (dbPath = ":memory:", s: Sealer | null = sealer, now?: () => number) => {
  const t = new PushTargets({ dbPath, sealer: s, log: () => {}, ...(now ? { now } : {}) });
  closers.push(() => t.close());
  return t;
};

describe("sealed for the phone alone", () => {
  const v = JSON.parse(readFileSync(new URL("../../ios-app/Tests/Fixtures/push/vectors.json", import.meta.url), "utf8")) as {
    e2e: { cases: { key: string; kid: string; purpose: "live" | "alert"; nonce: string; json: string; deflated: string; sealed: string; envelope: Envelope }[] };
  };

  it("as the formats shared with the phone have it", () => {
    for (const c of v.e2e.cases) {
      const key = Buffer.from(c.key, "base64"), nonce = Buffer.from(c.nonce, "base64");
      expect(kidOf(key)).toBe(c.kid);
      // The sealing, byte for byte, over the samples' own DEFLATE: what DEFLATE makes of the JSON is zlib's and differs
      // between its versions (CI's node 24 and this Mac's 26 made other bytes, 2026-12-14, v1.5.13), any of them
      // inflating to the same JSON — which is all the phone needs.
      const cipher = createCipheriv("aes-256-gcm", key, nonce);
      cipher.setAAD(Buffer.from(`agentswitch.push.v1.${c.purpose}`, "utf8"));
      const sealed = Buffer.concat([cipher.update(Buffer.from(c.deflated, "base64")), cipher.final()]);
      expect(Buffer.concat([nonce, sealed, cipher.getAuthTag()]).toString("base64")).toBe(c.envelope.s);
      expect(inflateRawSync(Buffer.from(c.deflated, "base64")).toString("utf8")).toBe(c.json);
      expect(openEnvelope([key], c.envelope, c.purpose)).toBe(c.json);
      // This service's own sealing: the samples' form, and what the phone opens is the JSON.
      const mine = seal(key, c.purpose, c.json, nonce);
      expect({ v: mine.v, k: mine.k }).toEqual({ v: c.envelope.v, k: c.envelope.k });
      expect(openEnvelope([key], mine, c.purpose)).toBe(c.json);
    }
  });

  it("opened only with its key, for what it was sealed for", () => {
    const e = seal(PHONE_KEY, "live", "{\"rows\":[]}");
    expect(openEnvelope([PHONE_KEY], e, "alert")).toBeNull();
    expect(openEnvelope([Buffer.alloc(32, 1)], e, "live")).toBeNull();
    expect(openEnvelope([Buffer.alloc(32, 1), PHONE_KEY], e, "live")).toBe("{\"rows\":[]}");
    expect(seal(PHONE_KEY, "live", "x").s).not.toBe(seal(PHONE_KEY, "live", "x").s);
    expect(opaque(PHONE_KEY, "thread.t1")).toMatch(/^[0-9a-f]{16}$/);
    expect(opaque(PHONE_KEY, "thread.t1")).not.toBe(opaque(Buffer.alloc(32, 1), "thread.t1"));
  });
});

describe("how this Mac pushes", () => {
  it("only through a relay at an https address, kept while off", () => {
    const h = home();
    const s = new PushSettings(h, () => {});
    expect(s.get()).toEqual({ mode: "phone", relay: null, pin: null });
    expect(() => s.set({ mode: "relay" })).toThrow(PushSettingsError);
    for (const bad of ["http://push.example.com", "ftp://x", "not a url", "https://u:p@push.example.com", "https://push.example.com/?a=1", "https://push.example.com#x"]) {
      expect(() => relayAddress(bad)).toThrow(PushSettingsError);
    }
    expect(relayAddress(" https://push.example.com/relay/ ")).toBe("https://push.example.com/relay");
    expect(relayAddress("http://127.0.0.1:8787")).toBe("http://127.0.0.1:8787");
    const told: string[] = [];
    s.watch((now, was) => told.push(`${was.mode}:${was.relay}→${now.mode}:${now.relay}`));
    s.set({ mode: "relay", relay: `${RELAY}/` });
    s.set({ mode: "phone" });
    expect(s.get()).toEqual({ mode: "phone", relay: RELAY, pin: null });
    expect(new PushSettings(h).get()).toEqual({ mode: "phone", relay: RELAY, pin: null });
    expect(statSync(join(h, "push.json")).mode & 0o777).toBe(0o600);
    expect(told).toEqual([`phone:null→relay:${RELAY}`, `relay:${RELAY}→phone:${RELAY}`]);
  });

  it("a choice that could not be written down is not taken up (review #1615)", () => {
    const h = home();
    const s = new PushSettings(h, () => {});
    const told: string[] = [];
    s.watch((now) => told.push(now.mode));
    mkdirSync(join(h, `push.json.${process.pid}.tmp`), { recursive: true });
    expect(() => s.set({ mode: "relay", relay: RELAY })).toThrow();
    expect(s.get()).toEqual({ mode: "phone", relay: null, pin: null });
    expect(told).toEqual([]);
  });

  it("a relay's own certificate is kept with it: past a restart, while off, not for another relay (#1720)", () => {
    const h = home();
    const s = new PushSettings(h, () => {});
    expect(() => s.set({ mode: "relay", relay: RELAY, pin: "AB" })).toThrow(PushSettingsError);
    s.set({ mode: "relay", relay: RELAY, pin: PIN });
    expect(new PushSettings(h).get()).toEqual({ mode: "relay", relay: RELAY, pin: PIN });
    s.set({ mode: "phone" });
    expect(s.get()).toEqual({ mode: "phone", relay: RELAY, pin: PIN });
    s.set({ mode: "phone", relay: `${RELAY}/` });
    expect(s.get().pin).toBe(PIN);
    s.set({ mode: "phone", relay: "https://other.example.com" });
    expect(new PushSettings(h).get()).toEqual({ mode: "phone", relay: "https://other.example.com", pin: null });
    // One that is not a fingerprint, read back: none.
    writeFileSync(join(h, "push.json"), JSON.stringify({ mode: "relay", relay: RELAY, pin: "nope" }));
    expect(new PushSettings(h).get()).toEqual({ mode: "relay", relay: RELAY, pin: null });
  });
});

describe("what each phone told", () => {
  it("a field left out stays, null clears, handles for another relay go", () => {
    const t = targetsAt();
    t.register("p1", { key: { id: kidOf(PHONE_KEY), secret: PHONE_KEY }, relay: RELAY, alert: handle(1), activity: { id: "a1", handle: handle(2) }, look: { classic: true }, alerts: { mentions: false } });
    t.register("p1", { start: handle(3) });
    let p = t.get("p1")!;
    expect([p.alert, p.start, p.activity, p.look, p.alerts, p.key?.secret.equals(PHONE_KEY)]).toEqual([handle(1), handle(3), { id: "a1", handle: handle(2) }, { classic: true }, { mentions: false }, true]);
    t.register("p1", { activity: null });
    expect(t.get("p1")!.activity).toBeNull();
    t.register("p1", { relay: "https://other.example.com", alert: handle(4) });
    p = t.get("p1")!;
    expect([p.relay, p.alert, p.start]).toEqual(["https://other.example.com", handle(4), null]);
    t.relayIs(RELAY);
    expect(t.get("p1")!.alert).toBeNull();
    expect(t.get("p1")!.key).not.toBeNull();
    t.register("p1", { relay: RELAY, alert: handle(5) });
    // Only the handle a push went with: one registered since stays (review #1609).
    expect(t.drop("p1", "alert", handle(9))).toBe(false);
    expect(t.get("p1")!.alert).toBe(handle(5));
    expect(t.drop("p1", "alert", handle(5))).toBe(true);
    expect(t.get("p1")!.alert).toBeNull();
    t.noted("p1", { error: "x" });
    t.noted("p1", { at: 5 });
    expect([t.get("p1")!.lastPushAt, t.get("p1")!.lastError]).toEqual([5, null]);
    t.forget("p1");
    expect(t.get("p1")).toBeNull();
  });

  it("the key and handles sealed with the vault's key; without a vault, in memory only", () => {
    const db = join(home(), "agentswitch.db");
    const t = targetsAt(db);
    t.register("p1", { key: { id: kidOf(PHONE_KEY), secret: PHONE_KEY }, relay: RELAY, alert: handle(1) });
    const raw = new DatabaseSync(db);
    const row = JSON.stringify(raw.prepare("SELECT * FROM push_targets").all());
    raw.close();
    expect(row).not.toContain(handle(1));
    expect(row).not.toContain(PHONE_KEY.toString("base64"));
    expect(targetsAt(db).get("p1")!.alert).toBe(handle(1));
    // Another vault key: as if never told (the phone tells again).
    expect(targetsAt(db, { seal: sealer.seal, open: (x) => openValue([Buffer.alloc(32, 1)], x, "push-target") }).get("p1")!.key).toBeNull();
    const bare = join(home(), "agentswitch.db");
    targetsAt(bare, null).register("p1", { relay: RELAY, alert: handle(1) });
    expect(targetsAt(bare, null).get("p1")!.alert).toBeNull();
  });
});

describe("the routes", () => {
  function app(o: { mode?: "phone" | "relay"; names?: Record<string, string>; probe?: (relay: string) => Promise<string | null> } = {}) {
    const settings = new PushSettings(home(), () => {});
    if (o.mode === "relay") settings.set({ mode: "relay", relay: RELAY });
    const targets = targetsAt();
    const api = new Hono();
    const probe = o.probe ?? (async () => null);
    mountPush(api, { push: { settings, targets, probe, deviceName: (id: string) => (o.names ?? { p1: "iPhone" })[id] ?? null } } as never);
    const call = async (method: string, path: string, body?: unknown, from?: { deviceId: string; platform: string }) => {
      // A stream: words that come in when it is told to.
      const sent = body instanceof ReadableStream ? { body, duplex: "half" } : { body: JSON.stringify(body) };
      const res = await api.request(path, { method, ...(body ? { headers: { "content-type": "application/json" }, ...sent } : {}) } as RequestInit, from ? markRemote(undefined, from) : undefined);
      return { status: res.status, json: res.status === 204 ? null : (await res.json()) as Record<string, unknown> };
    };
    return { call, settings, targets };
  }
  const phone = { deviceId: "p1", platform: "ios" };
  const key = { id: kidOf(PHONE_KEY), secret: PHONE_KEY.toString("base64") };

  it("the settings: on this Mac alone; why not, in words", async () => {
    const { call } = app();
    expect(remoteAllowed("GET", "/push/settings")).toBe(false);
    expect(remoteAllowed("PUT", "/push/settings")).toBe(false);
    expect((await call("GET", "/push/settings", undefined, phone)).status).toBe(403);
    expect((await call("PUT", "/push/settings", { mode: "phone" }, phone)).status).toBe(403);
    expect((await call("GET", "/push/settings")).json).toEqual({ mode: "phone", relay: null, pin: null, phones: [] });
    const bad = await call("PUT", "/push/settings", { mode: "relay", relay: "http://push.example.com" });
    expect([bad.status, bad.json!.error]).toEqual([400, "中转服务器地址必须以 https:// 开头（只有本机调试可以用 http://）"]);
    expect((await call("PUT", "/push/settings", { mode: "relay", relay: RELAY })).status).toBe(204);
    expect((await call("PUT", "/push/settings", { mode: "phone" })).status).toBe(204);
    expect((await call("GET", "/push/settings")).json).toEqual({ mode: "phone", relay: RELAY, pin: null, phones: [] });
  });

  it("a paired iPhone gives its key, then handles for this Mac's relay, and hears how this Mac pushes; nobody else", async () => {
    const { call, settings, targets } = app({ mode: "relay" });
    expect(remoteAllowed("POST", "/push/register")).toBe(true);
    expect((await call("POST", "/push/register", { key })).status).toBe(403);
    expect((await call("POST", "/push/register", { key }, { deviceId: "n1", platform: "macos" })).status).toBe(403);
    expect((await call("POST", "/push/register", { key: { ...key, id: "00000000" } }, phone)).status).toBe(400);
    expect((await call("POST", "/push/register", { alert: "zz" }, phone)).status).toBe(400);
    expect((await call("POST", "/push/register", { key, look: { classic: true } }, phone)).json).toEqual({ mode: "relay", relay: RELAY, pushing: false, card: null, relayPin: null, results: true });
    const wrong = await call("POST", "/push/register", { relay: "https://other.example.com", alert: handle(1) }, phone);
    expect([wrong.status, wrong.json!.relay, wrong.json!.relayPin]).toEqual([409, RELAY, null]);
    expect((await call("POST", "/push/register", { alert: handle(1) }, phone)).status).toBe(409);
    // A card's handles alone push no notification: the phone keeps telling its own (review #1613).
    expect((await call("POST", "/push/register", { relay: RELAY, activity: { id: "a0", handle: handle(2) } }, phone)).json).toEqual({ mode: "relay", relay: RELAY, pushing: false, card: "a0", relayPin: null, results: true });
    expect((await call("POST", "/push/register", { relay: `${RELAY}/`, alert: handle(1), activity: { id: "a1", handle: handle(2) } }, phone)).json).toEqual({ mode: "relay", relay: RELAY, pushing: true, card: "a1", relayPin: null, results: true });
    expect(targets.get("p1")!.look).toEqual({ classic: true });
    expect((await call("GET", "/push/settings")).json).toEqual({ mode: "relay", relay: RELAY, pin: null, phones: [{ device: "p1", name: "iPhone", pushing: true }] });
    // One kept by a service of before, shown with no 。 (review #1850).
    targets.noted("p1", { error: "推送许可过期了，等手机重新登记。" });
    expect(((await call("GET", "/push/settings")).json!.phones as { lastError?: string }[])[0]!.lastError).toBe("推送许可过期了，等手机重新登记");
    targets.noted("p1", { at: 9 });
    settings.set({ mode: "phone" });
    expect((await call("POST", "/push/register", {}, phone)).json).toEqual({ mode: "phone", relay: null, pushing: false, card: null, relayPin: null, results: true });
  });

  it("`alerts.quiet` from a phone of 1.5.19 is taken and let be, not answered: the island rings as the phone is set (user #2223, #2235); anything else there refused, as before", async () => {
    const { call, targets } = app({ mode: "relay" });
    const told = await call("POST", "/push/register", { key, alerts: { mentions: false, quiet: true } }, phone);
    expect([told.status, "quiet" in told.json!]).toEqual([200, false]);
    expect(targets.get("p1")!.alerts).toEqual({ mentions: false });
    expect((await call("POST", "/push/register", { alerts: { needsYou: true } }, phone)).status).toBe(200);
    expect(targets.get("p1")!.alerts).toEqual({ needsYou: true });
    expect((await call("POST", "/push/register", { alerts: { quiet: "yes" } }, phone)).status).toBe(400);
    expect((await call("POST", "/push/register", { alerts: { loud: true } }, phone)).status).toBe(400);
    expect(targets.get("p1")!.alerts).toEqual({ needsYou: true });
  });

  it("a paired iPhone says its app is in front or behind: held a minute, cleared at once; nobody else (user #2235)", async () => {
    let now = 1_765_400_000_000;
    const settings = new PushSettings(home(), () => {});
    settings.set({ mode: "relay", relay: RELAY });
    const targets = targetsAt(":memory:", sealer, () => now);
    const api = new Hono();
    mountPush(api, { push: { settings, targets, probe: async () => null, deviceName: () => "iPhone" } } as never);
    const call = async (body: unknown, from?: { deviceId: string; platform: string }) =>
      (await api.request("/push/front", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) }, from ? markRemote(undefined, from) : undefined)).status;
    expect(remoteAllowed("POST", "/push/front")).toBe(true);
    expect(await call({ front: true })).toBe(403);
    expect(await call({ front: true }, { deviceId: "n1", platform: "macos" })).toBe(403);
    expect(await call({ front: "yes" }, phone)).toBe(400);
    expect(await call({ front: true, extra: 1 }, phone)).toBe(400);
    expect(targets.inFront("p1")).toBe(false);
    expect(await call({ front: true }, phone)).toBe(204);
    expect([targets.inFront("p1"), targets.inFront("p2")]).toEqual([true, false]);
    now += FRONT_MS - 1;
    expect(targets.inFront("p1")).toBe(true);
    now += 1;
    expect(targets.inFront("p1")).toBe(false);
    expect(await call({ front: true }, phone)).toBe(204);
    expect(await call({ front: false }, phone)).toBe(204);
    expect(targets.inFront("p1")).toBe(false);
    // Unpaired: nothing kept.
    expect(await call({ front: true }, phone)).toBe(204);
    targets.forget("p1");
    expect(targets.inFront("p1")).toBe(false);
  });

  it("a save whose relay answered after a later save began is not taken: the later one stands (review #1783)", async () => {
    const waiting: ((pin: string | null) => void)[] = [];
    const { call, settings } = app({ probe: () => new Promise((done) => waiting.push(done)) });
    // ① On, then off while it waits: off.
    const on = call("PUT", "/push/settings", { mode: "relay", relay: RELAY });
    await new Promise((r) => setTimeout(r, 0));
    expect((await call("PUT", "/push/settings", { mode: "phone" })).status).toBe(204);
    waiting.shift()!(PIN);
    expect((await on).status).toBe(409);
    expect(settings.get()).toEqual({ mode: "phone", relay: null, pin: null });
    // ② A, then B: B, with B's certificate.
    const a = call("PUT", "/push/settings", { mode: "relay", relay: "https://a.example.com" });
    await new Promise((r) => setTimeout(r, 0));
    const b = call("PUT", "/push/settings", { mode: "relay", relay: "https://b.example.com" });
    await new Promise((r) => setTimeout(r, 0));
    waiting.shift()!("aa".repeat(32));
    waiting.shift()!("bb".repeat(32));
    expect([(await a).status, (await b).status]).toEqual([409, 204]);
    expect(settings.get()).toEqual({ mode: "relay", relay: "https://b.example.com", pin: "bb".repeat(32) });
    // ③ The kept one turned on, another saved off meanwhile: the other, with no certificate of the first.
    expect((await call("PUT", "/push/settings", { mode: "phone" })).status).toBe(204);
    const kept = call("PUT", "/push/settings", { mode: "relay" });
    await new Promise((r) => setTimeout(r, 0));
    expect((await call("PUT", "/push/settings", { mode: "phone", relay: "https://c.example.com" })).status).toBe(204);
    waiting.shift()!("bb".repeat(32));
    expect((await kept).status).toBe(409);
    expect(settings.get()).toEqual({ mode: "phone", relay: "https://c.example.com", pin: null });
    // ④ One whose words came after a later one was saved (review #1813): not taken, its relay not asked.
    let send!: (words: string) => void;
    const slow = new ReadableStream<Uint8Array>({ start: (to) => { send = (words) => { to.enqueue(new TextEncoder().encode(words)); to.close(); }; } });
    const first = call("PUT", "/push/settings", slow);
    await new Promise((r) => setTimeout(r, 0));
    expect((await call("PUT", "/push/settings", { mode: "phone", relay: "https://d.example.com" })).status).toBe(204);
    send(JSON.stringify({ mode: "relay", relay: "https://e.example.com" }));
    expect((await first).status).toBe(409);
    expect(waiting).toHaveLength(0);
    expect(settings.get()).toEqual({ mode: "phone", relay: "https://d.example.com", pin: null });
    // ⑤ A later one asked for wrongly changes nothing: the one before it stands.
    const asked = call("PUT", "/push/settings", { mode: "relay", relay: "https://f.example.com" });
    await new Promise((r) => setTimeout(r, 0));
    expect((await call("PUT", "/push/settings", { mode: "nope" })).status).toBe(400);
    // Nor one whose address is wrong, or that turns the relay on with none (review #1830).
    expect((await call("PUT", "/push/settings", { mode: "relay", relay: "ftp://g.example.com" })).status).toBe(400);
    waiting.shift()!(null);
    expect((await asked).status).toBe(204);
    expect(settings.get()).toEqual({ mode: "relay", relay: "https://f.example.com", pin: null });
    const fresh = app({ probe: () => new Promise((done) => waiting.push(done)) });
    const firstOn = fresh.call("PUT", "/push/settings", { mode: "relay", relay: "https://h.example.com" });
    await new Promise((r) => setTimeout(r, 0));
    expect((await fresh.call("PUT", "/push/settings", { mode: "relay" })).status).toBe(400);
    waiting.shift()!(null);
    expect((await firstOn).status).toBe(204);
    expect(fresh.settings.get()).toEqual({ mode: "relay", relay: "https://h.example.com", pin: null });
  });

  it("a relay with a certificate of its own: what it shows when saved is kept, and told the phones (#1720)", async () => {
    let shows: string | null | Error = PIN;
    const probed: string[] = [];
    const { call, settings } = app({ probe: async (relay) => { probed.push(relay); if (shows instanceof Error) throw shows; return shows; } });
    // Off: not asked.
    expect((await call("PUT", "/push/settings", { mode: "phone", relay: RELAY })).status).toBe(204);
    expect(probed).toEqual([]);
    expect((await call("PUT", "/push/settings", { mode: "relay" })).status).toBe(204);
    expect(probed).toEqual([RELAY]);
    expect((await call("GET", "/push/settings")).json).toMatchObject({ mode: "relay", relay: RELAY, pin: PIN });
    expect((await call("POST", "/push/register", { key }, phone)).json).toEqual({ mode: "relay", relay: RELAY, pushing: false, card: null, relayPin: PIN, results: true });
    const wrong = await call("POST", "/push/register", { relay: "https://other.example.com", alert: handle(1) }, phone);
    expect([wrong.status, wrong.json!.relay, wrong.json!.relayPin]).toEqual([409, RELAY, PIN]);
    // Out of reach: nothing saved, said why.
    shows = new Error("connect ECONNREFUSED");
    const failed = await call("PUT", "/push/settings", { mode: "relay", relay: "https://other.example.com" });
    expect([failed.status, failed.json!.error]).toEqual([502, "连不上中转服务器（connect ECONNREFUSED），没有保存"]);
    expect(settings.get()).toEqual({ mode: "relay", relay: RELAY, pin: PIN });
    // Saved again, a certificate the system trusts now: none kept, none told.
    shows = null;
    expect((await call("PUT", "/push/settings", { mode: "relay", relay: RELAY })).status).toBe(204);
    expect(settings.get().pin).toBeNull();
    expect((await call("POST", "/push/register", {}, phone)).json).toEqual({ mode: "relay", relay: RELAY, pushing: false, card: null, relayPin: null, results: true });
    // Off with its certificate: the phone is not told one; a 409 says the relay kept, with its certificate.
    shows = PIN;
    expect((await call("PUT", "/push/settings", { mode: "relay" })).status).toBe(204);
    expect((await call("PUT", "/push/settings", { mode: "phone" })).status).toBe(204);
    expect((await call("POST", "/push/register", {}, phone)).json).toEqual({ mode: "phone", relay: null, pushing: false, card: null, relayPin: null, results: true });
    expect((await call("POST", "/push/register", { relay: "https://other.example.com", alert: handle(1) }, phone)).json).toMatchObject({ relay: RELAY, relayPin: PIN });
  });
});

describe("a new permit", () => {
  it("a handle the relay did not take: the phone hears to get a new permit, until it registers handles again (review #1615)", async () => {
    const settings = new PushSettings(home(), () => {});
    settings.set({ mode: "relay", relay: RELAY });
    const targets = targetsAt();
    const api = new Hono();
    mountPush(api, { push: { settings, targets, deviceName: () => "iPhone" } } as never);
    const register = async (body: unknown) => (await api.request("/push/register", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) }, markRemote(undefined, { deviceId: "p1", platform: "ios" }))).json();
    await register({ key: { id: kidOf(PHONE_KEY), secret: PHONE_KEY.toString("base64") }, relay: RELAY, alert: handle(1), activity: { id: "a1", handle: handle(2) } });
    targets.drop("p1", "activity", handle(2));
    expect(await register({})).toEqual({ mode: "relay", relay: RELAY, pushing: true, card: null, relayPin: null, results: true });
    targets.drop("p1", "alert", handle(1), { newPermit: true });
    expect(await register({ look: { classic: true } })).toEqual({ mode: "relay", relay: RELAY, pushing: false, card: null, relayPin: null, results: true, newPermit: true });
    // A handle of the permit refused (the refusal came between the two steps): told again (review #1653), and not taken
    // — not pushed with, nor counted as pushing (#1672).
    expect(await register({ relay: RELAY, alert: handle(5) })).toEqual({ mode: "relay", relay: RELAY, pushing: false, card: null, relayPin: null, results: true, newPermit: true });
    expect(targets.get("p1")!.alert).toBeNull();
    expect(await register({ relay: RELAY, alert: ofNewPermit(6) })).toEqual({ mode: "relay", relay: RELAY, pushing: true, card: null, relayPin: null, results: true });
  });

  it("without a vault: what a phone told is kept here only once its row is written (review #1674)", () => {
    const db = join(home(), "agentswitch.db");
    const t = targetsAt(db, null);
    t.register("p1", { key: { id: kidOf(PHONE_KEY), secret: PHONE_KEY }, relay: RELAY, alert: handle(1) });
    t.drop("p1", "alert", handle(1), { newPermit: true });
    const generation = t.get("p1")!.generation;
    const raw = new DatabaseSync(db);
    raw.exec("CREATE TRIGGER no BEFORE UPDATE ON push_targets BEGIN SELECT RAISE(ABORT, 'disk full'); END");
    const NEW_KEY = Buffer.alloc(32, 4);
    expect(() => t.register("p1", { key: { id: kidOf(NEW_KEY), secret: NEW_KEY }, alert: ofNewPermit(6) })).toThrow("disk full");
    expect(t.get("p1")).toMatchObject({ key: { id: kidOf(PHONE_KEY) }, alert: null, newPermit: true, generation });
    expect(() => t.relayIs("https://other.example.com")).toThrow("disk full");
    expect(t.get("p1")).toMatchObject({ relay: RELAY, newPermit: true, generation });
    raw.exec("DROP TRIGGER no");
    raw.close();
  });

  it("kept with the handles: past a restart, and not let go by a registration that could not be written (review #1654)", () => {
    let broken = false;
    const failing: Sealer = { seal: (x) => { if (broken) throw new Error("disk full"); return sealer.seal(x); }, open: sealer.open };
    const db = join(home(), "agentswitch.db");
    const t = targetsAt(db, failing);
    t.register("p1", { key: { id: kidOf(PHONE_KEY), secret: PHONE_KEY }, relay: RELAY, alert: handle(1) });
    t.drop("p1", "alert", handle(1), { newPermit: true });
    expect(targetsAt(db, failing).get("p1")!.newPermit).toBe(true);
    broken = true;
    expect(() => t.register("p1", { relay: RELAY, alert: ofNewPermit(6) })).toThrow("disk full");
    broken = false;
    expect(t.register("p1", { look: { classic: true } }).newPermit).toBe(true);
    // Another relay: its permit is another anyway.
    expect(t.register("p1", { relay: "https://other.example.com" }).newPermit).toBe(false);
  });
});

describe("what is pushed when", () => {
  const row = (id: string, o: Partial<LiveRow> = {}): LiveRow => ({ id, kind: "terminal", title: `term ${id}`, step: "运行 npm test", doing: "Run", model: "Claude Code", agent: "claude-code", startedAt: 1_765_400_000_000, needsYou: false, ask: null, ...o });
  const waiting = (id: string, ask = "p1"): LiveRow => row(id, { needsYou: true, step: "Bash: rm -rf build", doing: "Allow?", ask: { kind: "permission", id: ask } as unknown as LiveRow["ask"] });

  function world(o: { mode?: "phone" | "relay"; handles?: { alert?: boolean; start?: boolean; activity?: boolean }; answer?: (request: Record<string, unknown>) => RelayAnswer | Promise<RelayAnswer>; mac?: string; pin?: string; rooms?: boolean } = {}) {
    let now = 1_765_400_000_000;
    let rows: LiveRow[] = [];
    let ended: LiveEnd[] = [];
    const messages = new Map<string, Message[]>([["r1", []], ["r2", []]]);
    const names: Record<string, string> = { r1: "开发组", r2: "测试组" };
    const settings = new PushSettings(home(), () => {});
    settings.set({ mode: o.mode ?? "relay", relay: RELAY, ...(o.pin ? { pin: o.pin } : {}) });
    const targets = targetsAt(":memory:", sealer, () => now);
    const h = o.handles ?? { alert: true, activity: true };
    targets.register("p1", {
      key: { id: kidOf(PHONE_KEY), secret: PHONE_KEY }, relay: RELAY,
      alert: h.alert ? handle(1) : null, start: h.start ? handle(3) : null, activity: h.activity ? { id: "a1", handle: handle(2) } : null,
    });
    const sent: Record<string, unknown>[] = [];
    const relays: string[] = [];
    const pins: (string | null)[] = [];
    const rooms: PushRooms = {
      list: () => [...messages.keys()].map((id) => ({ id, name: names[id]! })),
      messages: (id, q) => { const all = messages.get(id) ?? []; return q.after === undefined ? all.slice(-(q.limit ?? all.length)) : all.filter((m) => m.seq > q.after!).slice(0, q.limit); },
      forYou: (_id, m) => m.from !== "you" && m.to.includes("you"),
    };
    // `rooms`: each room in GET /live as well, its last message the last said — while one from others is not read.
    const readSeq = new Map<string, number>();
    const live = (): NonNullable<LiveSnapshot["rooms"]> => [...messages].flatMap(([id, all]) => {
      const last = all.at(-1);
      return o.rooms && last && all.some((m) => m.seq > (readSeq.get(id) ?? 0) && m.from !== "you") ? [{ id, name: names[id]!, unread: 1, forYou: true, questions: 0, working: 0, last: { seq: last.seq, from: last.from, text: last.text, at: last.at, toYou: true, face: null, avatar: null }, faces: [] }] : [];
    });
    let taken = 0, broken = false;
    const snapshot = (): LiveSnapshot => {
      taken += 1;
      if (broken) throw new Error("snapshot broken");
      return { rows, running: rows.filter((r) => !r.needsYou).length, waiting: rows.filter((r) => r.needsYou).length, ended: ended.filter((e) => e.at >= now - 60_000), open: rows.length, now, rooms: live() };
    };
    const options: ConstructorParameters<typeof Pusher>[0] = {
      settings, targets, rooms, snapshot, manual: true, now: () => now, log: () => {}, ...(o.mac ? { mac: () => o.mac! } : {}),
      send: async (relay, request, pin) => { relays.push(relay); pins.push(pin); sent.push(request as Record<string, unknown>); return o.answer?.(request as Record<string, unknown>) ?? { status: 200, body: { sent: true } }; },
    };
    let pusher = new Pusher(options);
    return {
      get pusher() { return pusher; },
      /** This Mac's service started again: what the pusher kept in memory gone, the phones as they told it. */
      restart: () => { pusher.stop(); pusher = new Pusher(options); },
      targets, settings, sent, relays, pins,
      set: (r: LiveRow[]) => { rows = r; },
      /** Terminal `id`'s turn ended now (the latest first, as `/live` lists them); `byRoom`: a room's message started it. */
      end: (id: string, ok = true, byRoom = false) => { ended = [{ kind: "terminal", id, title: `term ${id}`, line: ok ? "改好了，测试都过了" : "出错了", ok, at: now, ...(byRoom ? { byRoom: true as const } : {}) }, ...ended.filter((e) => e.id !== id)]; },
      /** No turn ended lately (as a terminal closed takes its own away). */
      forget: () => { ended = []; },
      /** Terminal `id` closed: its turn's end gone from `/live`. */
      close: (id: string) => { ended = ended.filter((e) => e.id !== id); },
      later: (ms: number) => { now += ms; },
      /** How often the snapshot was taken; `break`: it throws from now on (or not). */
      taken: () => taken,
      break: (b: boolean) => { broken = b; },
      say: (m: Partial<Message>, room = "r1") => { const all = messages.get(room)!; all.push({ seq: all.length + 1, from: "lead", to: ["you"], text: "好了", at: now, ...m } as Message); },
      /** The user read the room (on the Mac, on the phone). */
      read: (room = "r1") => { readSeq.set(room, messages.get(room)!.length); },
      /** The app started a card (`a1` with handle 2 unless said) and told this Mac of it. */
      card: (id = "a1", n = 2) => { targets.register("p1", { activity: { id, handle: handle(n) } }); },
      /** The app said it came to the front, or went behind. */
      front: (on: boolean) => { targets.front("p1", on); },
    };
  }
  const opened = (request: Record<string, unknown>, key = PHONE_KEY) => {
    const payload = request.payload as { aps: Record<string, unknown>; e2e?: Envelope };
    const sealed = payload.e2e ?? (payload.aps["content-state"] as Envelope);
    return JSON.parse(openEnvelope([key], sealed, payload.e2e ? "alert" : "live")!) as Record<string, unknown>;
  };

  it("nothing while the Mac pushes through no relay", async () => {
    const w = world({ mode: "phone" });
    w.set([waiting("t1")]);
    await w.pusher.look();
    w.set([waiting("t1"), waiting("t2")]);
    await w.pusher.look();
    expect(w.sent).toEqual([]);
  });

  it("a terminal newly waiting: a notification that says nothing outside, its words sealed; what waited before is not told", async () => {
    const w = world({ handles: { alert: true } });
    w.set([waiting("t0")]);
    await w.pusher.look();
    expect(w.sent).toEqual([]);
    w.set([waiting("t0"), waiting("t1", "p9")]);
    await w.pusher.look();
    expect(w.sent).toHaveLength(1);
    const r = w.sent[0]!;
    const payload = r.payload as { aps: Record<string, unknown> };
    expect(r.handle).toBe(handle(1));
    expect(r.priority).toBe(10);
    expect(payload.aps).toEqual({ alert: { title: "AgentSwitch", body: "有新提醒" }, sound: "default", "mutable-content": 1, "interruption-level": "time-sensitive", "thread-id": opaque(PHONE_KEY, "thread.t1") });
    expect(r.collapseId).toBe(opaque(PHONE_KEY, "needs.t1.p9"));
    expect(JSON.stringify(r)).not.toContain("term t1");
    expect(opened(r)).toEqual({ kind: "needsYou", title: "term t1", subtitle: "Claude Code", body: "Bash: rm -rf build", terminal: "t1", at: 1_765_400_000_000 });
    await w.pusher.look();
    expect(w.sent).toHaveLength(1);
  });

  it("a room's message to the user: a notification at once (user #2124: at 5 it waited on the phone's power), unless the phone wants none", async () => {
    const w = world({ handles: { alert: true } });
    w.say({ text: "早先的" });
    await w.pusher.look();
    w.say({ text: "**改好了**，请看 enc:v1:abcdefghijklmnopqrstuvwx" });
    w.say({ from: "you", to: [], text: "我说的" });
    w.say({ to: ["ios"], text: "不是给你的" });
    await w.pusher.look();
    expect(w.sent).toHaveLength(1);
    expect(w.sent[0]!.priority).toBe(10);
    expect((w.sent[0]!.payload as { aps: Record<string, unknown> }).aps["interruption-level"]).toBe("active");
    expect(opened(w.sent[0]!)).toEqual({ kind: "mention", title: "开发组", subtitle: "@lead", body: "改好了，请看 🔒密文", room: "r1", seq: 2, at: 1_765_400_000_000 });
    w.targets.register("p1", { alerts: { mentions: false } });
    w.say({ text: "又一条" });
    await w.pusher.look();
    expect(w.sent).toHaveLength(1);
  });

  const aps = (r: Record<string, unknown>) => (r.payload as { aps: Record<string, unknown> }).aps;

  it("a room's message to the user with a card on the phone: on the card by itself, the island expanding for it, in place of the notification; six seconds on, the card as before — at once too (user #1941, #2144)", async () => {
    const w = world({ handles: { alert: true, activity: true }, rooms: true });
    w.say({ text: "早先的" });
    await w.pusher.look();
    const before = w.sent.length;
    w.say({ text: "改好了，请看" });
    await w.pusher.look();
    const pushed = w.sent.slice(before);
    expect(pushed.map((r) => r.handle)).toEqual([handle(2)]);
    const r = pushed[0]!;
    expect([r.priority, aps(r).event, aps(r).alert]).toEqual([10, "update", { title: "AgentSwitch", body: "有新消息", sound: "default" }]);
    expect(JSON.stringify(r)).not.toContain("改好了");
    const state = opened(r);
    expect(state.message).toMatchObject({ id: "r1", name: "开发组", last: { from: "lead", text: "改好了，请看" } });
    expect(state.rooms).toEqual([{ id: "r1", name: "", unread: 1, forYou: true, questions: 0, working: 0, faces: [] }]);
    // Its while: the card left so, the same said again or not.
    await w.pusher.look();
    w.later(MESSAGE_MS - 1);
    await w.pusher.look();
    expect(w.sent.length).toBe(before + 1);
    w.later(1);
    await w.pusher.look();
    const after = w.sent.at(-1)!;
    expect([w.sent.length, after.handle, after.priority, aps(after).alert]).toEqual([before + 2, handle(2), 10, undefined]);
    expect(opened(after).message).toBeUndefined();
    expect(opened(after).rooms).toEqual([expect.objectContaining({ id: "r1", name: "开发组", last: expect.objectContaining({ text: "改好了，请看" }) })]);
  });

  it("a room's message to the user goes as a notification where the card cannot show it: none, a terminal waiting, said over since, or the card's push not taken (user #1941)", async () => {
    const alerts = (w: ReturnType<typeof world>) => w.sent.filter((r) => r.handle === handle(1)).map((r) => opened(r).seq);
    // No card the phone told of.
    const none = world({ handles: { alert: true }, rooms: true });
    await none.pusher.look();
    none.say({ text: "一" });
    await none.pusher.look();
    expect(alerts(none)).toEqual([1]);
    // A terminal waits for the user: the card shows that, the message is told apart.
    const waits = world({ handles: { alert: true, activity: true }, rooms: true });
    waits.set([waiting("t1")]);
    await waits.pusher.look();
    waits.say({ text: "一" });
    await waits.pusher.look();
    expect(alerts(waits)).toEqual([1]);
    expect(waits.sent.filter((r) => r.handle === handle(2)).every((r) => aps(r).alert === undefined && opened(r).message === undefined)).toBe(true);
    // The room said something else since: the message is not its last. (The app's card made for what was said before.)
    const over = world({ handles: { alert: true, activity: true }, rooms: true });
    over.say({ text: "早先的" });
    await over.pusher.look();
    over.say({ text: "一" });
    over.say({ to: ["ios"], text: "不是给你的" });
    await over.pusher.look();
    expect(alerts(over)).toEqual([2]);
    expect(over.sent.filter((r) => r.handle === handle(2)).map((r) => [aps(r).event, opened(r).message])).toEqual([["update", undefined]]);
    // The card's handle no more, or the push refused: the notification after all.
    for (const answer of [{ status: 200, body: { sent: false, gone: true } }, { status: 400, body: { error: "bad-payload" } }]) {
      const lost = world({ handles: { alert: true, activity: true }, rooms: true, answer: (q) => q.handle === handle(2) && aps(q).alert ? answer : { status: 200, body: { sent: true } } });
      lost.say({ text: "早先的" });
      await lost.pusher.look();
      lost.say({ text: "一" });
      await lost.pusher.look();
      expect(alerts(lost)).toEqual([2]);
      expect(lost.sent.filter((r) => r.handle === handle(2)).map((r) => opened(r).message !== undefined)).toEqual([false, true]);
    }
  });

  it("a message the card did not take is told with the phone as it is once that was answered: not to an old handle, not past the relay's wait (review #1954)", async () => {
    const SENT: RelayAnswer = { status: 200, body: { sent: true } };
    const onBanner = (w: ReturnType<typeof world>) => w.sent.filter((r) => r.handle !== handle(2)).map((r) => [r.handle, opened(r).seq]);
    // Mentions turned off while the card's push was out: nothing told.
    let off: ReturnType<typeof world> | null = null;
    off = world({ handles: { alert: true, activity: true }, rooms: true, answer: (q) => { if (q.handle === handle(2) && aps(q).alert) { off!.targets.register("p1", { alerts: { mentions: false } }); return { status: 502, body: {} }; } return SENT; } });
    off.say({ text: "早先的" });
    await off.pusher.look();
    off.say({ text: "一" });
    await off.pusher.look();
    expect(onBanner(off)).toEqual([]);
    // Its handle given up meanwhile: it waits for the next one, and goes with it.
    let gone: ReturnType<typeof world> | null = null;
    gone = world({ handles: { alert: true, activity: true }, rooms: true, answer: (q) => { if (q.handle === handle(2) && aps(q).alert) { gone!.targets.register("p1", { alert: null }); return { status: 502, body: {} }; } return SENT; } });
    gone.say({ text: "早先的" });
    await gone.pusher.look();
    gone.say({ text: "一" });
    await gone.pusher.look();
    expect(onBanner(gone)).toEqual([]);
    gone.targets.register("p1", { alert: handle(5) });
    await gone.pusher.look();
    expect(onBanner(gone)).toEqual([[handle(5), 2]]);
    // Another handle meanwhile: that one.
    let moved: ReturnType<typeof world> | null = null;
    moved = world({ handles: { alert: true, activity: true }, rooms: true, answer: (q) => { if (q.handle === handle(2) && aps(q).alert) { moved!.targets.register("p1", { alert: handle(6) }); return { status: 502, body: {} }; } return SENT; } });
    moved.say({ text: "早先的" });
    await moved.pusher.look();
    moved.say({ text: "一" });
    await moved.pusher.look();
    expect(onBanner(moved)).toEqual([[handle(6), 2]]);
    // The relay says to come back in 30 s: the notification waits that long too.
    const busy = world({ handles: { alert: true, activity: true }, rooms: true, answer: (q) => q.handle === handle(2) && aps(q).alert ? { status: 429, body: {}, retryAfterMs: 30_000 } : SENT });
    busy.say({ text: "早先的" });
    await busy.pusher.look();
    busy.say({ text: "一" });
    await busy.pusher.look();
    expect(onBanner(busy)).toEqual([]);
    busy.later(30_000);
    await busy.pusher.look();
    expect(onBanner(busy)).toEqual([[handle(1), 2]]);
  });

  it("the next message to the user within the one's while: over it on the card, without an alert, and no notification — one alert for a few at once (user #2236; a notification for it before, review #1956)", async () => {
    const w = world({ handles: { alert: true, activity: true }, rooms: true });
    w.say({ text: "早先的" });
    await w.pusher.look();
    w.say({ text: "一" });
    await w.pusher.look();
    w.later(2_000);
    w.say({ text: "二" });
    await w.pusher.look();
    expect(w.sent.filter((r) => r.handle === handle(1))).toEqual([]);
    const shown = (r: Record<string, unknown>) => (opened(r).message as { last: { text: string } } | undefined)?.last.text;
    expect(w.sent.filter((r) => shown(r)).map((r) => [shown(r), (aps(r).alert as { sound?: string } | undefined)?.sound])).toEqual([["一", "default"], ["二", undefined]]);
    // Its while from the one over it.
    w.later(MESSAGE_MS - 1);
    await w.pusher.look();
    expect(shown(w.sent.at(-1)!)).toBe("二");
    w.later(1);
    await w.pusher.look();
    expect(shown(w.sent.at(-1)!)).toBeUndefined();
  });

  it("what was pushed before in the same look is not taken as how things are: a terminal waiting since keeps the message off the card, and the card says it waits (review #1955)", async () => {
    let w: ReturnType<typeof world> | null = null;
    w = world({ handles: { alert: true, activity: true }, rooms: true, answer: (q) => { if (q.handle === handle(1)) w!.set([waiting("t1")]); return { status: 200, body: { sent: true } }; } });
    w.say({ text: "早先的" });
    await w.pusher.look();
    w.say({ text: "一" });
    w.say({ text: "二" });
    await w.pusher.look();
    // The first is not the room's last: a notification; while it went, a terminal began to wait: the second too.
    expect(w.sent.filter((r) => r.handle === handle(1)).map((r) => opened(r).seq)).toEqual([2, 3]);
    const card = w.sent.filter((r) => r.handle === handle(2)).at(-1)!;
    expect([card.priority, opened(card).waiting, opened(card).message, aps(card).alert]).toEqual([10, 1, undefined, undefined]);
  });

  it("the snapshot taken again only after a push went out; one that can not be taken keeps the message off the card and the card for the next look (review #1967)", async () => {
    let w: ReturnType<typeof world> | null = null;
    let once = true;
    w = world({ handles: { alert: true, activity: true }, rooms: true, answer: (q) => { if (q.handle === handle(1) && once) { once = false; w!.set([waiting("t1")]); w!.break(true); } return { status: 200, body: { sent: true } }; } });
    w.say({ text: "早先的" });
    await w.pusher.look();
    await w.pusher.look();
    await w.pusher.look();
    // Idle: once a look.
    expect(w.taken()).toBe(3);
    w.say({ text: "一" });
    w.say({ text: "二" });
    const before = w.sent.length;
    await w.pusher.look();
    // The first a notification (not the room's last); the snapshot then not to be had: the second one too, no card.
    expect(w.sent.slice(before).map((r) => [r.handle, opened(r).seq])).toEqual([[handle(1), 2], [handle(1), 3]]);
    w.break(false);
    await w.pusher.look();
    const card = w.sent.filter((r) => r.handle === handle(2)).at(-1)!;
    expect([card.handle, card.priority, opened(card).waiting, opened(card).message]).toEqual([handle(2), 10, 1, undefined]);
  });

  it("a message's while on show begins when the relay took it (review #1955)", async () => {
    let w: ReturnType<typeof world> | null = null;
    w = world({ handles: { alert: true, activity: true }, rooms: true, answer: (q) => { if (q.handle === handle(2) && aps(q).alert) w!.later(7_500); return { status: 200, body: { sent: true } }; } });
    w.say({ text: "早先的" });
    await w.pusher.look();
    w.say({ text: "一" });
    const before = w.sent.length;
    await w.pusher.look();
    expect(w.sent.length).toBe(before + 1);
    w.later(MESSAGE_MS - 1);
    await w.pusher.look();
    expect(w.sent.length).toBe(before + 1);
    w.later(1);
    await w.pusher.look();
    expect([w.sent.length, opened(w.sent.at(-1)!).message]).toEqual([before + 2, undefined]);
  });

  it("a terminal newly waiting while a message is on show: the card says so at once (user #1941)", async () => {
    const w = world({ handles: { activity: true, alert: true }, rooms: true });
    w.say({ text: "早先的" });
    await w.pusher.look();
    w.say({ text: "一" });
    await w.pusher.look();
    expect(opened(w.sent.at(-1)!).message).toBeDefined();
    w.set([waiting("t1")]);
    await w.pusher.look();
    const card = w.sent.filter((r) => r.handle === handle(2)).at(-1)!;
    expect([card.priority, opened(card).waiting, opened(card).message]).toEqual([10, 1, undefined]);
  });

  it("to a relay with a certificate of its own, with that certificate's fingerprint; none for one the system trusts (#1720)", async () => {
    const w = world({ pin: PIN, handles: { alert: true } });
    await w.pusher.look();
    w.set([waiting("t1")]);
    await w.pusher.look();
    w.settings.set({ mode: "relay", relay: RELAY, pin: null });
    w.set([waiting("t1"), waiting("t2")]);
    await w.pusher.look();
    expect(w.sent.filter((r) => r.handle === handle(1))).toHaveLength(2);
    expect(w.pins.filter((_, i) => w.sent[i]!.handle === handle(1))).toEqual([PIN, null]);
  });

  it("a notification says the Mac it is from, and the topic a message is in: opened there (review #1616)", async () => {
    const w = world({ handles: { alert: true }, mac: "f00d".repeat(16) });
    await w.pusher.look();
    w.say({ text: "话题里的", topic: 1 });
    w.set([waiting("t1")]);
    await w.pusher.look();
    expect(w.sent.map((r) => opened(r))).toEqual([
      expect.objectContaining({ kind: "needsYou", terminal: "t1", mac: "f00d".repeat(16) }),
      expect.objectContaining({ kind: "mention", room: "r1", seq: 1, topic: 1, mac: "f00d".repeat(16) }),
    ]);
  });

  it("the card the app started: at priority 10 alone (at 5 none came while the app was behind, user #2144) — its state told at once, something new at once, a step 30 s on, the same after eight minutes, ended when there is nothing", async () => {
    const w = world({ handles: { activity: true } });
    w.set([row("t1")]);
    await w.pusher.look();
    expect(w.sent).toHaveLength(1);
    const first = w.sent[0]!;
    expect([first.handle, first.priority, aps(first).event, aps(first)["stale-date"], aps(first).alert]).toEqual([handle(2), 10, "update", 1_765_400_000 + 600, undefined]);
    expect(opened(first)).toMatchObject({ rows: [{ id: "t1", title: "term t1", step: "运行 npm test" }], running: 1, waiting: 0 });
    await w.pusher.look();
    expect(w.sent).toHaveLength(1);
    // A step: by itself only 30 s after the last push.
    w.later(2_000);
    w.set([row("t1", { step: "改 pusher.ts" })]);
    await w.pusher.look();
    expect(w.sent).toHaveLength(1);
    w.later(QUIET_MS - 2_001);
    await w.pusher.look();
    expect(w.sent).toHaveLength(1);
    w.later(1);
    await w.pusher.look();
    expect([w.sent.length, w.sent[1]!.priority, (opened(w.sent[1]!).rows as { step: string }[])[0]!.step]).toEqual([2, 10, "改 pusher.ts"]);
    // The same: again eight minutes on, its stale date moved on.
    w.later(REFRESH_MS - 1);
    await w.pusher.look();
    expect(w.sent).toHaveLength(2);
    w.later(1);
    await w.pusher.look();
    expect([w.sent.length, w.sent[2]!.priority, aps(w.sent[2]!)["stale-date"]]).toEqual([3, 10, 1_765_400_000 + (QUIET_MS + REFRESH_MS) / 1000 + 600]);
    // Something new — a terminal waiting, one more at work, one gone — at once.
    w.set([row("t1", { step: "改 pusher.ts" }), waiting("t2")]);
    await w.pusher.look();
    w.set([row("t1", { step: "改 pusher.ts" }), waiting("t2"), row("t3")]);
    await w.pusher.look();
    w.set([waiting("t2"), row("t3")]);
    await w.pusher.look();
    expect(w.sent.slice(3).map((r) => [r.priority, opened(r).running, opened(r).waiting])).toEqual([[10, 1, 1], [10, 2, 1], [10, 1, 1]]);
    w.set([]);
    await w.pusher.look();
    const end = aps(w.sent.at(-1)!);
    expect([w.sent.at(-1)!.priority, end.event, end["dismissal-date"]]).toEqual([10, "end", 1_765_400_000 + (QUIET_MS + REFRESH_MS) / 1000]);
    const count = w.sent.length;
    await w.pusher.look();
    expect(w.sent).toHaveLength(count);
  });

  it("no card is started by a push (user #2144, A: one so started got no token the phone could hand on, and stood beside the app's): what is new waits for the app's card, a message to the user is a notification", async () => {
    const w = world({ handles: { alert: true, start: true }, rooms: true });
    await w.pusher.look();
    w.set([row("t1")]);
    await w.pusher.look();
    w.set([waiting("t2")]);
    w.end("t1");
    await w.pusher.look();
    w.say({ text: "改好了，看一下" });
    w.say({ from: "ios", to: ["lead"], text: "收到" });
    await w.pusher.look();
    w.later(11 * 60_000);
    await w.pusher.look();
    // The user's own terminal's answer, with no card to show it on: its notification (review #2260).
    expect(w.sent.map((r) => [r.handle, opened(r).kind])).toEqual([[handle(1), "needsYou"], [handle(1), "result"], [handle(1), "mention"]]);
    // The app starts its card and tells of it: the state goes to it at once.
    w.card();
    await w.pusher.look();
    expect([w.sent.length, w.sent[3]!.handle, aps(w.sent[3]!).event, opened(w.sent[3]!).waiting]).toEqual([4, handle(2), "update", 1]);
  });

  it("this Mac started again: the card it pushed to is told the state at once, or ended when there is nothing — not left as it was (user #2144)", async () => {
    const w = world({ handles: { activity: true } });
    w.set([row("t1")]);
    await w.pusher.look();
    expect(w.sent).toHaveLength(1);
    w.restart();
    w.set([row("t1", { step: "跑测试" })]);
    await w.pusher.look();
    expect([w.sent.length, w.sent[1]!.priority, (opened(w.sent[1]!).rows as { step: string }[])[0]!.step]).toEqual([2, 10, "跑测试"]);
    // All done while it was not running: ended, once.
    w.restart();
    w.set([]);
    await w.pusher.look();
    await w.pusher.look();
    expect(w.sent.slice(2).map((r) => [r.handle, r.priority, aps(r).event])).toEqual([[handle(2), 10, "end"]]);
  });

  it("a room's message from others: on the card without an alert — with the next push, or by itself 30 s on; the island alerts for what is the user's alone (user #2223, #2235)", async () => {
    const w = world({ handles: { alert: true, activity: true }, rooms: true });
    w.set([row("t1")]);
    w.say({ from: "ios", to: ["lead"], text: "早先的" });
    await w.pusher.look();
    expect([w.sent.length, aps(w.sent[0]!).alert]).toEqual([1, undefined]);
    w.later(2_000);
    w.say({ from: "ios", to: ["lead"], text: "收到" });
    await w.pusher.look();
    w.later(2_000);
    w.say({ from: "helper", to: [], text: "好" });
    await w.pusher.look();
    expect(w.sent).toHaveLength(1);
    w.later(QUIET_MS - 4_000);
    await w.pusher.look();
    expect(w.sent.map((r) => [r.priority, aps(r).alert])).toEqual([[10, undefined], [10, undefined]]);
    expect(opened(w.sent[1]!).rooms).toEqual([expect.objectContaining({ id: "r1", last: expect.objectContaining({ from: "helper", text: "好" }) })]);
    // Something new on the card goes at once — still without one.
    w.say({ from: "android", to: ["lead"], text: "我也收到" }, "r2");
    w.set([row("t1"), row("t2")]);
    await w.pusher.look();
    expect([w.sent.length, aps(w.sent[2]!).alert]).toEqual([3, undefined]);
    // A message to the user: on show by itself, with the phone's own sound, in place of its notification (user #1941).
    w.later(2_000);
    w.say({ text: "改好了，看一下" });
    await w.pusher.look();
    expect([w.sent.length, w.sent[3]!.handle, aps(w.sent[3]!).alert]).toEqual([4, handle(2), { title: "AgentSwitch", body: "有新消息", sound: "default" }]);
  });

  it("a turn's end: the user's own terminal's answer alerts with the phone's own sound, gone well or wrong; one a room's message started and that went wrong is on show without one (user #2235)", async () => {
    const w = world({ handles: { activity: true } });
    const ALERT = { title: "AgentSwitch", body: "有新结果", sound: "default" };
    w.set([row("t1"), row("t2"), row("t3")]);
    await w.pusher.look();
    w.set([row("t2"), row("t3")]);
    w.end("t1");
    await w.pusher.look();
    expect([opened(w.sent[1]!).result, aps(w.sent[1]!).alert]).toEqual([expect.objectContaining({ id: "t1", ok: true }), ALERT]);
    w.later(ALERT_GAP_MS);
    w.set([row("t3")]);
    w.end("t2", false, true);
    await w.pusher.look();
    expect([opened(w.sent.at(-1)!).result, aps(w.sent.at(-1)!).alert]).toEqual([expect.objectContaining({ id: "t2", ok: false }), undefined]);
    // Not counted as an alert: the user's own gone wrong right after it alerts.
    w.later(MESSAGE_MS);
    await w.pusher.look();
    w.set([]);
    w.end("t3", false);
    await w.pusher.look();
    expect([opened(w.sent.at(-1)!).result, aps(w.sent.at(-1)!).alert]).toEqual([expect.objectContaining({ id: "t3", ok: false }), ALERT]);
  });

  it("turns' ends in one look: the user's own is on show and alerts before a room's gone wrong, the latest of them gone wrong first; a room's alone, without one (review #2254)", async () => {
    const w = world({ handles: { activity: true } });
    const ALERT = { title: "AgentSwitch", body: "有新结果", sound: "default" };
    w.set([row("t1"), row("t2"), row("t3"), row("t4")]);
    await w.pusher.look();
    w.set([row("t3"), row("t4")]);
    w.end("t1", false, true);
    w.later(100);
    w.end("t2");
    await w.pusher.look();
    expect([opened(w.sent.at(-1)!).result, aps(w.sent.at(-1)!).alert]).toEqual([expect.objectContaining({ id: "t2", ok: true }), ALERT]);
    // Taken with it: the room's is not on show after it.
    w.later(MESSAGE_MS);
    await w.pusher.look();
    expect(opened(w.sent.at(-1)!).result).toBeUndefined();
    // Two of the user's own and a room's: the user's gone wrong; then a room's alone, on show without an alert.
    w.later(ALERT_GAP_MS);
    w.set([row("t4")]);
    w.end("t3", false);
    w.later(100);
    w.end("t1", false, true);
    w.later(100);
    w.end("t2");
    await w.pusher.look();
    expect([opened(w.sent.at(-1)!).result, aps(w.sent.at(-1)!).alert]).toEqual([expect.objectContaining({ id: "t3", ok: false }), ALERT]);
    w.later(MESSAGE_MS);
    await w.pusher.look();
    w.later(ALERT_GAP_MS);
    w.set([]);
    w.end("t4", false, true);
    await w.pusher.look();
    expect([opened(w.sent.at(-1)!).result, aps(w.sent.at(-1)!).alert]).toEqual([expect.objectContaining({ id: "t4", ok: false }), undefined]);
  });

  it("the user's own terminal's answer with no card to show it on is its notification: none for a room's, with the app in front, the terminals' switch off, or a card on the phone (review #2260)", async () => {
    const w = world({ handles: { alert: true } });
    w.set([row("t1"), row("t2"), row("t3")]);
    await w.pusher.look();
    w.set([row("t3")]);
    w.end("t1");
    w.later(100);
    w.end("t2", false, true);
    await w.pusher.look();
    expect(w.sent.map((r) => [r.handle, opened(r)])).toEqual([[handle(1), { kind: "result", title: "term t1", subtitle: "完成了", body: "改好了，测试都过了", terminal: "t1", at: expect.any(Number) }]]);
    expect([aps(w.sent[0]!)["interruption-level"], aps(w.sent[0]!).sound]).toEqual(["active", "default"]);
    // Gone wrong: said so. The app in front: none (the app shows it); the terminals' switch off: none.
    w.set([row("t1"), row("t3")]);
    await w.pusher.look();
    w.set([row("t3")]);
    w.end("t1", false);
    await w.pusher.look();
    expect(opened(w.sent.at(-1)!)).toMatchObject({ kind: "result", subtitle: "出错了", body: "出错了" });
    const before = w.sent.length;
    w.front(true);
    w.set([row("t1"), row("t3")]);
    await w.pusher.look();
    w.set([row("t3")]);
    w.end("t1");
    await w.pusher.look();
    w.front(false);
    w.targets.register("p1", { alerts: { needsYou: false } });
    w.set([row("t1"), row("t3")]);
    await w.pusher.look();
    w.set([row("t3")]);
    w.end("t1");
    await w.pusher.look();
    expect(w.sent.length).toBe(before);
    // A card on the phone: on it, not a notification as well.
    w.targets.register("p1", { alerts: { needsYou: true } });
    w.card();
    await w.pusher.look();
    w.later(ALERT_GAP_MS);
    w.set([row("t1"), row("t3")]);
    await w.pusher.look();
    w.set([row("t3")]);
    w.end("t1");
    await w.pusher.look();
    expect(w.sent.slice(before).every((r) => r.handle === handle(2))).toBe(true);
    expect(opened(w.sent.at(-1)!).result).toMatchObject({ id: "t1" });
  });

  it("a terminal's answer goes one way to a phone: told as a notification, not on a card the app tells of before it is taken as well (review #2270)", async () => {
    let w: ReturnType<typeof world> | null = null;
    w = world({ handles: { alert: true }, answer: (q) => { if (q.handle === handle(1)) w!.card(); return { status: 200, body: { sent: true } }; } });
    w.set([row("t1"), row("t2")]);
    await w.pusher.look();
    w.set([row("t2")]);
    w.end("t1");
    await w.pusher.look();
    await w.pusher.look();
    w.later(MESSAGE_MS);
    await w.pusher.look();
    expect(w.sent.map((r) => [r.handle, r.handle === handle(1) ? opened(r).kind : opened(r).result ?? null, aps(r).sound ?? (aps(r).alert as { sound?: string } | undefined)?.sound ?? null]))
      .toEqual([[handle(1), "result", "default"], [handle(2), null, null]]);
  });

  it("a terminal's answer the card was gone for by the time it was pushed is its notification at the next look (review #2270)", async () => {
    let gone = true;
    const w = world({ handles: { alert: true, activity: true }, answer: (q) => q.handle === handle(2) && opened(q).result && gone ? { status: 200, body: { sent: false, gone: true } } : { status: 200, body: { sent: true } } });
    w.set([row("t1"), row("t2")]);
    await w.pusher.look();
    w.set([row("t2")]);
    w.end("t1", false);
    await w.pusher.look();
    expect(w.targets.get("p1")!.activity).toBeNull();
    gone = false;
    await w.pusher.look();
    expect(opened(w.sent.at(-1)!)).toMatchObject({ kind: "result", terminal: "t1", subtitle: "出错了" });
    // A room's: not.
    const before = w.sent.length;
    w.card("a2", 7);
    w.set([row("t2"), row("t3")]);
    await w.pusher.look();
    gone = true;
    w.later(ALERT_GAP_MS);
    w.set([row("t2")]);
    w.end("t3", false, true);
    await w.pusher.look();
    await w.pusher.look();
    expect(w.sent.slice(before).filter((r) => r.handle === handle(1))).toEqual([]);
  });

  it("a terminal's answer on its way to a card the phone takes away meanwhile is its notification once, the relay saying the handle is gone or to come back later (review #2279)", async () => {
    for (const answer of [{ status: 200, body: { sent: false, gone: true } }, { status: 503, body: {} }] as RelayAnswer[]) {
      let w: ReturnType<typeof world> | null = null;
      let once = true;
      w = world({ handles: { alert: true, activity: true }, answer: (q) => {
        if (q.handle === handle(2) && once && opened(q).result) { once = false; w!.targets.register("p1", { activity: null }); return answer; }
        return { status: 200, body: { sent: true } };
      } });
      w.set([row("t1"), row("t2"), row("t3")]);
      await w.pusher.look();
      w.set([row("t2"), row("t3")]);
      w.end("t1");
      w.later(100);
      w.end("t2", false, true);
      await w.pusher.look();
      for (let i = 0; i < 4; i++) { w.later(5_000); await w.pusher.look(); }
      const told = w.sent.filter((r) => r.handle === handle(1)).map((r) => opened(r));
      expect(told).toEqual([expect.objectContaining({ kind: "result", terminal: "t1" })]);
    }
  });

  it("a terminal's answer put off by the relay is not told once the app came to the front meanwhile (review #2271)", async () => {
    let first = true;
    const w = world({ handles: { alert: true }, answer: (q) => { if (q.handle === handle(1) && first) { first = false; w.front(true); return { status: 503, body: {} }; } return { status: 200, body: { sent: true } }; } });
    w.set([row("t1"), row("t2")]);
    await w.pusher.look();
    w.set([row("t2")]);
    w.end("t1");
    await w.pusher.look();
    w.later(2_500);
    await w.pusher.look();
    w.later(10_000);
    await w.pusher.look();
    expect(w.sent).toHaveLength(1);
  });

  it("the terminals' switch off: the user's own answer on the card without an alert, as without a card no notification (review #2271)", async () => {
    const w = world({ handles: { alert: true, activity: true } });
    w.targets.register("p1", { alerts: { needsYou: false } });
    w.set([row("t1"), row("t2")]);
    await w.pusher.look();
    w.set([row("t2")]);
    w.end("t1");
    await w.pusher.look();
    expect([opened(w.sent.at(-1)!).result, aps(w.sent.at(-1)!).alert]).toEqual([expect.objectContaining({ id: "t1" }), undefined]);
  });

  it("the user's own terminal's answer after this Mac ended the card is its notification, until the app opens the next (review #2260)", async () => {
    const w = world({ handles: { alert: true, activity: true } });
    w.set([row("t1")]);
    await w.pusher.look();
    w.set([]);
    w.end("t1");
    await w.pusher.look();
    // A minute on, the card ended.
    w.later(61_000);
    await w.pusher.look();
    expect(aps(w.sent.at(-1)!).event).toBe("end");
    const before = w.sent.length;
    w.set([row("t1")]);
    await w.pusher.look();
    w.set([]);
    w.end("t1", false);
    await w.pusher.look();
    expect(w.sent.slice(before).map((r) => [r.handle, opened(r).kind])).toEqual([[handle(1), "result"]]);
  });

  it("the island alerts once in 15 s: an answer or a message to the user within that is on the card without one, and no notification (user #2236)", async () => {
    const w = world({ handles: { alert: true, activity: true }, rooms: true });
    w.set([row("t1"), row("t2")]);
    w.say({ from: "ios", to: ["lead"], text: "早先的" });
    await w.pusher.look();
    w.set([row("t2")]);
    w.end("t1");
    await w.pusher.look();
    expect(aps(w.sent.at(-1)!).alert).toEqual({ title: "AgentSwitch", body: "有新结果", sound: "default" });
    // A message to the user 2 s on: over the end on show, without an alert; no notification.
    w.later(2_000);
    w.say({ text: "看一下" });
    await w.pusher.look();
    expect([w.sent.length, opened(w.sent.at(-1)!).message, aps(w.sent.at(-1)!).alert]).toEqual([3, expect.objectContaining({ id: "r1", last: expect.objectContaining({ text: "看一下" }) }), undefined]);
    expect(w.sent.filter((r) => r.handle === handle(1))).toEqual([]);
    // t2 done 10 s after the first alert: on show, without one; 15 s after it, the next alerts.
    w.later(8_000);
    w.set([]);
    w.end("t2");
    await w.pusher.look();
    expect([opened(w.sent.at(-1)!).result, aps(w.sent.at(-1)!).alert]).toEqual([expect.objectContaining({ id: "t2" }), undefined]);
    w.later(ALERT_GAP_MS - 10_000);
    w.say({ text: "再看一下" });
    await w.pusher.look();
    expect([opened(w.sent.at(-1)!).message, aps(w.sent.at(-1)!).alert]).toEqual([expect.objectContaining({ last: expect.objectContaining({ text: "再看一下" }) }), { title: "AgentSwitch", body: "有新消息", sound: "default" }]);
  });

  it("the app in front: what goes to its card alerts for nothing (its island shows nothing of it), a message to the user is its notification; a minute after it last said so, as before (user #2223, #2235)", async () => {
    const w = world({ handles: { alert: true, activity: true }, rooms: true });
    w.set([row("t1"), row("t2")]);
    w.say({ from: "ios", to: ["lead"], text: "早先的" });
    await w.pusher.look();
    w.front(true);
    w.set([row("t2")]);
    w.end("t1");
    await w.pusher.look();
    expect([opened(w.sent.at(-1)!).result, aps(w.sent.at(-1)!).alert]).toEqual([expect.objectContaining({ id: "t1" }), undefined]);
    w.later(MESSAGE_MS);
    await w.pusher.look();
    const before = w.sent.length;
    w.say({ text: "看一下" });
    await w.pusher.look();
    expect(w.sent.slice(before).map((r) => r.handle)).toEqual([handle(1)]);
    // It said it went behind: the next alerts.
    w.front(false);
    w.later(ALERT_GAP_MS);
    w.say({ text: "再看一下" });
    await w.pusher.look();
    expect([w.sent.at(-1)!.handle, aps(w.sent.at(-1)!).alert]).toEqual([handle(2), { title: "AgentSwitch", body: "有新消息", sound: "default" }]);
    // In front, and never said it went behind: alerting again a minute after it last said so.
    w.front(true);
    w.later(MESSAGE_MS);
    await w.pusher.look();
    w.later(FRONT_MS - MESSAGE_MS - 1);
    const held = w.sent.length;
    w.say({ text: "还在吗" });
    await w.pusher.look();
    expect(w.sent.slice(held).map((r) => [r.handle, r.handle === handle(2) ? aps(r).alert : "notification"])).toEqual([[handle(1), "notification"], [handle(2), undefined]]);
    w.later(1);
    w.say({ text: "还在吗？" });
    await w.pusher.look();
    expect([w.sent.at(-1)!.handle, aps(w.sent.at(-1)!).alert]).toEqual([handle(2), { title: "AgentSwitch", body: "有新消息", sound: "default" }]);
  });

  it("within what Apple allows (about 240 an hour): 20 at once, then one each 20 s; a step waits while 5 or fewer are left, what is new does not (user #2144)", async () => {
    const w = world({ handles: { activity: true } });
    const rows = (n: number, step = "运行 npm test") => Array.from({ length: n }, (_, i) => row(`t${i}`, { step }));
    for (let n = 1; n <= 25; n++) { w.set(rows(n)); await w.pusher.look(); }
    expect(w.sent).toHaveLength(BURST);
    expect(opened(w.sent.at(-1)!).running).toBe(BURST);
    w.later(REFILL_MS - 1);
    w.set(rows(26));
    await w.pusher.look();
    expect(w.sent).toHaveLength(BURST);
    w.later(1);
    await w.pusher.look();
    expect([w.sent.length, opened(w.sent.at(-1)!).running]).toEqual([BURST + 1, 26]);
    // A step: not while 5 or fewer are left, 30 s on or not.
    w.later(QUIET_MS);
    w.set(rows(26, "改 pusher.ts"));
    await w.pusher.look();
    expect(w.sent).toHaveLength(BURST + 1);
    // What is new: as soon as one is left.
    w.set([...rows(26, "改 pusher.ts"), waiting("w1")]);
    await w.pusher.look();
    expect([w.sent.length, opened(w.sent.at(-1)!).waiting]).toEqual([BURST + 2, 1]);
    // The step, once more than 5 are left.
    w.set([...rows(26, "跑测试"), waiting("w1")]);
    w.later(5.5 * REFILL_MS - 1);
    await w.pusher.look();
    expect(w.sent).toHaveLength(BURST + 2);
    w.later(1);
    await w.pusher.look();
    expect([w.sent.length, (opened(w.sent.at(-1)!).rows as { step: string }[])[0]!.step]).toEqual([BURST + 3, "跑测试"]);
    // Kept up for an hour: under Apple's 240.
    const at = w.sent.length;
    for (let s = 0; s < 3_600; s += 2) { w.later(2_000); w.set([...rows(26 + (s % 3)), waiting("w1")]); await w.pusher.look(); }
    expect(w.sent.length - at).toBeGreaterThanOrEqual(3_600_000 / REFILL_MS);
    expect(w.sent.length - at).toBeLessThanOrEqual(BURST + 3_600_000 / REFILL_MS);
  });

  it("the last turn ended: by itself on the card six seconds, the island expanding — a sound only for one gone wrong; then among the ended a minute, the card kept for work again; then ended (user #2012, #2144)", async () => {
    const w = world({ handles: { activity: true } });
    w.set([row("t1")]);
    await w.pusher.look();
    expect(w.sent).toHaveLength(1);
    w.set([]);
    w.end("t1");
    await w.pusher.look();
    expect(w.sent).toHaveLength(2);
    const told = w.sent[1]!;
    expect([told.handle, told.priority, aps(told).event, aps(told).alert]).toEqual([handle(2), 10, "update", { title: "AgentSwitch", body: "有新结果", sound: "default" }]);
    expect(JSON.stringify(told)).not.toContain("改好了");
    const result = { id: "t1", title: "term t1", line: "改好了，测试都过了", ok: true, at: 1_765_400_000 - 978_307_200 };
    expect(opened(told)).toEqual({ rows: [], running: 0, waiting: 0, ended: [result], result });
    w.later(2_000);
    await w.pusher.look();
    expect(w.sent).toHaveLength(2);
    w.later(MESSAGE_MS - 2_000);
    await w.pusher.look();
    expect(w.sent).toHaveLength(3);
    expect([w.sent[2]!.priority, aps(w.sent[2]!).alert]).toEqual([10, undefined]);
    expect(opened(w.sent[2]!)).toEqual({ rows: [], running: 0, waiting: 0, ended: [result] });
    // Work again within the minute: the same card; done again, gone wrong: its end on show with a sound, the one before
    // beside it.
    w.later(20_000);
    w.set([row("t2")]);
    await w.pusher.look();
    expect([w.sent[3]!.handle, opened(w.sent[3]!).rows]).toMatchObject([handle(2), [{ id: "t2" }]]);
    expect(opened(w.sent[3]!).ended).toBeUndefined();
    w.set([]);
    w.end("t2", false);
    await w.pusher.look();
    expect(opened(w.sent[4]!)).toMatchObject({ result: { id: "t2", line: "出错了", ok: false }, ended: [{ id: "t2" }, { id: "t1" }] });
    expect(aps(w.sent[4]!).alert).toEqual({ title: "AgentSwitch", body: "有新结果", sound: "default" });
    // A minute after the last: ended.
    w.later(MESSAGE_MS);
    await w.pusher.look();
    w.later(60_000 - MESSAGE_MS);
    await w.pusher.look();
    expect(aps(w.sent.at(-1)!).event).toBe("update");
    w.later(1);
    await w.pusher.look();
    expect([w.sent.at(-1)!.priority, aps(w.sent.at(-1)!).event]).toEqual([10, "end"]);
  });

  it("a turn's end coming while the one on show is out is on show next, not dropped as that one's answer comes; one gone wrong waiting is not put off by one gone well after it (review #2168)", async () => {
    // ① t1 gone well is out (its answer held two seconds); t2 goes wrong meanwhile, t3 still at work.
    let hold: ((a: RelayAnswer) => void) | null = null, holdNext = true;
    const w = world({ handles: { activity: true }, answer: (q) => { if (opened(q).result && holdNext) { holdNext = false; return new Promise<RelayAnswer>((r) => { hold = r; }); } return { status: 200, body: { sent: true } }; } });
    w.set([row("t1"), row("t2"), row("t3")]);
    await w.pusher.look();
    w.set([row("t2"), row("t3")]);
    w.end("t1");
    const out = w.pusher.look();
    await new Promise((r) => setTimeout(r, 0));
    expect(hold).not.toBeNull();
    w.later(2_000);
    w.set([row("t3")]);
    w.end("t2", false);
    await w.pusher.look();
    hold!({ status: 200, body: { sent: true } });
    await out;
    expect(opened(w.sent[1]!).result).toMatchObject({ id: "t1", ok: true });
    // t1 its while; then t2 by itself — without an alert, within 15 s of t1's (user #2236).
    w.later(MESSAGE_MS - 1);
    await w.pusher.look();
    expect(w.sent).toHaveLength(2);
    w.later(1);
    await w.pusher.look();
    expect([w.sent.length, opened(w.sent[2]!).result, aps(w.sent[2]!).alert]).toEqual([3, expect.objectContaining({ id: "t2", ok: false }), undefined]);
    // ② While t2 is on show, t4 goes wrong, then t5 goes well: t4 is on show next, not t5.
    w.set([row("t3"), row("t4"), row("t5")]);
    await w.pusher.look();
    w.set([row("t3"), row("t5")]);
    w.end("t4", false);
    await w.pusher.look();
    w.later(2_000);
    w.set([row("t3")]);
    w.end("t5");
    await w.pusher.look();
    w.later(MESSAGE_MS);
    await w.pusher.look();
    // ③ t6 goes wrong; while its push is out t7 goes well, and the relay puts t6's off (503): t6 is tried again after
    // the wait, not t7.
    w.later(MESSAGE_MS);
    await w.pusher.look();
    w.set([row("t3"), row("t6"), row("t7")]);
    await w.pusher.look();
    w.set([row("t3"), row("t7")]);
    w.end("t6", false);
    hold = null;
    holdNext = true;
    const put = w.pusher.look();
    await new Promise((r) => setTimeout(r, 0));
    w.later(1_000);
    w.set([row("t3")]);
    w.end("t7");
    await w.pusher.look();
    hold!({ status: 503, body: {} });
    await put;
    w.later(2_000);
    await w.pusher.look();
    const shown = w.sent.filter((r) => opened(r).result).map((r) => [(opened(r).result as { id: string }).id, (aps(r).alert as { sound?: string } | undefined)?.sound]);
    expect(shown).toEqual([["t1", "default"], ["t2", undefined], ["t4", undefined], ["t6", "default"], ["t6", "default"]]);
  });

  it("the turn's end on show is chosen as the card's push goes, among those still ended: one gone wrong and closed since keeps none gone well off (review #2182, #2183)", async () => {
    let hold: ((a: RelayAnswer) => void) | null = null, holdNext = false;
    const w = world({ handles: { alert: true, activity: true }, rooms: true, answer: (q) => { if (q.handle === handle(2) && opened(q).result && holdNext) { holdNext = false; return new Promise<RelayAnswer>((r) => { hold = r; }); } return { status: 200, body: { sent: true } }; } });
    // ① A message to the user on show; tA goes wrong meanwhile and is closed (its end gone), tB goes well, tC works on:
    // tB on show once the message's while is over.
    w.set([row("tA"), row("tB"), row("tC")]);
    w.say({ from: "ios", to: ["lead"], text: "早先的" });
    await w.pusher.look();
    w.say({ text: "看一下" });
    await w.pusher.look();
    expect(opened(w.sent.at(-1)!).message).toBeDefined();
    w.later(2_000);
    w.set([row("tB"), row("tC")]);
    w.end("tA", false);
    await w.pusher.look();
    w.later(2_000);
    w.forget();
    w.set([row("tC")]);
    w.end("tB");
    await w.pusher.look();
    w.later(MESSAGE_MS - 4_000);
    await w.pusher.look();
    expect(opened(w.sent.at(-1)!).result).toMatchObject({ id: "tB", ok: true });
    // ② tD goes wrong, its push out; meanwhile tD is closed and tE goes well; the relay puts tD's off (503): after the
    // wait, tE is on show — tD is no longer there.
    w.later(MESSAGE_MS);
    await w.pusher.look();
    w.set([row("tC"), row("tD"), row("tE")]);
    await w.pusher.look();
    w.set([row("tC"), row("tE")]);
    w.end("tD", false);
    holdNext = true;
    const out = w.pusher.look();
    await new Promise((r) => setTimeout(r, 0));
    expect(hold).not.toBeNull();
    w.later(1_000);
    w.forget();
    w.set([row("tC")]);
    w.end("tE");
    await w.pusher.look();
    hold!({ status: 503, body: {} });
    await out;
    expect(opened(w.sent.at(-1)!).result).toMatchObject({ id: "tD", ok: false });
    w.later(2_000);
    await w.pusher.look();
    expect(opened(w.sent.at(-1)!).result).toMatchObject({ id: "tE", ok: true });
  });

  it("turns' ends seen in one look are all kept to choose from: the one that would have been chosen closed since, the other is on show (review #2185)", async () => {
    const w = world({ handles: { alert: true, activity: true }, rooms: true });
    w.set([row("tA"), row("tB"), row("tC")]);
    w.say({ from: "ios", to: ["lead"], text: "早先的" });
    await w.pusher.look();
    w.later(2_000);
    w.say({ text: "看一下" });
    await w.pusher.look();
    expect(opened(w.sent.at(-1)!).message).toBeDefined();
    // tB goes wrong, a second on tA too: one look sees both, while the message is on show.
    w.later(1_000);
    w.set([row("tA"), row("tC")]);
    w.end("tB", false);
    w.later(1_000);
    w.set([row("tC")]);
    w.end("tA", false);
    await w.pusher.look();
    w.later(2_000);
    w.close("tA");
    await w.pusher.look();
    w.later(2_000);
    await w.pusher.look();
    // (Within 15 s of the message's alert: without one, user #2236.)
    expect([opened(w.sent.at(-1)!).result, aps(w.sent.at(-1)!).alert]).toEqual([expect.objectContaining({ id: "tB", ok: false }), undefined]);
  });

  it("turns' ends to choose from are as many as are still ended: one gone wrong put off by the relay 20 s, eight gone well after it, is on show then (review #2186)", async () => {
    let first = true;
    const w = world({ handles: { activity: true }, answer: (q) => { if (aps(q).alert && first) { first = false; return { status: 503, body: {}, retryAfterMs: 20_000 }; } return { status: 200, body: { sent: true } }; } });
    const ids = ["t0", "t1", "t2", "t3", "t4", "t5", "t6", "t7", "t8"];
    w.set([row("tw"), ...ids.map((id) => row(id))]);
    await w.pusher.look();
    w.later(2_000);
    w.set([row("tw"), ...ids.slice(1).map((id) => row(id))]);
    w.end("t0", false);
    await w.pusher.look();
    expect(opened(w.sent.at(-1)!).result).toMatchObject({ id: "t0", ok: false });
    for (let i = 1; i < ids.length; i++) {
      w.later(2_000);
      w.set([row("tw"), ...ids.slice(i + 1).map((id) => row(id))]);
      w.end(ids[i]!);
      await w.pusher.look();
    }
    const before = w.sent.length;
    w.later(4_000);
    await w.pusher.look();
    expect(w.sent.length).toBe(before + 1);
    expect([opened(w.sent.at(-1)!).result, aps(w.sent.at(-1)!).alert]).toEqual([expect.objectContaining({ id: "t0", ok: false }), { title: "AgentSwitch", body: "有新结果", sound: "default" }]);
    // Ten ending between two looks, the first gone wrong (review #2190): that one on show (15 s after t0's alert: with one).
    const more = ["u0", "u1", "u2", "u3", "u4", "u5", "u6", "u7", "u8", "u9"];
    w.later(ALERT_GAP_MS);
    w.set([row("tw"), ...more.map((id) => row(id))]);
    await w.pusher.look();
    w.forget();
    more.forEach((id, i) => { w.later(150); w.end(id, i > 0); });
    w.set([row("tw")]);
    await w.pusher.look();
    expect([opened(w.sent.at(-1)!).result, aps(w.sent.at(-1)!).alert]).toEqual([expect.objectContaining({ id: "u0", ok: false }), { title: "AgentSwitch", body: "有新结果", sound: "default" }]);
  });

  it("two turns end in one look: the one that went wrong is on show (review #2030)", async () => {
    const w = world({ handles: { activity: true } });
    w.set([row("t1"), row("t2")]);
    await w.pusher.look();
    w.set([]);
    w.end("t1", false);
    w.end("t2");
    await w.pusher.look();
    expect(opened(w.sent.at(-1)!)).toMatchObject({ result: { id: "t1", ok: false }, ended: [{ id: "t2" }, { id: "t1" }] });
  });

  it("a turn's end while others work is on show by itself, not over a terminal waiting; one before the first look is not (user #2012)", async () => {
    const w = world({ handles: { activity: true } });
    w.end("t0");
    w.set([row("t1"), row("t2")]);
    await w.pusher.look();
    expect(w.sent).toHaveLength(1);
    expect(opened(w.sent[0]!).result).toBeUndefined();
    w.set([row("t2")]);
    w.end("t1");
    await w.pusher.look();
    expect([w.sent[1]!.priority, opened(w.sent[1]!)]).toMatchObject([10, { rows: [{ id: "t2" }], result: { id: "t1" } }]);
    expect(opened(w.sent[1]!).ended).toBeUndefined();
    w.later(MESSAGE_MS);
    w.set([waiting("t2")]);
    w.end("t3");
    await w.pusher.look();
    expect(w.sent).toHaveLength(3);
    expect([w.sent[2]!.priority, opened(w.sent[2]!).result, opened(w.sent[2]!).waiting]).toEqual([10, undefined, 1]);
  });

  it("a big card is cut until its push fits in Apple's 4 KB", async () => {
    const w = world({ handles: { activity: true } });
    const noise = () => randomBytes(200).toString("base64");
    w.set([row("t1", { title: noise(), step: noise() }), waiting("t2"), row("t3", { step: noise() })]);
    await w.pusher.look();
    expect(Buffer.byteLength(JSON.stringify(w.sent[0]!.payload))).toBeLessThanOrEqual(4096);
  });

  it("a handle the relay says is no more is dropped; a relay out of reach is waited out, what is new kept", async () => {
    let answer: RelayAnswer = { status: 200, body: { sent: false, gone: true } };
    const w = world({ handles: { alert: true, activity: true }, answer: () => answer });
    w.set([row("t1")]);
    await w.pusher.look();
    expect(w.targets.get("p1")!.activity).toBeNull();
    expect(w.targets.get("p1")!.lastError).toContain("令牌已失效");
    answer = { status: 502, body: { sent: false, reason: "InternalServerError" } };
    w.set([row("t1"), waiting("t2")]);
    await w.pusher.look();
    expect(w.sent).toHaveLength(2);
    expect(w.targets.get("p1")!.lastError).toContain("InternalServerError");
    w.set([row("t1"), waiting("t2"), waiting("t3")]);
    await w.pusher.look();
    expect(w.sent).toHaveLength(2);
    answer = { status: 200, body: { sent: true } };
    w.later(2_000);
    await w.pusher.look();
    expect(w.sent.slice(2).map((r) => opened(r).terminal)).toEqual(["t2", "t3"]);
    expect(w.targets.get("p1")!.lastError).toBeNull();
    answer = { status: 410, body: { error: "revoked" } };
    w.set([row("t1"), waiting("t2"), waiting("t3"), waiting("t4")]);
    await w.pusher.look();
    expect(w.targets.get("p1")!.alert).toBeNull();
    expect(w.targets.get("p1")!.lastError).toBe("这台手机已收回推送许可");
  });

  it("a notification the relay keeps putting off is tried after 2, 10 and 60 s, then given up for the next (review #1610)", async () => {
    const w = world({ handles: { alert: true }, answer: () => ({ status: 502, body: { sent: false, reason: "InternalServerError" } }) });
    await w.pusher.look();
    w.set([waiting("t1"), waiting("t2", "p2")]);
    for (const wait of [0, 2_000, 10_000, 60_000]) {
      w.later(wait);
      await w.pusher.look();
    }
    expect(w.sent.map((r) => opened(r).terminal)).toEqual(["t1", "t1", "t1", "t1", "t2"]);
  });

  it("a notification put off waits by its own count: the next starts afresh once it is given up, the card goes meanwhile; the relay's Retry-After holds all (review #1634)", async () => {
    const w = world({ handles: { alert: true }, answer: (r) => r.handle === handle(1) ? { status: 502, body: { sent: false } } : { status: 200, body: { sent: true } } });
    const told = (sent: Record<string, unknown>[]) => sent.map((r) => r.handle === handle(1) ? opened(r).terminal : "card");
    await w.pusher.look();
    w.set([waiting("t1"), waiting("t2", "p2")]);
    w.card();
    const at: string[] = [];
    let seen = 0;
    for (let s = 0; s <= 150; s += 2) {
      if (s === 30) w.set([waiting("t1"), waiting("t2", "p2"), row("t3")]);
      await w.pusher.look();
      for (const what of told(w.sent.slice(seen))) at.push(`${s} ${what}`);
      seen = w.sent.length;
      w.later(2_000);
    }
    expect(at).toEqual(["0 t1", "0 card", "2 t1", "12 t1", "30 card", "72 t1", "72 t2", "74 t2", "84 t2", "144 t2"]);

    let busy = true;
    const v = world({ handles: { alert: true }, answer: () => busy ? { status: 429, body: { error: "rate" }, retryAfterMs: 30_000 } : { status: 200, body: { sent: true } } });
    await v.pusher.look();
    v.set([waiting("t1")]);
    v.card();
    await v.pusher.look();
    busy = false;
    v.later(28_000);
    await v.pusher.look();
    expect(told(v.sent)).toEqual(["t1"]);
    v.later(2_000);
    await v.pusher.look();
    expect(told(v.sent)).toEqual(["t1", "t1", "card"]);
  });

  it("an answer coming back after the service stopped touches nothing: its database is closed by then (review #1615)", async () => {
    let answer!: (a: RelayAnswer) => void;
    const w = world({ handles: { alert: true }, answer: () => new Promise<RelayAnswer>((r) => { answer = r; }) });
    await w.pusher.look();
    w.set([waiting("t1")]);
    w.card();
    const out = w.pusher.look();
    w.pusher.stop();
    w.targets.close();
    answer({ status: 410, body: { error: "revoked" } });
    await expect(out).resolves.toBeUndefined();
    expect(w.sent).toHaveLength(1);
  });

  it("a handle the relay does not take at all: the phone is to get a new permit; one only out of date, not (review #1615)", async () => {
    let answer: RelayAnswer = { status: 410, body: { error: "expired" } };
    const w = world({ handles: { alert: true }, answer: () => answer });
    await w.pusher.look();
    w.set([waiting("t1")]);
    await w.pusher.look();
    expect(w.targets.get("p1")).toMatchObject({ alert: null, newPermit: false });
    w.targets.register("p1", { relay: RELAY, alert: handle(5) });
    answer = { status: 400, body: { error: "bad-handle" } };
    w.set([waiting("t1"), waiting("t2", "p2")]);
    await w.pusher.look();
    expect(w.targets.get("p1")).toMatchObject({ alert: null, newPermit: true });
    expect(w.targets.get("p1")!.lastError).toContain("领新许可");
  });

  it("a handle of the permit the relay refused is not taken, nor the others made with it: what waits goes with one of a new permit (review #1672)", async () => {
    let answer: RelayAnswer = { status: 400, body: { error: "bad-handle" } };
    const w = world({ handles: { alert: true }, answer: () => answer });
    await w.pusher.look();
    w.set([waiting("t1"), waiting("t2", "p2")]);
    w.card();
    await w.pusher.look();
    expect(w.targets.get("p1")).toMatchObject({ alert: null, activity: null, newPermit: true });
    answer = { status: 200, body: { sent: true } };
    w.targets.register("p1", { relay: RELAY, alert: handle(5), activity: { id: "a1", handle: handle(6) } });
    expect(w.targets.get("p1")).toMatchObject({ alert: null, activity: null, newPermit: true });
    await w.pusher.look();
    w.targets.register("p1", { relay: RELAY, alert: ofNewPermit(7) });
    await w.pusher.look();
    expect(w.sent.map((r) => r.handle)).toEqual([handle(1), ofNewPermit(7)]);
    expect(opened(w.sent[1]!).terminal).toBe("t2");
  });

  it("the relay changed and back with nothing to clear, while a notification waited for a handle: it never goes (review #1673)", async () => {
    const outs: ((a: RelayAnswer) => void)[] = [];
    const w = world({ handles: { alert: true }, answer: () => new Promise<RelayAnswer>((r) => { outs.push(r); }) });
    w.settings.watch((now, was) => { if (now.relay !== was.relay) w.targets.relayIs(now.relay); });
    await w.pusher.look();
    w.set([waiting("t1"), waiting("t2", "p2")]);
    const out = w.pusher.look();
    outs[0]!({ status: 410, body: { error: "expired" } });
    await out;
    w.settings.set({ mode: "relay", relay: "https://other.example.com" });
    w.settings.set({ mode: "relay", relay: RELAY });
    w.targets.register("p1", { relay: RELAY, alert: handle(7) });
    w.set([waiting("t1"), waiting("t2", "p2"), waiting("t3", "p3")]);
    const next = w.pusher.look();
    outs.at(-1)!({ status: 200, body: { sent: true } });
    await next;
    expect(w.sent.map((r) => opened(r).terminal)).toEqual(["t1", "t3"]);
  });

  it("one more coming while the oldest of a full queue is out: the one sent is the one taken out (review #1615)", async () => {
    const rows = Array.from({ length: 20 }, (_, i) => waiting(`t${i + 1}`, `p${i + 1}`));
    let first = true;
    const w = world({ handles: { alert: true }, answer: () => {
      if (first) { first = false; w.set([...rows, waiting("t21", "p21")]); void w.pusher.look(); }
      return { status: 200, body: { sent: true } };
    } });
    await w.pusher.look();
    w.set(rows);
    await w.pusher.look();
    expect(w.sent.map((r) => opened(r).terminal)).toEqual(["t1", "t2", "t3", "t4", "t5"]);
  });

  it("what changes while a push is out holds for the rest: unpaired, the relay off or another, a kind not wanted (review #1609)", async () => {
    for (const change of ["unpaired", "off", "relay", "unwanted"] as const) {
      let first = true;
      const w = world({ handles: { alert: true }, answer: () => {
        if (first) {
          first = false;
          if (change === "unpaired") w.targets.forget("p1");
          else if (change === "off") w.settings.set({ mode: "phone" });
          else if (change === "relay") w.settings.set({ mode: "relay", relay: "https://other.example.com" });
          else w.targets.register("p1", { alerts: { needsYou: false } });
        }
        return { status: 200, body: { sent: true } };
      } });
      await w.pusher.look();
      w.set([waiting("t1"), waiting("t2", "p2")]);
      w.card();
      await w.pusher.look();
      // The first went before the change; after it, the second notification never, and the card only while the
      // phone is still pushed to (its notifications of that kind turned off).
      expect(w.sent.map((r) => r.handle), change).toEqual(change === "unwanted" ? [handle(1), handle(2)] : [handle(1)]);
      await w.pusher.look();
      expect(w.sent, change).toHaveLength(change === "unwanted" ? 2 : 1);
    }
  });

  it("the relay or the key changed while a push was out: the rest of the old batch never goes, what came for the new one does (review #1622)", async () => {
    const OTHER = "https://other.example.com", NEW_KEY = Buffer.alloc(32, 4);
    const answers: Record<string, RelayAnswer> = { gone: { status: 410, body: { error: "expired" } }, busy: { status: 502, body: { sent: false } }, sent: { status: 200, body: { sent: true } } };
    for (const [change, answer] of [["relay", "gone"], ["relay", "busy"], ["relay", "sent"], ["key", "sent"], ["key", "busy"]] as const) {
      let first = true;
      const w = world({ handles: { alert: true }, answer: () => {
        if (!first) return answers.sent!;
        first = false;
        if (change === "relay") { w.settings.set({ mode: "relay", relay: OTHER }); w.targets.register("p1", { relay: OTHER, alert: handle(8) }); }
        else w.targets.register("p1", { key: { id: kidOf(NEW_KEY), secret: NEW_KEY } });
        w.set([waiting("t1"), waiting("t2", "p2"), waiting("t3", "p3")]);
        void w.pusher.look();
        return answers[answer]!;
      } });
      await w.pusher.look();
      w.set([waiting("t1"), waiting("t2", "p2")]);
      await w.pusher.look();
      w.later(60_000);
      await w.pusher.look();
      await w.pusher.look();
      const label = `${change} ${answer}`;
      expect(w.relays, label).toEqual(change === "relay" ? [RELAY, OTHER] : [RELAY, RELAY]);
      expect(w.sent.map((r) => r.handle), label).toEqual([handle(1), change === "relay" ? handle(8) : handle(1)]);
      expect([opened(w.sent[0]!).terminal, opened(w.sent[1]!, change === "key" ? NEW_KEY : PHONE_KEY).terminal], label).toEqual(["t1", "t3"]);
    }
  });

  it("a key changed in a registration's first step while a push was out: the old handle given up, what came meanwhile waits for the next handle (review #1643)", async () => {
    const NEW_KEY = Buffer.alloc(32, 4);
    const outs: ((a: RelayAnswer) => void)[] = [];
    const w = world({ handles: { alert: true }, answer: () => new Promise<RelayAnswer>((r) => { outs.push(r); }) });
    await w.pusher.look();
    w.set([waiting("t1")]);
    const out = w.pusher.look();
    w.targets.register("p1", { key: { id: kidOf(NEW_KEY), secret: NEW_KEY } });
    w.set([waiting("t1"), waiting("t2", "p2")]);
    await w.pusher.look();
    outs[0]!({ status: 410, body: { error: "expired" } });
    await out;
    expect(w.targets.get("p1")!.alert).toBeNull();
    await w.pusher.look();
    w.targets.register("p1", { relay: RELAY, alert: handle(5) });
    const next = w.pusher.look();
    outs.at(-1)!({ status: 200, body: { sent: true } });
    await next;
    expect(w.sent.map((r) => r.handle)).toEqual([handle(1), handle(5)]);
    expect(opened(w.sent[1]!, NEW_KEY).terminal).toBe("t2");
  });

  it("what waits for a handle the phone has not registered again within ten minutes is let go (review #1643)", async () => {
    let answer: RelayAnswer = { status: 410, body: { error: "expired" } };
    const w = world({ handles: { alert: true }, answer: () => answer });
    await w.pusher.look();
    w.set([waiting("t1"), waiting("t2", "p2")]);
    await w.pusher.look();
    answer = { status: 200, body: { sent: true } };
    w.later(9 * 60_000);
    await w.pusher.look();
    w.later(60_000);
    w.targets.register("p1", { relay: RELAY, alert: handle(5) });
    await w.pusher.look();
    expect(w.sent.map((r) => r.handle)).toEqual([handle(1)]);
  });

  it("the relay changed and back while a push was out: the rest of the old batch never goes, not even to the same relay again (review #1643)", async () => {
    const outs: ((a: RelayAnswer) => void)[] = [];
    const w = world({ handles: { alert: true }, answer: () => new Promise<RelayAnswer>((r) => { outs.push(r); }) });
    await w.pusher.look();
    w.set([waiting("t1"), waiting("t2", "p2")]);
    const out = w.pusher.look();
    w.settings.set({ mode: "relay", relay: "https://other.example.com" });
    w.targets.register("p1", { relay: "https://other.example.com", alert: handle(6) });
    w.settings.set({ mode: "relay", relay: RELAY });
    w.targets.register("p1", { relay: RELAY, alert: handle(7) });
    w.set([waiting("t1"), waiting("t2", "p2"), waiting("t3", "p3")]);
    await w.pusher.look();
    outs[0]!({ status: 200, body: { sent: true } });
    await out;
    const next = w.pusher.look();
    outs.at(-1)!({ status: 200, body: { sent: true } });
    await next;
    expect(w.sent.map((r) => opened(r).terminal)).toEqual(["t1", "t3"]);
    expect(w.sent.map((r) => r.handle)).toEqual([handle(1), handle(7)]);
  });

  it("a card's end the relay refused: the activity is not taken as ended — the next state goes to it, no card started beside it; the end not tried again (review #1644)", async () => {
    let answer: RelayAnswer = { status: 200, body: { sent: true } };
    const w = world({ handles: { activity: true, start: true }, answer: () => answer });
    w.set([row("t1")]);
    await w.pusher.look();
    answer = { status: 413, body: { error: "too-big" } };
    w.set([]);
    await w.pusher.look();
    await w.pusher.look();
    answer = { status: 200, body: { sent: true } };
    w.set([waiting("t2")]);
    await w.pusher.look();
    const events = w.sent.map((r) => [r.handle, (r.payload as { aps: Record<string, unknown> }).aps.event]);
    expect(events).toEqual([[handle(2), "update"], [handle(2), "end"], [handle(2), "update"]]);
  });

  it("a Live Activity ended is not pushed to again, none started after it; the next the app starts is told its state at once (review #1610, user #2144)", async () => {
    const w = world({ handles: { activity: true, start: true } });
    w.set([row("t1")]);
    await w.pusher.look();
    w.set([]);
    await w.pusher.look();
    w.set([waiting("t2")]);
    await w.pusher.look();
    const events = () => w.sent.map((r) => [r.handle, (r.payload as { aps: Record<string, unknown> }).aps.event]);
    expect(events()).toEqual([[handle(2), "update"], [handle(2), "end"]]);
    w.card("a2", 4);
    await w.pusher.look();
    expect(events().at(-1)).toEqual([handle(4), "update"]);
  });

  it("a handle given up after the phone registered another: the new one stays, and the push goes with it (review #1609)", async () => {
    let n = 0;
    const w = world({ handles: { alert: true }, answer: () => {
      if (++n === 1) { w.targets.register("p1", { relay: RELAY, alert: handle(7) }); return { status: 410, body: { error: "expired" } }; }
      return { status: 200, body: { sent: true } };
    } });
    await w.pusher.look();
    w.set([waiting("t1")]);
    await w.pusher.look();
    expect([w.targets.get("p1")!.alert, w.targets.get("p1")!.lastError]).toEqual([handle(7), null]);
    await w.pusher.look();
    expect(w.sent.map((r) => [r.handle, opened(r).terminal])).toEqual([[handle(1), "t1"], [handle(7), "t1"]]);
  });
});

describe("a relay with a certificate of its own (#1720)", () => {
  async function relayAt(answer: (path: string, body: string) => { status: number; json: unknown; headers?: Record<string, string> }) {
    const dir = home();
    const tls = ensureTls(dir);
    const seen: string[] = [];
    const server = createHttpsServer({ cert: tls.cert, key: tls.key }, (req, res) => {
      let body = "";
      req.on("data", (c) => { body += c; });
      req.on("end", () => {
        seen.push(`${req.method} ${req.url} ${body}`);
        const a = answer(req.url ?? "", body);
        res.writeHead(a.status, { "content-type": "application/json", ...a.headers });
        res.end(JSON.stringify(a.json));
      });
    });
    await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
    closers.push(() => { server.close(); server.closeAllConnections(); });
    return { url: `https://127.0.0.1:${(server.address() as AddressInfo).port}`, fingerprint: tls.fingerprint, seen };
  }

  it("is seen when saved: its fingerprint; none for http on this Mac; an error out of reach", async () => {
    const r = await relayAt(() => ({ status: 200, json: { ok: true } }));
    expect(await probeRelay(r.url)).toBe(r.fingerprint);
    expect(r.fingerprint).toMatch(/^[0-9a-f]{64}$/);
    expect(await probeRelay("http://127.0.0.1:9")).toBeNull();
    const closed = createNetServer();
    await new Promise<void>((done) => closed.listen(0, "127.0.0.1", done));
    const port = (closed.address() as AddressInfo).port;
    await new Promise((done) => closed.close(done));
    await expect(probeRelay(`https://127.0.0.1:${port}`)).rejects.toThrow(/ECONNREFUSED/);
  });

  it("is pushed to only while it shows that certificate: nothing at all sent to another", async () => {
    const r = await relayAt((path) => path === "/v1/push" ? { status: 429, json: { error: "too-many" }, headers: { "retry-after": "7" } } : { status: 404, json: {} });
    expect(await relaySend(r.url, { handle: "h" }, r.fingerprint)).toEqual({ status: 429, body: { error: "too-many" }, retryAfterMs: 7000 });
    expect(r.seen).toEqual([`POST /v1/push {"handle":"h"}`]);
    await expect(relaySend(r.url, { handle: "h" }, PIN)).rejects.toThrow(/证书不是保存时记下的那张/);
    expect(r.seen).toHaveLength(1);
    // Without its fingerprint, the system's trust: refused.
    await expect(relaySend(r.url, { handle: "h" }, null)).rejects.toThrow();
    expect(r.seen).toHaveLength(1);
  });
});
