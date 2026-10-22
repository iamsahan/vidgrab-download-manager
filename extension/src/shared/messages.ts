// Messages between the content script / popup and the background service worker.

import { isSaveDestination, type AppInfo, type BridgeError, type JobStatus, type ProbeResult, type SaveDestination } from "./protocol";
import type { SniffedMedia } from "../background/media";

export type ExtRequest =
  | { kind: "vg:status" }
  | { kind: "vg:probe"; videoSrc?: string }
  | { kind: "vg:download"; mediaUrl: string; pageUrl?: string; format?: string; title?: string; destination?: SaveDestination }
  | { kind: "vg:tabMedia"; tabId: number }
  /** Progress for the given jobs, or for the recently enqueued ones when omitted. */
  | { kind: "vg:jobs"; jobIds?: string[] };

export type Fail = { ok: false; error: BridgeError };
export type StatusReply = { ok: true; app: AppInfo } | Fail;
export type ProbeReply = { ok: true; mediaUrl: string; probe: ProbeResult } | Fail;
export type DownloadReply = { ok: true; jobId: string } | Fail;
export type TabMediaReply = { ok: true; items: SniffedMedia[] } | Fail;
export type JobsReply = { ok: true; jobs: JobStatus[] } | Fail;

export type ReplyFor<R extends ExtRequest> = R extends { kind: "vg:status" }
  ? StatusReply
  : R extends { kind: "vg:probe" }
    ? ProbeReply
    : R extends { kind: "vg:download" }
      ? DownloadReply
      : R extends { kind: "vg:jobs" }
        ? JobsReply
        : TabMediaReply;

/** Sends a request to the background. Never throws: failures come back as `{ ok: false }`. */
export async function send<R extends ExtRequest>(request: R): Promise<ReplyFor<R>> {
  try {
    const reply: unknown = await chrome.runtime.sendMessage(request);
    if (typeof reply === "object" && reply !== null && "ok" in reply) return reply as ReplyFor<R>;
    return fail("extension_reloaded", "No reply from VidGrab") as ReplyFor<R>;
  } catch (error) {
    // Happens when the extension was updated or reloaded under an open page.
    return fail("extension_reloaded", String(error)) as ReplyFor<R>;
  }
}

export function fail(code: BridgeError["code"], message: string): Fail {
  return { ok: false, error: { code, message } };
}

export function isExtRequest(value: unknown): value is ExtRequest {
  if (typeof value !== "object" || value === null) return false;
  const m = value as Record<string, unknown>;
  switch (m.kind) {
    case "vg:status":
      return true;
    case "vg:probe":
      return m.videoSrc === undefined || typeof m.videoSrc === "string";
    case "vg:download":
      return (
        typeof m.mediaUrl === "string" &&
        (m.pageUrl === undefined || typeof m.pageUrl === "string") &&
        (m.format === undefined || typeof m.format === "string") &&
        (m.title === undefined || typeof m.title === "string") &&
        (m.destination === undefined || isSaveDestination(m.destination))
      );
    case "vg:tabMedia":
      return typeof m.tabId === "number";
    case "vg:jobs":
      return m.jobIds === undefined || (Array.isArray(m.jobIds) && m.jobIds.every((id) => typeof id === "string"));
    default:
      return false;
  }
}
