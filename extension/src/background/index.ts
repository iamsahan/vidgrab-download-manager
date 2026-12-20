// Service worker: detects streams per tab, answers the content script and popup, and talks to
// the VidGrab app through the native messaging host.
//
// Privacy: only media URLs are recorded (in session memory, cleared on navigation and tab
// close). Cookies are read from chrome.cookies at the moment the user asks to download, only
// for the URL being fetched, and are never stored by the extension.

import { HOST_NAME, MAX_JOB_IDS, isJobId, isWebUrl, type BridgeResponse, type MediaRef } from "../shared/protocol";
import { fail, isExtRequest, type ExtRequest, type Fail } from "../shared/messages";
import { MIN_FILE_BYTES, TabMediaStore, candidates, classify, jobTitle } from "./media";
import { NativeClient } from "./native";

const TIMEOUT = { ping: 15_000, probe: 90_000, enqueue: 20_000, jobs: 5_000 } as const;
const SESSION_KEY = "media";
const JOBS_KEY = "recentJobs";

let store = new TabMediaStore();
/** Ids of jobs this browser enqueued, newest first; shown in the popup. */
let recentJobs: string[] = [];
const ready = chrome.storage.session
  .get([SESSION_KEY, JOBS_KEY])
  .then((saved) => {
    store = TabMediaStore.fromJSON(saved[SESSION_KEY]);
    const jobs: unknown = saved[JOBS_KEY];
    recentJobs = Array.isArray(jobs) ? jobs.filter(isJobId).slice(0, MAX_JOB_IDS) : [];
  })
  .catch(() => undefined);

const native = new NativeClient(
  () => chrome.runtime.connectNative(HOST_NAME),
  () => chrome.runtime.lastError?.message,
);

// ---- stream detection -------------------------------------------------------------------

let persistTimer: ReturnType<typeof setTimeout> | undefined;
function persist(): void {
  clearTimeout(persistTimer);
  persistTimer = setTimeout(() => {
    chrome.storage.session.set({ [SESSION_KEY]: store.toJSON() }).catch(() => undefined);
  }, 300);
}

/** Requests that don't belong to a tab (prerendering, service workers) report tabId -1. */
function isTab(tabId: number): boolean {
  return Number.isInteger(tabId) && tabId >= 0;
}

function updateBadge(tabId: number): void {
  if (!isTab(tabId)) return;
  const count = store.list(tabId).length;
  // Invalid arguments throw synchronously, and a closed tab rejects; neither should surface.
  try {
    chrome.action.setBadgeBackgroundColor({ tabId, color: "#4f46e5" }).catch(() => undefined);
    chrome.action.setBadgeText({ tabId, text: count ? String(count) : "" }).catch(() => undefined);
  } catch {
    // The tab went away between the event and this call.
  }
}

function header(headers: chrome.webRequest.HttpHeader[] | undefined, name: string): string | undefined {
  return headers?.find((h) => h.name.toLowerCase() === name)?.value;
}

/** Full size from Content-Range on partial responses, else Content-Length. */
function responseSize(headers: chrome.webRequest.HttpHeader[] | undefined): number | undefined {
  const total = header(headers, "content-range")?.split("/")[1];
  const raw = total && total !== "*" ? total : header(headers, "content-length");
  const size = raw ? Number.parseInt(raw, 10) : Number.NaN;
  return Number.isFinite(size) ? size : undefined;
}

chrome.webRequest.onHeadersReceived.addListener(
  (details) => {
    if (details.tabId < 0) return;
    const kind = classify(details.url, header(details.responseHeaders, "content-type"));
    if (!kind) return;
    const size = responseSize(details.responseHeaders);
    if (kind === "file" && size !== undefined && size < MIN_FILE_BYTES) return;
    void ready.then(() => {
      const media = { url: details.url, kind, frameId: details.frameId, seenAt: Date.now() };
      if (store.add(details.tabId, size === undefined ? media : { ...media, size })) {
        persist();
        updateBadge(details.tabId);
      }
    });
  },
  { urls: ["<all_urls>"], types: ["xmlhttprequest", "media", "other"] },
  ["responseHeaders"],
);

chrome.webRequest.onBeforeRequest.addListener(
  (details) => {
    if (!isTab(details.tabId)) return;
    void ready.then(() => {
      if (store.clear(details.tabId)) persist();
      updateBadge(details.tabId);
    });
  },
  { urls: ["<all_urls>"], types: ["main_frame"] },
);

chrome.tabs.onRemoved.addListener((tabId) => {
  void ready.then(() => {
    if (store.clear(tabId)) persist();
  });
});

// ---- requests from the content script and popup -----------------------------------------

chrome.runtime.onMessage.addListener((message: unknown, sender, sendResponse) => {
  if (sender.id !== chrome.runtime.id || !isExtRequest(message)) return false;
  void handle(message, sender).then(sendResponse);
  return true; // reply asynchronously
});

async function handle(request: ExtRequest, sender: chrome.runtime.MessageSender): Promise<unknown> {
  await ready;
  switch (request.kind) {
    case "vg:status": {
      const response = await native.request({ type: "ping" }, TIMEOUT.ping);
      return response.ok && response.app ? { ok: true, app: response.app } : asFail(response);
    }
    case "vg:probe":
      return probe(sender, request.videoSrc);
    case "vg:download":
      return download(request, sender);
    case "vg:tabMedia":
      return { ok: true, items: store.list(request.tabId) };
    case "vg:jobs":
      return jobs(request.jobIds);
  }
}

async function jobs(requested: string[] | undefined): Promise<unknown> {
  const ids = (requested ?? recentJobs).filter(isJobId).slice(0, MAX_JOB_IDS);
  if (ids.length === 0) return { ok: true, jobs: [] };
  const response = await native.request({ type: "jobs", jobIds: ids }, TIMEOUT.jobs);
  return response.ok && response.jobs ? { ok: true, jobs: response.jobs } : asFail(response);
}

function rememberJob(jobId: string): void {
  recentJobs = [jobId, ...recentJobs.filter((id) => id !== jobId)].slice(0, MAX_JOB_IDS);
  chrome.storage.session.set({ [JOBS_KEY]: recentJobs }).catch(() => undefined);
}

/** Tries the candidate URLs in order until yt-dlp recognises one. */
async function probe(sender: chrome.runtime.MessageSender, videoSrc: string | undefined): Promise<unknown> {
  const tabId = sender.tab?.id;
  if (tabId === undefined) return fail("invalid_request", "Probe must come from a page");
  const pageUrl = sender.tab?.url;

  const urls = candidates({
    ...(pageUrl ? { pageUrl } : {}),
    ...(sender.url ? { frameUrl: sender.url } : {}),
    ...(sender.frameId !== undefined ? { frameId: sender.frameId } : {}),
    ...(videoSrc ? { videoSrc } : {}),
    sniffed: store.list(tabId),
  });
  if (urls.length === 0) return fail("probe_failed", "No video source found on this page");

  let last: BridgeResponse | undefined;
  for (const url of urls) {
    last = await native.request({ type: "probe", media: await mediaRef(url, pageUrl) }, TIMEOUT.probe);
    if (last.ok && last.probe) return { ok: true, mediaUrl: url, probe: last.probe };
    // Only "couldn't read this URL" is worth trying the next candidate for.
    if (last.error?.code !== "probe_failed") break;
  }
  return asFail(last);
}

async function download(request: Extract<ExtRequest, { kind: "vg:download" }>, sender: chrome.runtime.MessageSender): Promise<unknown> {
  if (!isWebUrl(request.mediaUrl)) return fail("invalid_request", "Invalid video link");
  // A page can only speak for itself; the popup (no tab) supplies the page URL explicitly.
  const pageUrl = sender.tab ? sender.tab.url : request.pageUrl;
  const title = jobTitle(request.mediaUrl, request.title, sender.tab?.title);
  const response = await native.request(
    {
      type: "enqueue",
      media: await mediaRef(request.mediaUrl, pageUrl),
      ...(request.format ? { format: request.format } : {}),
      ...(title ? { title: title.slice(0, 300) } : {}),
      ...(request.destination ? { destination: request.destination } : {}),
    },
    TIMEOUT.enqueue,
  );
  if (!response.ok || !isJobId(response.jobId)) return asFail(response);
  rememberJob(response.jobId);
  return { ok: true, jobId: response.jobId };
}

/** Builds the request context for one URL: browser user agent, referer, and that URL's cookies. */
async function mediaRef(url: string, pageUrl: string | undefined): Promise<MediaRef> {
  const headers: Record<string, string> = { "user-agent": navigator.userAgent };
  const page = isWebUrl(pageUrl) ? pageUrl : undefined;
  if (page && page !== url) headers.referer = page;
  try {
    const cookies = await chrome.cookies.getAll({ url });
    if (cookies.length) headers.cookie = cookies.map((c) => `${c.name}=${c.value}`).join("; ");
  } catch {
    // No cookies is fine for public videos.
  }
  return page ? { url, pageUrl: page, headers } : { url, headers };
}

function asFail(response: BridgeResponse | undefined): Fail {
  return response?.error ? { ok: false, error: response.error } : fail("internal_error", "Unexpected reply from VidGrab");
}
