/** What a push says, sealed for the phone alone (docs/push-v0.md §2.2): AES-256-GCM with the key the phone gave its
 *  Macs, over the JSON's raw DEFLATE, bound to what it is for. Apple and the relay pass it on without reading it; the
 *  phone's widget and notification extension open it. */

import { createCipheriv, createDecipheriv, createHash, createHmac, randomBytes } from "node:crypto";
import { deflateRawSync, inflateRawSync } from "node:zlib";

export type Purpose = "live" | "alert";
/** As it goes in a push: the format, the key's id, the sealed bytes (base64). */
export type Envelope = { readonly v: 1; readonly k: string; readonly s: string };

const NONCE = 12, TAG = 16;

/** A key's id: the first 4 bytes of its SHA-256, hex. */
export const kidOf = (key: Buffer): string => createHash("sha256").update(key).digest().subarray(0, 4).toString("hex");

const aad = (purpose: Purpose): Buffer => Buffer.from(`agentswitch.push.v1.${purpose}`, "utf8");

/** `json` sealed with `key` for `purpose`. `nonce`: tests. */
export function seal(key: Buffer, purpose: Purpose, json: string, nonce: Buffer = randomBytes(NONCE)): Envelope {
  const cipher = createCipheriv("aes-256-gcm", key, nonce);
  cipher.setAAD(aad(purpose));
  const sealed = Buffer.concat([cipher.update(deflateRawSync(Buffer.from(json, "utf8"))), cipher.final()]);
  return { v: 1, k: kidOf(key), s: Buffer.concat([nonce, sealed, cipher.getAuthTag()]).toString("base64") };
}

/** What the phone does: the JSON, or null when no key of these is the envelope's or it was not sealed for `purpose`. */
export function openEnvelope(keys: readonly Buffer[], e: Envelope, purpose: Purpose): string | null {
  const key = keys.find((k) => kidOf(k) === e.k);
  if (!key) return null;
  const blob = Buffer.from(e.s, "base64");
  if (blob.length < NONCE + TAG) return null;
  try {
    const decipher = createDecipheriv("aes-256-gcm", key, blob.subarray(0, NONCE));
    decipher.setAAD(aad(purpose));
    decipher.setAuthTag(blob.subarray(blob.length - TAG));
    return inflateRawSync(Buffer.concat([decipher.update(blob.subarray(NONCE, blob.length - TAG)), decipher.final()])).toString("utf8");
  } catch {
    return null;
  }
}

/** An id that says nothing outside (a notification's thread, what replaces what): the same for the same `text` and
 *  key, 16 hex digits. */
export const opaque = (key: Buffer, text: string): string => createHmac("sha256", key).update(text, "utf8").digest().subarray(0, 8).toString("hex");
