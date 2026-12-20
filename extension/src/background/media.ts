// Stream detection and candidate selection. Pure logic, no chrome.* APIs, so it is unit tested.

export type MediaKind = "hls" | "dash" | "file";

export interface SniffedMedia {
  url: string;
  kind: MediaKind;
  frameId: number;
  size?: number;
  seenAt: number;
}

/** Progressive files smaller than this are usually previews, thumbnails or ads. */
export const MIN_FILE_BYTES = 512 * 1024;
const MAX_PER_TAB = 40;

// Individual stream segments and side files: never useful on their own.
const SEGMENT = /\.(ts|m4s|aac|vtt|webvtt|key|cmfv|cmfa)$/i;
const FILE = /\.(mp4|webm|mov|m4v|mkv)$/i;
// Sites whose media requests are chunks that only make sense via the page URL.
const IGNORED_HOSTS = [/(^|\.)googlevideo\.com$/i, /(^|\.)ytimg\.com$/i];

export function classify(url: string, contentType?: string): MediaKind | null {
  let parsed: URL;
  try {
    parsed = new URL(url);
  } catch {
    return null;
  }
  if (parsed.protocol !== "http:" && parsed.protocol !== "https:") return null;
  if (IGNORED_HOSTS.some((re) => re.test(parsed.hostname))) return null;

  const type = (contentType ?? "").split(";")[0]!.trim().toLowerCase();
  const path = parsed.pathname.toLowerCase();
  if (type.includes("mpegurl") || path.endsWith(".m3u8")) return "hls";
  if (type === "application/dash+xml" || path.endsWith(".mpd")) return "dash";
  if (SEGMENT.test(path) || type === "video/mp2t") return null;
  if (type.startsWith("video/") || FILE.test(path)) return "file";
  return null;
}

/** Per-tab list of detected streams, newest kept, duplicates merged. */
export class TabMediaStore {
  private readonly tabs = new Map<number, SniffedMedia[]>();

  /** Returns true when the list changed. */
  add(tabId: number, media: SniffedMedia): boolean {
    const list = this.tabs.get(tabId) ?? [];
    const existing = list.find((m) => m.url === media.url);
    if (existing) {
      if (media.size !== undefined && existing.size === undefined) {
        existing.size = media.size;
        return true;
      }
      return false;
    }
    list.push(media);
    if (list.length > MAX_PER_TAB) list.splice(0, list.length - MAX_PER_TAB);
    this.tabs.set(tabId, list);
    return true;
  }

  list(tabId: number): SniffedMedia[] {
    return [...(this.tabs.get(tabId) ?? [])];
  }

  clear(tabId: number): boolean {
    return this.tabs.delete(tabId);
  }

  toJSON(): Record<string, SniffedMedia[]> {
    return Object.fromEntries([...this.tabs].map(([id, list]) => [String(id), list]));
  }

  static fromJSON(data: unknown): TabMediaStore {
    const store = new TabMediaStore();
    if (typeof data !== "object" || data === null) return store;
    for (const [id, list] of Object.entries(data)) {
      if (!Array.isArray(list)) continue;
      for (const m of list) {
        if (typeof m?.url === "string" && typeof m?.kind === "string") store.add(Number(id), m as SniffedMedia);
      }
    }
    return store;
  }
}

export interface CandidateInput {
  pageUrl?: string;
  frameUrl?: string;
  frameId?: number;
  videoSrc?: string;
  sniffed: SniffedMedia[];
}

/**
 * URLs to probe, best first:
 * 1. the frame and page URLs, which yt-dlp's site extractors understand best;
 * 2. manifests seen in the same frame, then anywhere in the tab (first seen is usually the master);
 * 3. the video element's own src, then large progressive files.
 */
export function candidates(input: CandidateInput, limit = 4): string[] {
  const out: string[] = [];
  const push = (url: string | undefined) => {
    if (url && /^https?:/i.test(url) && !out.includes(url)) out.push(url);
  };

  push(input.frameUrl);
  push(input.pageUrl);

  const sameFrameFirst = (a: SniffedMedia, b: SniffedMedia) =>
    Number(b.frameId === input.frameId) - Number(a.frameId === input.frameId) || a.seenAt - b.seenAt;
  for (const kind of ["hls", "dash"] as const) {
    input.sniffed.filter((m) => m.kind === kind).sort(sameFrameFirst).forEach((m) => push(m.url));
  }

  push(input.videoSrc);
  input.sniffed
    .filter((m) => m.kind === "file")
    .sort((a, b) => (b.size ?? 0) - (a.size ?? 0))
    .forEach((m) => push(m.url));

  return out.slice(0, limit);
}

/** The URL's file name without extension: "…/hls/master.m3u8?t=1" → "master". */
export function fileStem(url: string): string {
  try {
    const last = decodeURIComponent(new URL(url).pathname.split("/").pop() ?? "");
    const dot = last.lastIndexOf(".");
    return (dot > 0 ? last.slice(0, dot) : last).trim();
  } catch {
    return "";
  }
}

/**
 * Title to send with a download. A probe of a bare stream reports its file name ("master",
 * "remote_control"), which says nothing, so the page title wins over that.
 */
export function jobTitle(mediaUrl: string, requested: string | undefined, pageTitle: string | undefined): string | undefined {
  const clean = (t: string | undefined) => t?.trim() || undefined;
  const req = clean(requested);
  const stem = fileStem(mediaUrl).toLowerCase();
  const placeholder = !req || (stem !== "" && req.toLowerCase() === stem);
  return placeholder ? (clean(pageTitle) ?? req) : req;
}
