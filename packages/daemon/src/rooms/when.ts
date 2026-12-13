/**
 * A point in time as a member or the user writes it for reading a room's history by time (user #554: 消息记录要支持用
 * 一段时间戳来筛选): ms since 1970 (or seconds), an ISO date or time (`2026-12-13`, `2026-12-13T13:40`), the room's
 * own `MM-DD HH:MM` (as room_read prints it), `HH:MM` (today, or yesterday when that is still to come), or a span
 * back from now (`30m`, `2h`, `3d`, with or without a leading `-`). Local time throughout. `end`: a bare day means
 * its last moment, a bare minute its last second. Undefined: not a time.
 */
export function when(v: unknown, now: number = Date.now(), end = false): number | undefined {
  if (typeof v === "number" && Number.isFinite(v) && v > 0) return v < 1e11 ? v * 1000 : v;
  if (typeof v !== "string") return undefined;
  const s = v.trim();
  if (!s) return undefined;
  if (/^\d{10,13}$/.test(s)) return when(Number(s), now, end);
  const ago = /^-?(\d+(?:\.\d+)?)\s*(m|min|h|d)$/i.exec(s);
  if (ago) return now - Number(ago[1]) * ({ m: 60_000, min: 60_000, h: 3_600_000, d: 86_400_000 }[ago[2]!.toLowerCase() as "m"]);
  const today = new Date(now);
  const at = (y: number, mo: number, d: number, h: number | undefined, mi: number | undefined): number => {
    if (h === undefined) return end ? new Date(y, mo, d, 23, 59, 59, 999).getTime() : new Date(y, mo, d).getTime();
    return new Date(y, mo, d, h, mi ?? 0, end ? 59 : 0, end ? 999 : 0).getTime();
  };
  const full = /^(\d{4})-(\d{1,2})-(\d{1,2})(?:[ T](\d{1,2}):(\d{2})(?::\d{2}(?:\.\d+)?)?)?$/.exec(s);
  if (full) return at(Number(full[1]), Number(full[2]) - 1, Number(full[3]), full[4] === undefined ? undefined : Number(full[4]), full[5] === undefined ? undefined : Number(full[5]));
  const short = /^(\d{1,2})-(\d{1,2})(?:\s+(\d{1,2}):(\d{2}))?$/.exec(s);
  if (short) {
    let t = at(today.getFullYear(), Number(short[1]) - 1, Number(short[2]), short[3] === undefined ? undefined : Number(short[3]), short[4] === undefined ? undefined : Number(short[4]));
    if (t > now + 86_400_000) t = at(today.getFullYear() - 1, Number(short[1]) - 1, Number(short[2]), short[3] === undefined ? undefined : Number(short[3]), short[4] === undefined ? undefined : Number(short[4]));
    return t;
  }
  const clock = /^(\d{1,2}):(\d{2})$/.exec(s);
  if (clock) {
    let t = at(today.getFullYear(), today.getMonth(), today.getDate(), Number(clock[1]), Number(clock[2]));
    if (t > now) t -= 86_400_000;
    return t;
  }
  const iso = Date.parse(s);
  return Number.isNaN(iso) ? undefined : iso;
}
