/** The relay's HTTP API (docs/push-v0.md §2.5, §2.6): phones get a permission, give one up; Macs hand over a sealed
 *  push and a handle saying for which phone's token. What a push says is sealed for the phone alone: the relay reads
 *  only the handle, checks it and the payload's shape, and passes the payload on to Apple as it came. */

import type { IncomingMessage, ServerResponse } from "node:http";
import type { ApnsPush, ApnsResult } from "./apns.ts";
import { newPhone, openHandle, proofHolds, type Secrets } from "./handles.ts";
import { Limits } from "./limits.ts";
import type { Revoked } from "./revoked.ts";

/** Apple takes 4 KB for a notification and for a Live Activity's push. */
export const PAYLOAD_MAX_BYTES = 4096;
const BODY_MAX_BYTES = 16 * 1024;
const COLLAPSE_MAX_BYTES = 64;

export type RelayOptions = {
  readonly secrets: Secrets;
  /** The app's bundle id: the only app this relay pushes to. */
  readonly topic: string;
  /** Apple's push service; null when no key is set (permissions are given, pushes refused). */
  readonly apns: { send(push: ApnsPush): Promise<ApnsResult> } | null;
  readonly revoked: Revoked;
  /** Behind a proxy (Caddy): the caller's address is the last in X-Forwarded-For. */
  readonly trustProxy: boolean;
  readonly version: string;
  readonly now?: () => number;
  /** Tests: other limits. */
  readonly limits?: Partial<Record<"phones" | "revokes" | "pushesByAddress" | "pushesByPhone", { burst: number; perSecond: number }>>;
};

export type Relay = {
  readonly handle: (req: IncomingMessage, res: ServerResponse) => void;
  /** What happened since the last call, by outcome, for the log; null when nothing did. */
  readonly counts: () => string | null;
  /** Limits of callers not seen for a while let go; the revocations past their time. */
  readonly sweep: () => void;
};

class HttpError extends Error {
  readonly status: number;
  readonly code: string;
  readonly headers: Readonly<Record<string, string>>;
  constructor(status: number, code: string, headers: Readonly<Record<string, string>> = {}) {
    super(code);
    this.status = status;
    this.code = code;
    this.headers = headers;
  }
}

export function relay(o: RelayOptions): Relay {
  const now = o.now ?? Date.now;
  const limit = (which: keyof NonNullable<RelayOptions["limits"]>, burst: number, perSecond: number) => {
    const l = o.limits?.[which];
    return new Limits(l?.burst ?? burst, l?.perSecond ?? perSecond, now);
  };
  const phones = limit("phones", 10, 10 / 3600);
  const revokes = limit("revokes", 30, 30 / 3600);
  const byAddress = limit("pushesByAddress", 100, 50);
  const byPhone = limit("pushesByPhone", 120, 1);
  const tally = new Map<string, number>();
  const count = (what: string) => tally.set(what, (tally.get(what) ?? 0) + 1);

  const address = (req: IncomingMessage): string => {
    const forwarded = o.trustProxy ? req.headers["x-forwarded-for"] : undefined;
    const last = (Array.isArray(forwarded) ? forwarded.join(",") : forwarded)?.split(",").map((s) => s.trim()).filter(Boolean).pop();
    return last ?? req.socket.remoteAddress ?? "?";
  };
  const take = (limits: Limits, who: string) => {
    const r = limits.take(who);
    if (!r.ok) throw new HttpError(429, "too-many", { "retry-after": String(Math.max(1, Math.ceil(r.afterMs / 1000))) });
  };

  async function route(req: IncomingMessage): Promise<{ status: number; body?: object; headers?: Record<string, string> }> {
    const path = (req.url ?? "/").split("?")[0];
    if (path === "/v1/health") {
      if (req.method !== "GET") throw new HttpError(405, "method");
      return { status: 200, body: { ok: true, version: o.version, pushing: o.apns !== null } };
    }
    if (path !== "/v1/phones" && path !== "/v1/phones/revoke" && path !== "/v1/push") throw new HttpError(404, "not-found");
    if (req.method !== "POST") throw new HttpError(405, "method");

    if (path === "/v1/phones") {
      take(phones, address(req));
      await body(req);
      const { phone, secret } = newPhone(o.secrets);
      count("phones:new");
      return { status: 200, body: { phone, secret: secret.toString("base64url") } };
    }

    if (path === "/v1/phones/revoke") {
      take(revokes, address(req));
      const { phone, proof } = await body(req);
      if (typeof phone !== "string" || !proofHolds(o.secrets, phone, proof)) throw new HttpError(400, "bad-proof");
      if (!o.revoked.has(phone) && o.revoked.full) throw new HttpError(503, "revocations-full");
      o.revoked.add(phone);
      count("phones:revoked");
      return { status: 204 };
    }

    take(byAddress, address(req));
    const b = await body(req);
    const h = openHandle(o.secrets, b.handle, now());
    if (typeof h === "string") throw new HttpError(h === "expired" ? 410 : 400, h);
    if (o.revoked.has(h.phone)) throw new HttpError(410, "revoked");
    const priority = b.priority;
    if (priority !== 5 && priority !== 10) throw new HttpError(400, "bad-priority");
    const payload = b.payload;
    if (!payload || typeof payload !== "object" || Array.isArray(payload)) throw new HttpError(400, "bad-payload");
    const aps = (payload as Record<string, unknown>).aps;
    if (!aps || typeof aps !== "object" || Array.isArray(aps)) throw new HttpError(400, "bad-payload");
    const event = (aps as Record<string, unknown>).event;
    // A handle is for one kind of push: a token Apple gave for starting a Live Activity only starts one.
    const fits = h.kind === "alert" ? event === undefined : h.kind === "start" ? event === "start" : event === "update" || event === "end";
    if (!fits) throw new HttpError(400, "wrong-kind");
    const text = JSON.stringify(payload);
    if (Buffer.byteLength(text, "utf8") > PAYLOAD_MAX_BYTES) throw new HttpError(413, "too-large");
    const collapseId = b.collapseId;
    if (collapseId !== undefined && (typeof collapseId !== "string" || !collapseId || Buffer.byteLength(collapseId, "utf8") > COLLAPSE_MAX_BYTES)) throw new HttpError(400, "bad-collapse-id");
    const expiration = b.expiration;
    if (expiration !== undefined && (typeof expiration !== "number" || !Number.isInteger(expiration) || expiration < 0)) throw new HttpError(400, "bad-expiration");
    if (!o.apns) throw new HttpError(503, "no-apns-key");
    // Counted for the phone only once it would go to Apple: a Mac's mistakes are counted by its address above.
    take(byPhone, h.phone);

    const sent = await o.apns.send({
      token: h.token, env: h.env,
      topic: h.kind === "alert" ? o.topic : `${o.topic}.push-type.liveactivity`,
      type: h.kind === "alert" ? "alert" : "liveactivity",
      priority, body: text,
      ...(collapseId !== undefined ? { collapseId } : {}),
      ...(expiration !== undefined ? { expiration } : {}),
    });
    if (sent.ok) { count("push:sent"); return { status: 200, body: { sent: true } }; }
    if (sent.gone) { count("push:gone"); return { status: 200, body: { sent: false, gone: true } }; }
    count(`push:apple-${sent.status || "unsent"}`);
    if (sent.status === 429) return { status: 429, body: { sent: false, reason: sent.reason }, headers: { "retry-after": String(Math.max(1, Math.ceil((sent.retryAfterMs ?? 60_000) / 1000))) } };
    return { status: 502, body: { sent: false, reason: sent.reason } };
  }

  return {
    handle(req, res) {
      route(req).then(
        (r) => reply(res, r.status, r.body, r.headers),
        (err: unknown) => {
          if (err instanceof HttpError) { count(`refused:${err.code}`); reply(res, err.status, { error: err.code }, err.headers); return; }
          count("failed");
          console.error(`relay: ${(err as Error).message}`);
          reply(res, 500, { error: "failed" });
        },
      );
    },
    counts() {
      if (!tally.size) return null;
      const line = [...tally].sort(([a], [b]) => a.localeCompare(b)).map(([k, n]) => `${k}=${n}`).join(" ");
      tally.clear();
      return line;
    },
    sweep() {
      for (const l of [phones, revokes, byAddress, byPhone]) l.sweep();
      o.revoked.prune();
    },
  };
}

/** The request's JSON object (an empty body: an empty object). */
async function body(req: IncomingMessage): Promise<Record<string, unknown>> {
  const chunks: Buffer[] = [];
  let size = 0;
  for await (const chunk of req as AsyncIterable<Buffer>) {
    size += chunk.length;
    if (size > BODY_MAX_BYTES) throw new HttpError(413, "too-large");
    chunks.push(chunk);
  }
  if (!size) return {};
  let parsed: unknown;
  try { parsed = JSON.parse(Buffer.concat(chunks).toString("utf8")); } catch { throw new HttpError(400, "bad-json"); }
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) throw new HttpError(400, "bad-json");
  return parsed as Record<string, unknown>;
}

function reply(res: ServerResponse, status: number, body?: object, headers: Readonly<Record<string, string>> = {}): void {
  if (res.headersSent) return;
  const text = body === undefined ? "" : JSON.stringify(body);
  res.writeHead(status, { ...headers, "cache-control": "no-store", ...(body === undefined ? {} : { "content-type": "application/json; charset=utf-8" }) });
  res.end(text);
}
