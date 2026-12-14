/** A relay with a certificate of its own (docs/push-v0.md §3.1: a server with no domain name, HTTPS done by the relay
 *  itself). Nobody vouches for it, so the Mac takes its fingerprint when the relay is saved (`probeRelay`) and reaches
 *  it only when it shows that one (`pinnedPost`); the phones get it in the register answer (`relayPin`). A relay whose
 *  certificate the system trusts (a domain's) needs none: null. The fingerprint is SHA-256 of the certificate's DER,
 *  lowercase hex, as a Mac's at pairing. */

import { createHash, timingSafeEqual } from "node:crypto";
import type { IncomingMessage } from "node:http";
import { request } from "node:https";
import { isIP } from "node:net";
import type { Duplex } from "node:stream";
import { connect, type TLSSocket } from "node:tls";

/** The fingerprint the relay showed, or null when the system trusts its certificate (for its name). */
export type RelayProbe = (relay: string) => Promise<string | null>;

const PROBE_MS = 10_000;
const ANSWER_MAX_BYTES = 64 * 1024;
export const PIN = /^[0-9a-f]{64}$/;

const fingerprintOf = (raw: Buffer): string => createHash("sha256").update(raw).digest("hex");

function endpoint(relay: string): { readonly host: string; readonly port: number } {
  const url = new URL(relay);
  return { host: url.hostname.replace(/^\[(.*)\]$/, "$1"), port: Number(url.port || 443) };
}

/** A TLS connection to the relay, its certificate not judged here: `authorized` says whether the system trusts it. */
function open(host: string, port: number, signal: AbortSignal): Promise<TLSSocket> {
  return new Promise((done, fail) => {
    const socket = connect({ host, port, rejectUnauthorized: false, ALPNProtocols: ["http/1.1"], ...(isIP(host) ? {} : { servername: host }) });
    const stop = (): void => { socket.destroy(); fail(new Error("没有回应")); };
    if (signal.aborted) { stop(); return; }
    signal.addEventListener("abort", stop, { once: true });
    socket.once("secureConnect", () => { signal.removeEventListener("abort", stop); done(socket); });
    socket.once("error", (err) => { signal.removeEventListener("abort", stop); socket.destroy(); fail(err); });
  });
}

/** What the relay at this address shows: null for `http://` (this Mac only) and for a certificate the system trusts;
 *  otherwise its fingerprint, to be kept. Throws when it cannot be reached. */
export const probeRelay: RelayProbe = async (relay) => {
  if (!relay.startsWith("https://")) return null;
  const { host, port } = endpoint(relay);
  const socket = await open(host, port, AbortSignal.timeout(PROBE_MS));
  try {
    if (socket.authorized) return null;
    const cert = socket.getPeerX509Certificate();
    if (!cert) throw new Error("没有给出证书");
    return fingerprintOf(cert.raw);
  } finally {
    socket.destroy();
  }
};

/** Whether this socket's certificate is the pinned one. */
function shows(socket: TLSSocket, pin: string): boolean {
  const cert = socket.getPeerX509Certificate();
  if (!cert) return false;
  const shown = Buffer.from(fingerprintOf(cert.raw), "hex"), want = Buffer.from(pin, "hex");
  return shown.length === want.length && timingSafeEqual(shown, want);
}

export type Answer = { readonly status: number; readonly body: string; readonly headers: IncomingMessage["headers"] };

/** POST JSON to a relay that must show the pinned certificate: the request leaves only on a connection that has shown
 *  it (nothing at all is written before). No redirect followed; `signal` bounds all of it. */
export function pinnedPost(url: string, json: string, pin: string, signal: AbortSignal): Promise<Answer> {
  const { host, port } = endpoint(url);
  return new Promise((done, fail) => {
    const req = request(url, {
      method: "POST", headers: { "content-type": "application/json", "content-length": Buffer.byteLength(json) }, signal,
      // No agent (a fresh connection each time, not kept): only then is this used.
      createConnection: (_options, made: (err: Error | null, socket: Duplex) => void) => {
        open(host, port, signal).then((socket) => {
          if (shows(socket, pin)) { made(null, socket); return; }
          socket.destroy();
          made(new Error("中转服务器的证书不是保存时记下的那张（在 Mac 上重新保存中转地址可以换成新的）"), socket);
        }, (err: Error) => made(err, null as unknown as Duplex));
        return undefined;
      },
    }, (res) => {
      if ((res.statusCode ?? 0) >= 300 && (res.statusCode ?? 0) < 400) { res.destroy(); fail(new Error(`中转服务器要求跳转（${res.statusCode}），没有跟随`)); return; }
      const parts: Buffer[] = [];
      let size = 0;
      res.on("data", (c: Buffer) => { size += c.length; if (size <= ANSWER_MAX_BYTES) parts.push(c); });
      res.on("end", () => done({ status: res.statusCode ?? 0, body: Buffer.concat(parts).toString("utf8"), headers: res.headers }));
      res.on("error", fail);
    });
    req.on("error", fail);
    req.end(json);
  });
}
