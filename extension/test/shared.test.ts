import { describe, expect, it } from "vitest";
import { errorText, formatBytes, jobLabel, optionLabel } from "../src/shared/format";
import { isExtRequest } from "../src/shared/messages";
import { isBridgeResponse, isFinalState, isJobId, isWebUrl, type ErrorCode, type JobStatus } from "../src/shared/protocol";
import { normalizeSettings, siteKey, toggleSite } from "../src/shared/settings";

describe("format", () => {
  it.each([
    [undefined, ""],
    [0, ""],
    [999, "999 B"],
    [1_500, "1.5 KB"],
    [240_000_000, "240 MB"],
    [3_200_000_000, "3.2 GB"],
  ])("formatBytes(%s) = %s", (bytes, text) => {
    expect(formatBytes(bytes)).toBe(text);
  });

  it("labels video, audio and unknown options", () => {
    expect(optionLabel({ selector: "137", height: 1080, ext: "mp4", approxBytes: 52_000_000, audioOnly: false })).toEqual({
      quality: "1080p",
      meta: "MP4 · 52 MB",
    });
    expect(optionLabel({ selector: "a", ext: "m4a", audioOnly: true })).toEqual({ quality: "Audio only", meta: "M4A" });
    expect(optionLabel({ selector: "b", ext: "mp4", audioOnly: false }).quality).toBe("Best quality");
  });

  it("has friendly copy without long dashes for every error code", () => {
    const codes: ErrorCode[] = [
      "invalid_request", "app_unavailable", "tool_missing", "drm_protected", "probe_failed",
      "internal_error", "not_installed", "timeout", "extension_reloaded",
    ];
    for (const code of codes) {
      const text = errorText({ code, message: "" });
      expect(text.length).toBeGreaterThan(0);
      expect(text).not.toMatch(/[—–]/);
    }
  });
});

describe("jobLabel", () => {
  const job = (overrides: Partial<JobStatus>): JobStatus => ({ id: "x", state: "running", title: "t", postProcessing: false, ...overrides });

  it.each([
    [{ state: "queued" }, "Waiting"],
    [{ fraction: 0.426 }, "42%"],
    [{}, "Downloading"],
    [{ fraction: 0.99, postProcessing: true }, "Finishing"],
    [{ state: "paused" }, "Paused"],
    [{ state: "completed", fraction: 1 }, "Downloaded"],
    [{ state: "failed" }, "Failed"],
    [{ state: "missing" }, "Removed"],
    [{ uploading: true, fraction: 0.4 }, "Uploading 40%"],
    [{ uploading: true }, "Uploading"],
    [{ state: "completed", destination: "googleDrive" }, "In Google Drive"],
    [{ state: "completed", destination: "local" }, "Downloaded"],
  ] as const)("%j is %s", (overrides, label) => {
    expect(jobLabel(job(overrides))).toBe(label);
  });

  it("knows which states are final", () => {
    expect(["completed", "failed", "cancelled", "missing"].every((s) => isFinalState(s as JobStatus["state"]))).toBe(true);
    expect(["queued", "running", "paused"].some((s) => isFinalState(s as JobStatus["state"]))).toBe(false);
  });
});

describe("protocol guards", () => {
  it("accepts well-formed responses", () => {
    expect(isBridgeResponse({ v: 1, id: "a", ok: true })).toBe(true);
    expect(isBridgeResponse({ v: 1, id: "a", ok: false, error: { code: "timeout", message: "x" } })).toBe(true);
    expect(
      isBridgeResponse({ v: 1, id: "a", ok: true, probe: { title: "t", options: [{ selector: "1", ext: "mp4", audioOnly: false }] } }),
    ).toBe(true);
  });

  it.each([null, "x", { id: "a", ok: true }, { v: 1, id: 1, ok: true }, { v: 1, id: "a", ok: true, error: "boom" }])(
    "rejects %j",
    (value) => {
      expect(isBridgeResponse(value)).toBe(false);
    },
  );

  it("checks job lists in responses", () => {
    const ok = { id: "a", state: "running", title: "t", postProcessing: false, fraction: 0.5 };
    expect(isBridgeResponse({ v: 1, id: "r", ok: true, jobs: [ok] })).toBe(true);
    expect(isBridgeResponse({ v: 1, id: "r", ok: true, jobs: [{ ...ok, state: "exploded" }] })).toBe(false);
    expect(isBridgeResponse({ v: 1, id: "r", ok: true, jobs: [{ ...ok, fraction: "half" }] })).toBe(false);
    expect(isBridgeResponse({ v: 1, id: "r", ok: true, jobs: "nope" })).toBe(false);
    expect(isBridgeResponse({ v: 1, id: "r", ok: true, jobs: [{ ...ok, destination: "dropbox" }] })).toBe(false);
    expect(isBridgeResponse({ v: 1, id: "r", ok: true, jobs: [{ ...ok, uploading: true, destination: "googleDrive", remoteUrl: "https://x" }] })).toBe(true);
    expect(isBridgeResponse({ v: 1, id: "r", ok: true, jobs: [{ ...ok, destination: "oneDrive" }] })).toBe(false);
  });

  it("recognises job ids", () => {
    expect(isJobId("6F1C2E3A-1B2C-4D5E-8F90-123456789ABC")).toBe(true);
    expect(isJobId("../../etc")).toBe(false);
    expect(isJobId(42)).toBe(false);
  });

  it("only treats http(s) as web URLs", () => {
    expect(isWebUrl("https://example.com/v")).toBe(true);
    expect(isWebUrl("javascript:alert(1)")).toBe(false);
    expect(isWebUrl("file:///etc/passwd")).toBe(false);
    expect(isWebUrl(undefined)).toBe(false);
  });

  it("validates internal messages", () => {
    expect(isExtRequest({ kind: "vg:status" })).toBe(true);
    expect(isExtRequest({ kind: "vg:download", mediaUrl: "https://x" })).toBe(true);
    expect(isExtRequest({ kind: "vg:download", mediaUrl: 5 })).toBe(false);
    expect(isExtRequest({ kind: "vg:tabMedia", tabId: "1" })).toBe(false);
    expect(isExtRequest({ kind: "vg:download", mediaUrl: "https://x", destination: "googleDrive" })).toBe(true);
    expect(isExtRequest({ kind: "vg:download", mediaUrl: "https://x", destination: "ftp" })).toBe(false);
    expect(isExtRequest({ kind: "vg:jobs" })).toBe(true);
    expect(isExtRequest({ kind: "vg:jobs", jobIds: ["a"] })).toBe(true);
    expect(isExtRequest({ kind: "vg:jobs", jobIds: [1] })).toBe(false);
    expect(isExtRequest({ kind: "vg:other" })).toBe(false);
  });
});

describe("settings", () => {
  it("normalizes stored values", () => {
    expect(normalizeSettings(undefined)).toEqual({ overlay: true, disabledSites: [] });
    expect(normalizeSettings({ overlay: false, disabledSites: ["a.com", 3] })).toEqual({ overlay: false, disabledSites: ["a.com"] });
    expect(normalizeSettings({ lastDestination: "googleDrive" }).lastDestination).toBe("googleDrive");
    expect(normalizeSettings({ lastDestination: "oneDrive" }).lastDestination).toBeUndefined();
    expect(normalizeSettings({ lastDestination: "dropbox" }).lastDestination).toBeUndefined();
  });

  it("toggles a site without duplicates", () => {
    const off = toggleSite({ overlay: true, disabledSites: ["a.com"] }, "a.com", true);
    expect(off.disabledSites).toEqual(["a.com"]);
    expect(toggleSite(off, "a.com", false).disabledSites).toEqual([]);
  });

  it("uses the top-level site for embedded frames", () => {
    const embedded = { origin: "https://player.vimeo.com", hostname: "player.vimeo.com", ancestorOrigins: ["https://blog.example", "https://news.example"] };
    expect(siteKey(embedded as unknown as Location)).toBe("news.example");
    const top = { origin: "https://www.youtube.com", hostname: "www.youtube.com", ancestorOrigins: [] };
    expect(siteKey(top as unknown as Location)).toBe("www.youtube.com");
  });
});
