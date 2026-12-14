/** Calls and events between the service and the browser's own process (docs/browser-v0.md §10 浏览器进程), both ways,
 *  over one channel that keeps their order: an event sent before a call's answer arrives before it. A call's error
 *  comes back as its name and message (what the service shows of it), never its stack. */

export type WireError = { readonly name: string; readonly message: string };

export type Wire =
  | { readonly t: "call"; readonly id: number; readonly method: string; readonly args: readonly unknown[] }
  | { readonly t: "reply"; readonly id: number; readonly value?: unknown; readonly error?: WireError }
  | { readonly t: "event"; readonly name: string; readonly args: readonly unknown[] };

/** The way to the other side: the browser's process (worker/process.ts), or a pair in memory (the tests). */
export interface Channel {
  send(message: Wire): void;
  onMessage(listener: (message: Wire) => void): void;
  /** Called once, when the other side is gone (its process ended, the channel was closed). */
  onClose(listener: () => void): void;
  /** Ends the channel from this side: the browser's process is stopped, and this resolves once it has exited. */
  close(): Promise<void>;
  /** Resolves once the process has exited (it may outlive its channel); none: when the channel ends. */
  readonly exited?: Promise<void>;
}

/** What a call that was under way, or made after, gets once the other side is gone. */
export class PeerGone extends Error {
  constructor() {
    super("the browser's process has ended");
    this.name = "PeerGone";
  }
}

/** A handler or listener takes what was sent as its arguments (any typed function: `never[]` takes them all). */
type Handler = (...args: never[]) => unknown;
const invoke = (fn: Handler, args: readonly unknown[]): unknown => (fn as (...a: readonly unknown[]) => unknown)(...args);

export class Peer {
  private next = 1;
  private readonly pending = new Map<number, { readonly resolve: (value: unknown) => void; readonly reject: (err: Error) => void }>();
  private readonly handlers = new Map<string, Handler>();
  private readonly listeners = new Map<string, Handler>();
  private readonly closers: (() => void)[] = [];
  private gone = false;
  private closing: Promise<void> | null = null;

  constructor(private readonly channel: Channel, private readonly log: (line: string) => void = console.error) {
    channel.onMessage((message) => this.receive(message));
    channel.onClose(() => this.ended());
  }

  get alive(): boolean { return !this.gone; }

  /** Asks the other side; rejects with its error, or `PeerGone`. */
  call<T>(method: string, ...args: unknown[]): Promise<T> { return this.request<T>(null, method, args); }

  /** `call`, given up after `ms`: it is forgotten here then, and its answer, should it come later, is dropped. */
  callWithin<T>(ms: number, method: string, ...args: unknown[]): Promise<T> { return this.request<T>(ms, method, args); }

  private request<T>(ms: number | null, method: string, args: readonly unknown[]): Promise<T> {
    if (this.gone) return Promise.reject(new PeerGone());
    const id = this.next++;
    return new Promise<T>((resolve, reject) => {
      let timer: NodeJS.Timeout | undefined;
      if (ms !== null) {
        timer = setTimeout(() => { if (this.pending.delete(id)) reject(new Error(`the browser's process did not answer ${method} within ${ms / 1000} s`)); }, ms);
        timer.unref?.();
      }
      this.pending.set(id, {
        resolve: (value) => { clearTimeout(timer); resolve(value as T); },
        reject: (err) => { clearTimeout(timer); reject(err); },
      });
      try { this.channel.send({ t: "call", id, method, args }); } catch (err) { clearTimeout(timer); this.pending.delete(id); reject(err as Error); }
    });
  }

  /** Calls waiting for their answer (tests). */
  get waiting(): number { return this.pending.size; }

  /** Tells the other side; nothing comes back. Dropped once it is gone. */
  emit(name: string, ...args: unknown[]): void {
    if (this.gone) return;
    try { this.channel.send({ t: "event", name, args }); } catch (err) { this.log(`browser process: ${name} not sent: ${firstLine(err)}`); }
  }

  /** What answers the other side's calls to `method`. */
  handle(method: string, handler: Handler): void { this.handlers.set(method, handler); }

  /** What hears the other side's `name` events. */
  on(name: string, listener: Handler): void { this.listeners.set(name, listener); }

  /** Called once, when the other side is gone (at once when it is already). */
  onClose(listener: () => void): void {
    if (this.gone) listener();
    else this.closers.push(listener);
  }

  /** Ends the channel from this side: every call under way is given up at once; resolves once the other side has
   *  gone (its process exited). Again: the same. */
  close(): Promise<void> {
    if (!this.closing) {
      let closing: Promise<void>;
      try { closing = this.channel.close(); } catch (err) { closing = Promise.reject(err as Error); }
      this.closing = closing.catch((err: unknown) => this.log(`browser process: did not end: ${firstLine(err)}`));
    }
    this.ended();
    return this.closing;
  }

  private receive(message: Wire): void {
    if (this.gone) return;
    if (message.t === "reply") {
      const waiting = this.pending.get(message.id);
      if (!waiting) return;
      this.pending.delete(message.id);
      if (message.error) waiting.reject(revive(message.error));
      else waiting.resolve(message.value);
      return;
    }
    if (message.t === "event") {
      const listener = this.listeners.get(message.name);
      if (!listener) return;
      try { invoke(listener, message.args); } catch (err) { this.log(`browser process: ${message.name}: ${firstLine(err)}`); }
      return;
    }
    const handler = this.handlers.get(message.method);
    const answered = handler ? Promise.resolve().then(() => invoke(handler, message.args)) : Promise.reject(new Error(`unknown call ${message.method}`));
    answered.then(
      (value) => this.reply({ t: "reply", id: message.id, value }),
      (err: unknown) => this.reply({ t: "reply", id: message.id, error: { name: (err as Error)?.name ?? "Error", message: String((err as Error)?.message ?? err) } }),
    );
  }

  private reply(message: Wire & { readonly t: "reply" }): void {
    if (this.gone) return;
    try { this.channel.send(message); }
    catch (err) {
      // An answer that cannot be sent as it is (not plain data) is sent as an error, so the caller is not left waiting.
      if (message.error) { this.log(`browser process: an answer not sent: ${firstLine(err)}`); return; }
      this.reply({ t: "reply", id: message.id, error: { name: "Error", message: `the answer could not be sent: ${firstLine(err)}` } });
    }
  }

  private ended(): void {
    if (this.gone) return;
    this.gone = true;
    for (const [, waiting] of this.pending) waiting.reject(new PeerGone());
    this.pending.clear();
    for (const closer of this.closers.splice(0)) {
      try { closer(); } catch (err) { this.log(`browser process: after its end: ${firstLine(err)}`); }
    }
  }
}

function revive(error: WireError): Error {
  const err = new Error(error.message);
  err.name = error.name;
  return err;
}

function firstLine(err: unknown): string {
  return String((err as Error)?.message ?? err).split("\n")[0]!.slice(0, 300);
}

/** Two channels joined in memory, each message delivered a moment later (as between two processes): the tests'. */
export function channelPair(): [Channel, Channel] {
  type End = { listeners: ((m: Wire) => void)[]; closers: (() => void)[]; other: End | null; closed: boolean };
  const make = (): End => ({ listeners: [], closers: [], other: null, closed: false });
  const a = make(), b = make();
  a.other = b; b.other = a;
  const shut = (end: End) => {
    if (end.closed) return;
    end.closed = true;
    setImmediate(() => { for (const c of end.closers.splice(0)) c(); });
  };
  const channel = (end: End): Channel => ({
    send: (message) => {
      if (end.closed) throw new Error("the channel is closed");
      const copy = structuredClone(message);
      setImmediate(() => { if (!end.other!.closed) for (const l of end.other!.listeners) l(copy); });
    },
    onMessage: (listener) => { end.listeners.push(listener); },
    onClose: (listener) => { end.closers.push(listener); },
    close: async () => { shut(end); shut(end.other!); },
  });
  return [channel(a), channel(b)];
}
