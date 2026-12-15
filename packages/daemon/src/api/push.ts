/** Pushing to the paired iPhones (docs/push-v0.md): how this Mac does it, set on the Mac (local only: `/push/settings`
 *  is not among the remote routes, and a paired device is refused here too); and the phones telling it what lets it
 *  push to them. */

import type { Hono } from "hono";
import { z } from "zod";
import { remoteCaller } from "../core/caller.js";
import { probeRelay } from "../push/relayTls.js";
import { kidOf } from "../push/seal.js";
import { PushSettingsError, relayAddress } from "../push/settings.js";
import type { PushTarget } from "../push/targets.js";
import type { PushChoice } from "../push/settings.js";
import { parseBody, type ApiDeps } from "./shared.js";

/** A handle the phone made with its relay's permission: `h1.<phone>.<sealed>`, opaque here. */
const Handle = z.string().max(1024).regex(/^h1\.[1-9][A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{40,}$/, "not a push handle");

const Registration = z.object({
  key: z.object({ id: z.string().regex(/^[0-9a-f]{8}$/, "not a key id"), secret: z.string().max(64) }).strict().nullable().optional(),
  relay: z.string().max(500).optional(),
  alert: Handle.nullable().optional(),
  start: Handle.nullable().optional(),
  activity: z.object({ id: z.string().min(1).max(200), handle: Handle }).strict().nullable().optional(),
  look: z.object({ classic: z.boolean().optional(), pictures: z.array(z.string().regex(/^[0-9a-f]{12}$/)).max(200).optional() }).strict().optional(),
  // `quiet`: a phone of 1.5.19 says it has a sound of silence, to a Mac that answered `quiet` — taken and let be: the
  // island alerts with the phone's own sound now, and only for what is the user's (user #2223, #2235).
  alerts: z.object({ needsYou: z.boolean().optional(), mentions: z.boolean().optional(), quiet: z.boolean().optional() }).strict().optional(),
}).strict();

/** The phone's app in front, or gone behind (user #2235). */
const Front = z.object({ front: z.boolean() }).strict();

const Settings = z.object({ mode: z.enum(["phone", "relay"]), relay: z.string().max(500).optional() }).strict();

/** Whether this Mac pushes the phone's notifications now: through the relay chosen, with a key and the handle for
 *  notifications. Only then does the phone leave telling them to the Mac — a card's handles alone tell nothing
 *  (review #1613: a phone with only those stopped its own notifications, and none came). */
export const pushing = (t: PushTarget, choice: PushChoice): boolean =>
  choice.mode === "relay" && !!choice.relay && t.relay === choice.relay && !!t.key && !!t.alert;

/** The phone's card (its Live Activity) this Mac keeps now, by its id: through the relay chosen, with a key and the
 *  card's handle; null — none. The phone leaves ending that one to the Mac, whatever is said of the notifications
 *  (review #2023: a phone with the card's handles alone ended it before the Mac did); another — one of its own
 *  without a handle, one not yet told of — it ends itself (#2036). */
export const cardKept = (t: PushTarget, choice: PushChoice): string | null =>
  choice.mode === "relay" && !!choice.relay && t.relay === choice.relay && !!t.key && t.activity ? t.activity.id : null;

export function mountPush(app: Hono, deps: ApiDeps): void {
  const off = { error: "这个节点的服务不能推送（需要更新 AgentSwitch）" };
  /** Each save's number, taken as it comes in: one whose relay answered after a later save began is not taken (review
   *  #1783), nor one whose words came after a later one's (review #1813). `taken`: the latest one asked for rightly. */
  let saves = 0, taken = 0;

  app.get("/push/settings", (c) => {
    if (remoteCaller(c.env)) return c.json({ error: "只有这台 Mac 能看推送设置" }, 403);
    const push = deps.push;
    if (!push) return c.json(off, 503);
    const choice = push.settings.get();
    // A phone's last error as the Settings page shows it: one kept by a service of before ends with no 。 either
    // (review #1850).
    const phones = push.targets.all().flatMap((t) => {
      const name = push.deviceName(t.deviceId);
      if (name === null) return [];
      return [{ device: t.deviceId, name, pushing: pushing(t, choice), ...(t.lastPushAt !== null ? { lastPushAt: t.lastPushAt } : {}), ...(t.lastError !== null ? { lastError: t.lastError.replace(/。$/, "") } : {}) }];
    });
    return c.json({ mode: choice.mode, relay: choice.relay, pin: choice.pin, phones });
  });

  app.put("/push/settings", async (c) => {
    if (remoteCaller(c.env)) return c.json({ error: "只有这台 Mac 能改推送设置" }, 403);
    const push = deps.push;
    if (!push) return c.json(off, 503);
    const mine = ++saves;
    const body = await parseBody(c, Settings);
    if (!body.ok) return c.json({ error: body.error }, 400);
    // The address is the one asked for now, not whatever is kept once the relay answered. One wrong here is refused
    // before it counts as the latest (review #1830: the one before it was refused too, and nothing was saved).
    let relay: string | null;
    try { relay = push.settings.relayFor(body.data); }
    catch (err) { if (err instanceof PushSettingsError) return c.json({ error: err.message }, 400); throw err; }
    taken = Math.max(taken, mine);
    const late = () => mine < taken;
    const stale = { error: "推送设置刚被另一次保存改过，这次的没有采用" };
    if (late()) return c.json(stale, 409);
    try {
      // Relay mode: what the relay shows now is what it must show from now on (a certificate of its own), or nothing
      // (one the system trusts). One out of reach is not saved: its certificate would be taken on trust later.
      let pin: string | null | undefined;
      if (body.data.mode === "relay" && relay) {
        try { pin = await (push.probe ?? probeRelay)(relay); }
        catch (err) { return c.json({ error: `连不上中转服务器（${(err as Error).message}），没有保存` }, 502); }
        if (late()) return c.json(stale, 409);
      }
      push.settings.set({ mode: body.data.mode, ...(relay !== null ? { relay } : {}), ...(pin !== undefined ? { pin } : {}) });
    } catch (err) {
      if (err instanceof PushSettingsError) return c.json({ error: err.message }, 400);
      throw err;
    }
    return c.body(null, 204);
  });

  // A paired iPhone: the key its pushes are sealed with, the handles for this Mac's relay; told back how this Mac
  // pushes. Not a node, not this Mac.
  app.post("/push/register", async (c) => {
    const caller = remoteCaller(c.env);
    if (!caller || caller.platform !== "ios") return c.json({ error: "只有配对的 iPhone 能登记推送" }, 403);
    const push = deps.push;
    if (!push) return c.json(off, 503);
    const body = await parseBody(c, Registration);
    if (!body.ok) return c.json({ error: body.error }, 400);
    const r = body.data;
    const choice = push.settings.get();
    let key: { id: string; secret: Buffer } | null | undefined;
    if (r.key) {
      const secret = Buffer.from(r.key.secret, "base64");
      if (secret.length !== 32 || kidOf(secret) !== r.key.id) return c.json({ error: "推送钥匙和它的编号对不上" }, 400);
      key = { id: r.key.id, secret };
    } else key = r.key;
    // Handles are good only with the relay that gave the phone its permission: this Mac's.
    const handles = r.alert || r.start || r.activity;
    let relay: string | undefined;
    if (r.relay !== undefined || handles) {
      try { relay = r.relay === undefined ? undefined : relayAddress(r.relay); } catch { relay = undefined; }
      if (relay === undefined || relay !== choice.relay) return c.json({ error: "这些推送许可不是这台 Mac 的中转服务器的", relay: choice.relay, relayPin: choice.relay ? choice.pin : null }, 409);
    }
    const t = push.targets.register(caller.deviceId, {
      ...(key !== undefined ? { key } : {}),
      ...(relay !== undefined ? { relay } : {}),
      ...(r.alert !== undefined ? { alert: r.alert } : {}),
      ...(r.start !== undefined ? { start: r.start } : {}),
      ...(r.activity !== undefined ? { activity: r.activity } : {}),
      ...(r.look ? { look: { ...(r.look.classic !== undefined ? { classic: r.look.classic } : {}), ...(r.look.pictures ? { pictures: r.look.pictures } : {}) } } : {}),
      ...(r.alerts ? { alerts: { ...(r.alerts.needsYou !== undefined ? { needsYou: r.alerts.needsYou } : {}), ...(r.alerts.mentions !== undefined ? { mentions: r.alerts.mentions } : {}) } } : {}),
    });
    // `newPermit`: the relay did not take a handle the phone made — it gets a new permit before it makes them again.
    // `relayPin`: the relay's own certificate, the one the phone gets its permit from and gives it up to; null — the
    // system's trust — said, not left out: a Mac before said nothing, and the phone keeps what it had (ios #1743).
    const relayed = choice.mode === "relay";
    // `results`: this Mac tells the phone of its terminals' turns' ends itself (on the card, or as a notification when
    // no card can show one, review #2260): the phone does not as well (ios #2269); a Mac before says nothing of it.
    return c.json({ mode: choice.mode, relay: relayed ? choice.relay : null, pushing: pushing(t, choice), card: cardKept(t, choice), relayPin: relayed ? choice.pin : null, results: true, ...(t.newPermit && relayed ? { newPermit: true } : {}) });
  });

  // A paired iPhone's app came to the front or went behind: while in front, what this Mac pushes to its card alerts for
  // nothing — its island shows nothing of its own app (user #2223, #2235). Said again every 30 s while it is; a word
  // that it is holds a minute (targets.ts FRONT_MS). A Mac before answers 404: the phone says it no more there.
  app.post("/push/front", async (c) => {
    const caller = remoteCaller(c.env);
    if (!caller || caller.platform !== "ios") return c.json({ error: "只有配对的 iPhone 能说它在前台" }, 403);
    const push = deps.push;
    if (!push) return c.json(off, 503);
    const body = await parseBody(c, Front);
    if (!body.ok) return c.json({ error: body.error }, 400);
    push.targets.front(caller.deviceId, body.data.front);
    return c.body(null, 204);
  });
}
