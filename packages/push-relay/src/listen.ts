/** How the relay is reached (docs/push-v0.md §3.1): HTTP, behind a proxy that does HTTPS with a domain's certificate
 *  (deploy/docker-compose.yml); or HTTPS itself, with a certificate of its own (`TLS_CERT_FILE`, `TLS_KEY_FILE`;
 *  deploy/docker-compose.direct.yml) — a server with no domain name. Nobody vouches for such a certificate: each Mac
 *  keeps its fingerprint when the relay is saved there and tells it its phones, and both reach the relay only when it
 *  shows that one. The fingerprint is SHA-256 of the certificate's DER, lowercase hex, as a Mac's at pairing. */

import { createHash, createPrivateKey, X509Certificate } from "node:crypto";
import { readFileSync } from "node:fs";
import { createServer as createHttp, type RequestListener } from "node:http";
import { createServer as createHttps } from "node:https";

export type Listener = {
  readonly server: ReturnType<typeof createHttp> | ReturnType<typeof createHttps>;
  /** The certificate's fingerprint when the relay does HTTPS itself; null: HTTP. */
  readonly fingerprint: string | null;
};

export function listener(env: NodeJS.ProcessEnv, handle: RequestListener): Listener {
  const certFile = env.TLS_CERT_FILE, keyFile = env.TLS_KEY_FILE;
  if (!certFile && !keyFile) return { server: createHttp(handle), fingerprint: null };
  if (!certFile || !keyFile) throw new Error("TLS_CERT_FILE and TLS_KEY_FILE go together");
  const cert = readFileSync(certFile, "utf8");
  const key = readFileSync(keyFile, "utf8");
  // The first certificate in the file is the one shown first: the one the Macs keep.
  const leaf = new X509Certificate(cert);
  if (!leaf.checkPrivateKey(createPrivateKey(key))) throw new Error("TLS_KEY_FILE is not the key of TLS_CERT_FILE's certificate");
  return { server: createHttps({ cert, key, minVersion: "TLSv1.2" }, handle), fingerprint: createHash("sha256").update(leaf.raw).digest("hex") };
}
