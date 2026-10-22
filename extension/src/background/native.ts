// Request/response client over a Chrome native messaging port. Each request gets a unique id
// and a timeout. The port is opened on demand and closed after a quiet period so neither the
// service worker nor the host process stays alive without work.

import { PROTOCOL_VERSION, failure, isBridgeResponse, type BridgeResponse, type RequestBody } from "../shared/protocol";

interface Pending {
  resolve: (response: BridgeResponse) => void;
  timer: ReturnType<typeof setTimeout>;
}

export interface PortLike {
  postMessage(message: unknown): void;
  disconnect(): void;
  onMessage: { addListener(listener: (message: unknown) => void): void };
  onDisconnect: { addListener(listener: () => void): void };
}

export class NativeClient {
  private port: PortLike | null = null;
  private readonly pending = new Map<string, Pending>();
  private idleTimer: ReturnType<typeof setTimeout> | undefined;

  constructor(
    private readonly connect: () => PortLike,
    private readonly lastError: () => string | undefined = () => undefined,
    private readonly idleMs = 60_000,
  ) {}

  /** Never rejects: transport problems resolve as failure responses. */
  request(body: RequestBody, timeoutMs: number): Promise<BridgeResponse> {
    const id = crypto.randomUUID();
    clearTimeout(this.idleTimer);
    return new Promise((resolve) => {
      const timer = setTimeout(
        () => this.settle(id, failure(id, "timeout", `No reply within ${timeoutMs / 1000}s`)),
        timeoutMs,
      );
      this.pending.set(id, { resolve, timer });
      try {
        this.ensurePort().postMessage({ v: PROTOCOL_VERSION, id, ...body });
      } catch (error) {
        this.settle(id, failure(id, "app_unavailable", String(error)));
      }
    });
  }

  private ensurePort(): PortLike {
    if (this.port) return this.port;
    const port = this.connect();
    port.onMessage.addListener((message) => {
      // Anything malformed is dropped; the matching request then times out.
      if (isBridgeResponse(message)) this.settle(message.id, message);
    });
    port.onDisconnect.addListener(() => {
      if (this.port === port) this.port = null;
      const reason = this.lastError() ?? "The VidGrab host disconnected";
      const code = /not found|forbidden/i.test(reason) ? "not_installed" : "app_unavailable";
      for (const id of [...this.pending.keys()]) this.settle(id, failure(id, code, reason));
    });
    this.port = port;
    return port;
  }

  private settle(id: string, response: BridgeResponse): void {
    const entry = this.pending.get(id);
    if (!entry) return;
    clearTimeout(entry.timer);
    this.pending.delete(id);
    entry.resolve(response);
    if (this.pending.size === 0) {
      clearTimeout(this.idleTimer);
      this.idleTimer = setTimeout(() => this.closeIfIdle(), this.idleMs);
    }
  }

  private closeIfIdle(): void {
    if (this.pending.size > 0 || !this.port) return;
    this.port.disconnect();
    this.port = null;
  }
}
