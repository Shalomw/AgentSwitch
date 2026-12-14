/** A phone's permission to be pushed to through this relay (docs/push-v0.md §2.5). The relay keeps nothing per phone:
 *  a phone's secret is derived from its id and the relay's master secret of that id's epoch, and the phone makes its
 *  own handles — its push tokens sealed with that secret — for its Macs, which can neither read nor forge one. */

import { createCipheriv, createDecipheriv, createHmac, randomBytes, timingSafeEqual } from "node:crypto";

export type Kind = "alert" | "start" | "activity";
export type Env = "sandbox" | "production";
/** What a handle says: whose, which token of what kind, and until when (seconds since 1970). */
export type Handle = { readonly phone: string; readonly kind: Kind; readonly token: string; readonly env: Env; readonly until: number };
export type HandleBody = Omit<Handle, "phone">;

/** The relay's master secrets by epoch (1–9); `epoch` is the one new phones get. */
export type Secrets = { readonly byEpoch: ReadonlyMap<number, Buffer>; readonly epoch: number };

/** A handle lasts at most this long (a phone makes them for 30 days, anew at each registration). */
export const HANDLE_MAX_S = 31 * 24 * 3600;
export const HANDLE_MAX_CHARS = 1024;

const PHONE_ID = /^[1-9][A-Za-z0-9_-]{22}$/;
const TOKEN = /^[0-9a-fA-F]{16,512}$/;
const NONCE = 12, TAG = 16;

export const phoneInfo = (id: string): string => `agentswitch.relay.phone.${id}`;
export const handleAad = (id: string): string => `agentswitch.relay.handle.v1.${id}`;
export const revokeInfo = (id: string): string => `agentswitch.relay.revoke.${id}`;

export const isPhoneId = (id: unknown): id is string => typeof id === "string" && PHONE_ID.test(id);

/** The secret of a phone's id, by the master secret of its epoch; null for an epoch this relay does not have. */
export function phoneSecret(secrets: Secrets, id: string): Buffer | null {
  if (!isPhoneId(id)) return null;
  const master = secrets.byEpoch.get(Number(id[0]));
  return master ? createHmac("sha256", master).update(phoneInfo(id), "utf8").digest() : null;
}

/** A new phone: its id, in the current epoch, and its secret. `random`: tests. */
export function newPhone(secrets: Secrets, random: Buffer = randomBytes(16)): { readonly phone: string; readonly secret: Buffer } {
  const phone = `${secrets.epoch}${random.toString("base64url")}`;
  const secret = phoneSecret(secrets, phone);
  if (!secret) throw new Error(`no master secret for epoch ${secrets.epoch}`);
  return { phone, secret };
}

/** What only the phone can show to have its permission given up. */
export const revokeProof = (secret: Buffer, id: string): Buffer => createHmac("sha256", secret).update(revokeInfo(id), "utf8").digest();

export function proofHolds(secrets: Secrets, id: string, proof: unknown): boolean {
  const secret = phoneSecret(secrets, id);
  if (!secret || typeof proof !== "string") return false;
  const given = Buffer.from(proof, "base64url");
  const want = revokeProof(secret, id);
  return given.length === want.length && timingSafeEqual(given, want);
}

/** A handle as the phone makes it (the relay makes them only in tests). */
export function sealHandle(secret: Buffer, phone: string, body: HandleBody, nonce: Buffer = randomBytes(NONCE)): string {
  const cipher = createCipheriv("aes-256-gcm", secret, nonce);
  cipher.setAAD(Buffer.from(handleAad(phone), "utf8"));
  const sealed = Buffer.concat([cipher.update(JSON.stringify({ kind: body.kind, token: body.token, env: body.env, until: body.until }), "utf8"), cipher.final()]);
  return `h1.${phone}.${Buffer.concat([nonce, sealed, cipher.getAuthTag()]).toString("base64url")}`;
}

export type HandleProblem = "bad-handle" | "expired";

/** What a handle says, or why it says nothing usable: not one of this relay's, or past its time. */
export function openHandle(secrets: Secrets, handle: unknown, nowMs: number): Handle | HandleProblem {
  if (typeof handle !== "string" || handle.length > HANDLE_MAX_CHARS) return "bad-handle";
  const parts = handle.split(".");
  if (parts.length !== 3 || parts[0] !== "h1") return "bad-handle";
  const phone = parts[1]!;
  const secret = phoneSecret(secrets, phone);
  if (!secret || !/^[A-Za-z0-9_-]+$/.test(parts[2]!)) return "bad-handle";
  const blob = Buffer.from(parts[2]!, "base64url");
  if (blob.length <= NONCE + TAG) return "bad-handle";
  let body: unknown;
  try {
    const decipher = createDecipheriv("aes-256-gcm", secret, blob.subarray(0, NONCE));
    decipher.setAAD(Buffer.from(handleAad(phone), "utf8"));
    decipher.setAuthTag(blob.subarray(blob.length - TAG));
    body = JSON.parse(Buffer.concat([decipher.update(blob.subarray(NONCE, blob.length - TAG)), decipher.final()]).toString("utf8"));
  } catch {
    return "bad-handle";
  }
  if (!body || typeof body !== "object") return "bad-handle";
  const { kind, token, env, until } = body as Record<string, unknown>;
  if ((kind !== "alert" && kind !== "start" && kind !== "activity") || (env !== "sandbox" && env !== "production")) return "bad-handle";
  if (typeof token !== "string" || !TOKEN.test(token) || typeof until !== "number" || !Number.isInteger(until)) return "bad-handle";
  // Made to last longer than any may: not one a phone makes.
  if (until * 1000 > nowMs + HANDLE_MAX_S * 1000) return "bad-handle";
  if (until * 1000 <= nowMs) return "expired";
  return { phone, kind, token: token.toLowerCase(), env, until };
}

/** `RELAY_SECRETS` ("1:<base64>,2:<base64>") and `RELAY_EPOCH` (default the highest). Each secret at least 32 bytes. */
export function parseSecrets(text: string | undefined, epochText: string | undefined): Secrets {
  const byEpoch = new Map<number, Buffer>();
  for (const part of (text ?? "").split(",").map((p) => p.trim()).filter(Boolean)) {
    const m = /^([1-9]):([A-Za-z0-9+/_-]+={0,2})$/.exec(part);
    if (!m) throw new Error("RELAY_SECRETS: \"<epoch 1-9>:<base64>\", comma separated");
    const secret = Buffer.from(m[2]!, m[2]!.includes("-") || m[2]!.includes("_") ? "base64url" : "base64");
    if (secret.length < 32) throw new Error(`RELAY_SECRETS: epoch ${m[1]}'s secret is shorter than 32 bytes`);
    if (byEpoch.has(Number(m[1]))) throw new Error(`RELAY_SECRETS: epoch ${m[1]} twice`);
    byEpoch.set(Number(m[1]), secret);
  }
  if (!byEpoch.size) throw new Error("RELAY_SECRETS: none (make one with: openssl rand -base64 32)");
  const epoch = epochText ? Number(epochText) : Math.max(...byEpoch.keys());
  if (!byEpoch.has(epoch)) throw new Error(`RELAY_EPOCH: no secret for epoch ${epochText}`);
  return { byEpoch, epoch };
}
