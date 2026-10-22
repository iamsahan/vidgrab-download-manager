import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { NativeClient, type PortLike } from "../src/background/native";
import type { BridgeRequest } from "../src/shared/protocol";

class FakePort implements PortLike {
  sent: BridgeRequest[] = [];
  disconnected = false;
  private messageListeners: Array<(m: unknown) => void> = [];
  private disconnectListeners: Array<() => void> = [];

  onMessage = { addListener: (l: (m: unknown) => void) => void this.messageListeners.push(l) };
  onDisconnect = { addListener: (l: () => void) => void this.disconnectListeners.push(l) };

  postMessage(message: unknown): void {
    this.sent.push(message as BridgeRequest);
  }
  disconnect(): void {
    this.disconnected = true;
  }
  reply(message: unknown): void {
    this.messageListeners.forEach((l) => l(message));
  }
  drop(): void {
    this.disconnectListeners.forEach((l) => l());
  }
}

describe("NativeClient", () => {
  let ports: FakePort[];
  let lastError: string | undefined;
  let client: NativeClient;

  beforeEach(() => {
    vi.useFakeTimers();
    ports = [];
    lastError = undefined;
    client = new NativeClient(
      () => {
        const port = new FakePort();
        ports.push(port);
        return port;
      },
      () => lastError,
      1_000,
    );
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it("sends versioned requests and resolves by id", async () => {
    const first = client.request({ type: "ping" }, 5_000);
    const second = client.request({ type: "ping" }, 5_000);
    const [a, b] = ports[0]!.sent;
    expect(ports).toHaveLength(1);
    expect(a).toMatchObject({ v: 1, type: "ping" });
    expect(a!.id).not.toBe(b!.id);

    ports[0]!.reply({ v: 1, id: b!.id, ok: true, app: { version: "1", toolsReady: true } });
    ports[0]!.reply({ v: 1, id: a!.id, ok: true });
    await expect(second).resolves.toMatchObject({ ok: true, app: { version: "1" } });
    await expect(first).resolves.toMatchObject({ ok: true });
  });

  it("ignores malformed replies and then times out", async () => {
    const pending = client.request({ type: "ping" }, 2_000);
    const id = ports[0]!.sent[0]!.id;
    ports[0]!.reply({ id, ok: "yes" });
    ports[0]!.reply({ v: 1, id, ok: true, probe: { title: "x", options: [{ selector: 1 }] } });
    vi.advanceTimersByTime(2_000);
    await expect(pending).resolves.toMatchObject({ ok: false, error: { code: "timeout" } });
  });

  it("maps a missing host to not_installed and reconnects next time", async () => {
    const pending = client.request({ type: "ping" }, 5_000);
    lastError = "Specified native messaging host not found.";
    ports[0]!.drop();
    await expect(pending).resolves.toMatchObject({ ok: false, error: { code: "not_installed" } });

    void client.request({ type: "ping" }, 5_000);
    expect(ports).toHaveLength(2);
  });

  it("maps other disconnects to app_unavailable", async () => {
    const pending = client.request({ type: "ping" }, 5_000);
    lastError = "Native host has exited.";
    ports[0]!.drop();
    await expect(pending).resolves.toMatchObject({ ok: false, error: { code: "app_unavailable" } });
  });

  it("closes the port after the idle period", async () => {
    const pending = client.request({ type: "ping" }, 5_000);
    ports[0]!.reply({ v: 1, id: ports[0]!.sent[0]!.id, ok: true });
    await pending;
    vi.advanceTimersByTime(999);
    expect(ports[0]!.disconnected).toBe(false);
    vi.advanceTimersByTime(1);
    expect(ports[0]!.disconnected).toBe(true);
  });
});
