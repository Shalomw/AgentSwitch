/** Apple's push service: what the relay sends on, over HTTP/2, with a provider token it signs with the developer
 *  team's key (a `.p8` from the developer site). No dependency: node's http2 and crypto. */

import { connect, constants, type ClientHttp2Session, type SecureClientSessionOptions } from "node:http2";
import { createPrivateKey, sign, type KeyObject } from "node:crypto";

/** The team's key for Apple's push service: its id (10 characters, from the file's name), the team's id, the key. */
export type ApnsKey = { readonly keyId: string; readonly teamId: string; readonly key: string };
/** Where a token is from: a TestFlight or App Store build's is production's, a build put on the phone from Xcode
 *  sandbox's. */
export type ApnsEnv = "production" | "sandbox";

export const APNS_ORIGINS: Readonly<Record<ApnsEnv, string>> = {
  production: "https://api.push.apple.com",
  sandbox: "https://api.sandbox.push.apple.com",
};

/** Apple takes a token for up to an hour and refuses one made again within 20 minutes: made anew after 50. */
const TOKEN_MS = 50 * 60_000;
/** A send that has no answer by then is given up (the next one connects again). */
const SEND_MS = 15_000;

/** The key as a key to sign with; throws, saying why, when it is not one. */
export function checkKey(k: ApnsKey): KeyObject {
  if (!/^[A-Z0-9]{10}$/.test(k.keyId)) throw new Error("APNS_KEY_ID: 10 upper-case letters or digits (the part after AuthKey_ in the file's name)");
  if (!/^[A-Z0-9]{10}$/.test(k.teamId)) throw new Error("APNS_TEAM_ID: 10 upper-case letters or digits (Membership on the developer site)");
  let key: KeyObject;
  try { key = createPrivateKey(k.key); } catch { throw new Error("APNS_KEY_FILE: not a key that can be read (the .p8 from the developer site)"); }
  if (key.asymmetricKeyType !== "ec" || key.asymmetricKeyDetails?.namedCurve !== "prime256v1") throw new Error("APNS_KEY_FILE: not an Apple push key (a P-256 EC private key)");
  // Signed once, so a key that cannot sign is refused at the start rather than at the first push.
  jwtFor(k, key, Date.now());
  return key;
}

/** The provider token Apple asks for (ES256, `kid` the key's id, `iss` the team's, `iat` now). */
export function jwtFor(k: ApnsKey, key: KeyObject, now: number): string {
  const part = (o: object) => Buffer.from(JSON.stringify(o)).toString("base64url");
  const head = `${part({ alg: "ES256", kid: k.keyId })}.${part({ iss: k.teamId, iat: Math.floor(now / 1000) })}`;
  const sig = sign("sha256", Buffer.from(head), { key, dsaEncoding: "ieee-p1363" });
  return `${head}.${sig.toString("base64url")}`;
}

export type ApnsPush = {
  /** The device's token (hex), a Live Activity's, or a push-to-start one. */
  readonly token: string;
  readonly env: ApnsEnv;
  /** The app's bundle id, or `<bundle>.push-type.liveactivity` for a Live Activity. */
  readonly topic: string;
  readonly type: "alert" | "liveactivity";
  /** 10: at once (Apple counts these for a Live Activity); 5: when it suits the phone. */
  readonly priority: 5 | 10;
  /** The payload as it is to be sent: JSON. */
  readonly body: string;
  /** Apple keeps only the last of one id for a phone that is off. */
  readonly collapseId?: string;
  /** Seconds since 1970 after which Apple stops trying; 0: once, now or never. */
  readonly expiration?: number;
};

/** What Apple said: sent; or not, and whether the token is no more (the app was removed, or the token replaced). */
export type ApnsResult =
  | { readonly ok: true }
  | { readonly ok: false; readonly status: number; readonly reason: string; readonly gone: boolean; readonly retryAfterMs?: number };

export type ApnsClientOptions = {
  readonly key: ApnsKey;
  /** Tests: another server for each environment (`http://` for one without TLS), and how to trust it. */
  readonly origins?: Partial<Record<ApnsEnv, string>>;
  readonly tls?: SecureClientSessionOptions;
  readonly now?: () => number;
  readonly log?: (line: string) => void;
};

export class ApnsClient {
  private readonly sessions = new Map<string, ClientHttp2Session>();
  private signed: { readonly token: string; readonly at: number } | null = null;
  private readonly opts: ApnsClientOptions;
  private readonly signer: KeyObject;
  private readonly now: () => number;
  private readonly log: (line: string) => void;

  constructor(opts: ApnsClientOptions) {
    this.opts = opts;
    this.signer = checkKey(opts.key);
    this.now = opts.now ?? Date.now;
    this.log = opts.log ?? console.error;
  }

  async send(push: ApnsPush): Promise<ApnsResult> {
    const first = await this.once(push, false);
    // A token Apple holds too old (a clock that jumped): made anew, once.
    if (!first.ok && first.status === 403 && (first.reason === "ExpiredProviderToken" || first.reason === "InvalidProviderToken")) return this.once(push, true);
    return first;
  }

  /** Every connection closed. */
  close(): void {
    for (const s of this.sessions.values()) s.close();
    this.sessions.clear();
  }

  private token(fresh: boolean): string {
    const s = this.signed;
    if (!fresh && s && this.now() - s.at < TOKEN_MS) return s.token;
    const at = this.now();
    const token = jwtFor(this.opts.key, this.signer, at);
    this.signed = { token, at };
    return token;
  }

  private session(origin: string): ClientHttp2Session {
    const was = this.sessions.get(origin);
    if (was && !was.closed && !was.destroyed) return was;
    const s = connect(origin, this.opts.tls ?? {});
    const forget = () => { if (this.sessions.get(origin) === s) this.sessions.delete(origin); };
    s.on("error", (err) => { this.log(`apns: connection: ${err.message}`); forget(); });
    s.on("goaway", forget);
    s.on("close", forget);
    // Not what keeps the relay running.
    s.unref();
    this.sessions.set(origin, s);
    return s;
  }

  private once(push: ApnsPush, fresh: boolean): Promise<ApnsResult> {
    const token = this.token(fresh);
    const origin = this.opts.origins?.[push.env] ?? APNS_ORIGINS[push.env];
    return new Promise((resolve) => {
      let settled = false;
      let req: ReturnType<ClientHttp2Session["request"]> | undefined;
      const done = (r: ApnsResult) => { if (!settled) { settled = true; clearTimeout(timer); resolve(r); } };
      const timer = setTimeout(() => { req?.close(constants.NGHTTP2_CANCEL); done({ ok: false, status: 0, reason: "Timeout", gone: false }); }, SEND_MS);
      timer.unref();
      try {
        req = this.session(origin).request({
          [constants.HTTP2_HEADER_METHOD]: "POST",
          [constants.HTTP2_HEADER_PATH]: `/3/device/${push.token}`,
          authorization: `bearer ${token}`,
          "apns-topic": push.topic,
          "apns-push-type": push.type,
          "apns-priority": String(push.priority),
          ...(push.expiration !== undefined ? { "apns-expiration": String(push.expiration) } : {}),
          ...(push.collapseId ? { "apns-collapse-id": push.collapseId } : {}),
          "content-type": "application/json",
        });
      } catch (err) {
        done({ ok: false, status: 0, reason: `Unsent: ${(err as Error).message}`, gone: false });
        return;
      }
      let status = 0;
      let retryAfter: string | undefined;
      const chunks: Buffer[] = [];
      req.on("response", (headers) => {
        status = Number(headers[constants.HTTP2_HEADER_STATUS] ?? 0);
        const r = headers["retry-after"];
        retryAfter = Array.isArray(r) ? r[0] : r;
      });
      req.on("data", (chunk: Buffer) => { if (chunks.length < 16) chunks.push(chunk); });
      req.on("error", (err) => done({ ok: false, status: 0, reason: `Unsent: ${err.message}`, gone: false }));
      req.on("end", () => {
        if (status === 200) { done({ ok: true }); return; }
        let reason = "Unknown";
        try { reason = String((JSON.parse(Buffer.concat(chunks).toString("utf8")) as { reason?: unknown }).reason ?? reason); } catch { /* no reason given */ }
        const seconds = Number(retryAfter);
        done({
          ok: false, status, reason,
          gone: status === 410 || reason === "BadDeviceToken" || reason === "Unregistered" || reason === "DeviceTokenNotForTopic",
          ...(Number.isFinite(seconds) && seconds > 0 ? { retryAfterMs: seconds * 1000 } : {}),
        });
      });
      req.end(push.body);
    });
  }
}
