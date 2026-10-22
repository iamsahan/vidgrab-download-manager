// Wire protocol with the VidGrab app. Mirrors mac/Sources/VidGrabProtocol/Messages.swift
// and docs/PROTOCOL.md; keep all three in sync.

export const PROTOCOL_VERSION = 1;
export const HOST_NAME = "dev.vidgrab.host";

/** Where a finished download ends up. */
export type SaveDestination = "local" | "googleDrive";

export const SAVE_DESTINATIONS: readonly SaveDestination[] = ["local", "googleDrive"];

export const DESTINATION_LABEL: Record<SaveDestination, string> = {
  local: "This Mac",
  googleDrive: "Google Drive",
};

export function isSaveDestination(value: unknown): value is SaveDestination {
  return typeof value === "string" && (SAVE_DESTINATIONS as readonly string[]).includes(value);
}

/** Codes the app can return. */
export type AppErrorCode =
  | "invalid_request"
  | "destination_unavailable"
  | "app_unavailable"
  | "tool_missing"
  | "drm_protected"
  | "probe_failed"
  | "internal_error";

/** Codes produced inside the extension. */
export type LocalErrorCode = "not_installed" | "timeout" | "extension_reloaded";

export type ErrorCode = AppErrorCode | LocalErrorCode;

export interface BridgeError {
  code: ErrorCode;
  message: string;
}

export interface MediaRef {
  url: string;
  pageUrl?: string;
  headers?: Record<string, string>;
}

export type RequestBody =
  | { type: "ping" }
  | { type: "probe"; media: MediaRef }
  | { type: "enqueue"; media: MediaRef; format?: string; title?: string; destination?: SaveDestination }
  | { type: "jobs"; jobIds: string[] };

/** The app accepts at most this many ids per jobs request. */
export const MAX_JOB_IDS = 20;

export type BridgeRequest = RequestBody & { v: number; id: string };

export interface FormatOption {
  selector: string;
  height?: number;
  ext: string;
  vcodec?: string;
  approxBytes?: number;
  audioOnly: boolean;
}

export interface ProbeResult {
  title: string;
  durationSeconds?: number;
  thumbnail?: string;
  options: FormatOption[];
}

export interface AppInfo {
  version: string;
  toolsReady: boolean;
  /** Always includes "local"; cloud entries appear when connected and enabled. */
  destinations?: SaveDestination[];
  defaultDestination?: SaveDestination;
}

export type JobState = "queued" | "running" | "paused" | "completed" | "failed" | "cancelled" | "missing";

export interface JobStatus {
  id: string;
  state: JobState;
  title: string;
  fraction?: number;
  bytesPerSecond?: number;
  postProcessing: boolean;
  error?: string;
  destination?: SaveDestination;
  /** True while the finished file is being uploaded to cloud storage. */
  uploading?: boolean;
  remoteUrl?: string;
}

const JOB_STATES: ReadonlySet<string> = new Set(["queued", "running", "paused", "completed", "failed", "cancelled", "missing"]);

export function isFinalState(state: JobState): boolean {
  return state === "completed" || state === "failed" || state === "cancelled" || state === "missing";
}

export interface BridgeResponse {
  v: number;
  id: string;
  ok: boolean;
  error?: BridgeError;
  app?: AppInfo;
  probe?: ProbeResult;
  jobId?: string;
  jobs?: JobStatus[];
}

export function failure(id: string, code: ErrorCode, message: string): BridgeResponse {
  return { v: PROTOCOL_VERSION, id, ok: false, error: { code, message } };
}

/** Structural check for anything arriving from the native host. */
export function isBridgeResponse(value: unknown): value is BridgeResponse {
  if (typeof value !== "object" || value === null) return false;
  const r = value as Record<string, unknown>;
  if (typeof r.id !== "string" || typeof r.ok !== "boolean" || typeof r.v !== "number") return false;
  if (r.error !== undefined) {
    const e = r.error as Record<string, unknown> | null;
    if (typeof e !== "object" || e === null || typeof e.code !== "string" || typeof e.message !== "string") return false;
  }
  if (r.probe !== undefined) {
    const p = r.probe as Record<string, unknown> | null;
    if (typeof p !== "object" || p === null || typeof p.title !== "string" || !Array.isArray(p.options)) return false;
    if (!p.options.every(isFormatOption)) return false;
  }
  if (r.jobs !== undefined && !(Array.isArray(r.jobs) && r.jobs.every(isJobStatus))) return false;
  return true;
}

function isJobStatus(value: unknown): value is JobStatus {
  if (typeof value !== "object" || value === null) return false;
  const j = value as Record<string, unknown>;
  return (
    typeof j.id === "string" &&
    typeof j.state === "string" &&
    JOB_STATES.has(j.state) &&
    typeof j.title === "string" &&
    typeof j.postProcessing === "boolean" &&
    (j.fraction === undefined || typeof j.fraction === "number") &&
    (j.uploading === undefined || typeof j.uploading === "boolean") &&
    (j.destination === undefined || isSaveDestination(j.destination)) &&
    (j.remoteUrl === undefined || typeof j.remoteUrl === "string")
  );
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export function isJobId(value: unknown): value is string {
  return typeof value === "string" && UUID.test(value);
}

function isFormatOption(value: unknown): value is FormatOption {
  if (typeof value !== "object" || value === null) return false;
  const o = value as Record<string, unknown>;
  return typeof o.selector === "string" && typeof o.ext === "string" && typeof o.audioOnly === "boolean";
}

export function isWebUrl(value: unknown): value is string {
  if (typeof value !== "string" || value.length > 8192) return false;
  try {
    const url = new URL(value);
    return (url.protocol === "http:" || url.protocol === "https:") && url.hostname !== "";
  } catch {
    return false;
  }
}
