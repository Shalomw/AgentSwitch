// The formats shared by the phone, the Mac service and the relay, written out with fixed keys and nonces:
//   node packages/push-relay/scripts/make-vectors.mjs packages/ios-app/Tests/Fixtures/push/vectors.json
// The three sides' tests check them (docs/push-v0.md §2); a change of format writes them again.
import { createCipheriv, createHash, createHmac } from "node:crypto";
import { deflateRawSync } from "node:zlib";
import { writeFileSync } from "node:fs";

const bytes = (seed, n) => { const out = Buffer.alloc(n); let h = createHash("sha256").update(seed).digest(); let i = 0; while (i < n) { for (const b of h) { if (i < n) out[i++] = b; } h = createHash("sha256").update(h).digest(); } return out; };
const gcm = (key, nonce, plain, aad) => { const c = createCipheriv("aes-256-gcm", key, nonce); c.setAAD(Buffer.from(aad, "utf8")); const ct = Buffer.concat([c.update(plain), c.final()]); return Buffer.concat([nonce, ct, c.getAuthTag()]); };

const e2e = [];
const key1 = bytes("e2e key one", 32), key2 = bytes("e2e key two", 32);
const kid = (k) => createHash("sha256").update(k).digest().subarray(0, 4).toString("hex");
const liveJson = JSON.stringify({ rows: [{ doing: "Answer", id: "t-q", model: "Claude Code", needsYou: true, startedAt: 787095180.25, step: "目录分三级还是两级？", title: "docs-plan" }], running: 0, waiting: 1 });
const alertJson = JSON.stringify({ kind: "needsYou", title: "docs-plan", body: "Bash: npm test", terminal: "t-q", at: 1765402380250 });
const mentionJson = JSON.stringify({ kind: "mention", title: "开发组", subtitle: "@lead", body: "@you 好了，请看 🔒密文 👩‍👩‍👧 \"引号\" / 斜线", room: "r-1", seq: 42, at: 1765402390000 });
for (const [about, key, purpose, json, seed] of [
  ["A Live Activity's state (purpose live).", key1, "live", liveJson, "n1"],
  ["A notification for what waits for you (purpose alert).", key1, "alert", alertJson, "n2"],
  ["A mention, with emoji, quotes and a slash, under another key.", key2, "alert", mentionJson, "n3"],
]) {
  const nonce = bytes(seed, 12);
  const deflated = deflateRawSync(Buffer.from(json, "utf8"));
  const sealed = gcm(key, nonce, deflated, `agentswitch.push.v1.${purpose}`).toString("base64");
  e2e.push({ about, key: key.toString("base64"), kid: kid(key), purpose, nonce: nonce.toString("base64"), json, deflated: deflated.toString("base64"), sealed, envelope: { v: 1, k: kid(key), s: sealed } });
}

const master1 = bytes("relay master one", 32), master2 = bytes("relay master two", 32);
const phoneSecret = (master, id) => createHmac("sha256", master).update(`agentswitch.relay.phone.${id}`, "utf8").digest();
const phones = [];
for (const [epoch, master, seed] of [[1, master1, "p1"], [2, master2, "p2"]]) {
  const random = bytes(seed, 16);
  const phone = `${epoch}${random.toString("base64url")}`;
  phones.push({ epoch, random: random.toString("base64url"), phone, secret: phoneSecret(master, phone).toString("base64url") });
}
const handles = [];
for (const [about, p, body, seed] of [
  ["A device token, for notifications.", phones[1], { kind: "alert", token: "a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90", env: "production", until: 1768000000 }, "h1"],
  ["A push-to-start token.", phones[1], { kind: "start", token: "0f1e2d3c4b5a69788796a5b4c3d2e1f00f1e2d3c4b5a69788796a5b4c3d2e1f0", env: "sandbox", until: 1768000000 }, "h2"],
  ["A Live Activity's token, from a phone of the older epoch.", phones[0], { kind: "activity", token: "deadbeefcafebabe0123456789abcdefdeadbeefcafebabe0123456789abcdef", env: "production", until: 1768000000 }, "h3"],
]) {
  const nonce = bytes(seed, 12);
  const plaintext = JSON.stringify(body);
  const secret = Buffer.from(p.secret, "base64url");
  const handle = `h1.${p.phone}.${gcm(secret, nonce, Buffer.from(plaintext, "utf8"), `agentswitch.relay.handle.v1.${p.phone}`).toString("base64url")}`;
  handles.push({ about, phone: p.phone, secret: p.secret, nonce: nonce.toString("base64"), plaintext, body, handle });
}
const revoke = phones.map((p) => ({ phone: p.phone, secret: p.secret, proof: createHmac("sha256", Buffer.from(p.secret, "base64url")).update(`agentswitch.relay.revoke.${p.phone}`, "utf8").digest().toString("base64url") }));

const out = {
  about: "Push v2's formats (push-v2-plan.md §2, docs/push-v0.md): the service's and the relay's tests and the phone's check these. Byte strings are base64 (standard) unless named base64url.",
  e2e: { aad: "agentswitch.push.v1.<purpose>", sealed: "base64(nonce[12] ‖ ciphertext ‖ tag[16]) of AES-256-GCM over the raw DEFLATE of the JSON", cases: e2e },
  relay: {
    secrets: `1:${master1.toString("base64")},2:${master2.toString("base64")}`,
    phones: { secret: "base64url(HMAC-SHA256(master[epoch], \"agentswitch.relay.phone.\" + phone)); phone = epoch + base64url(random[16])", cases: phones },
    handles: { aad: "agentswitch.relay.handle.v1.<phone>", handle: "\"h1.\" + phone + \".\" + base64url(nonce[12] ‖ ciphertext ‖ tag[16]) of AES-256-GCM over the plaintext, with the phone's secret", cases: handles },
    revoke: { proof: "base64url(HMAC-SHA256(secret, \"agentswitch.relay.revoke.\" + phone))", cases: revoke },
  },
};
writeFileSync(process.argv[2], JSON.stringify(out, null, 2) + "\n");
