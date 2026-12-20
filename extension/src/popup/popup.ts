// Toolbar popup: connection status, streams detected on the active tab, and preferences.

import { errorText, formatBytes, jobLabel } from "../shared/format";
import { send } from "../shared/messages";
import { isWebUrl, type BridgeError, type JobStatus } from "../shared/protocol";
import { loadSettings, saveSettings, toggleSite } from "../shared/settings";
import type { SniffedMedia } from "../background/media";

const $ = <T extends HTMLElement>(id: string) => document.getElementById(id) as T;
const statusEl = $<HTMLSpanElement>("status");
const setupEl = $<HTMLElement>("setup");
const mediaEl = $<HTMLUListElement>("media");
const emptyEl = $<HTMLParagraphElement>("empty");
const pageButton = $<HTMLButtonElement>("download-page");
const overlayToggle = $<HTMLInputElement>("overlay");
const siteToggle = $<HTMLInputElement>("site");
const siteName = $<HTMLElement>("site-name");
const recentSection = $<HTMLElement>("recent-section");
const recentEl = $<HTMLUListElement>("recent");

const JOB_POLL_MS = 1_000;

const KIND_LABEL: Record<SniffedMedia["kind"], string> = { hls: "HLS", dash: "DASH", file: "FILE" };

async function main(): Promise<void> {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  const pageUrl = isWebUrl(tab?.url) ? tab.url : undefined;
  void renderStatus();
  void renderSettings(pageUrl);
  if (tab?.id !== undefined) void renderMedia(tab.id, pageUrl, tab.title);
  void pollJobs();

  pageButton.disabled = !pageUrl;
  pageButton.addEventListener("click", () => {
    if (pageUrl) void enqueue(pageButton, pageUrl, pageUrl, tab?.title);
  });
}

async function renderStatus(): Promise<void> {
  const reply = await send({ kind: "vg:status" });
  if (reply.ok && reply.app.toolsReady) {
    setStatus(`Connected · v${reply.app.version}`, "ok");
  } else if (reply.ok) {
    setStatus("Setup needed", "warn");
    showSetup("VidGrab needs yt-dlp to download.", "brew install yt-dlp");
  } else {
    setStatus(reply.error.code === "not_installed" ? "Not installed" : "App not running", "err");
    showSetup(errorText(reply.error));
  }
}

function setStatus(text: string, tone: "ok" | "warn" | "err"): void {
  statusEl.textContent = text;
  statusEl.className = `status ${tone}`;
}

function showSetup(message: string, command?: string): void {
  const p = document.createElement("p");
  p.textContent = message;
  setupEl.replaceChildren(p);
  if (command) {
    const code = document.createElement("code");
    code.textContent = command;
    setupEl.append(code);
  }
  setupEl.hidden = false;
}

async function renderMedia(tabId: number, pageUrl: string | undefined, pageTitle: string | undefined): Promise<void> {
  const reply = await send({ kind: "vg:tabMedia", tabId });
  const items = reply.ok ? reply.items : [];
  emptyEl.hidden = items.length > 0;
  mediaEl.replaceChildren(
    ...items.map((item) => {
      const li = document.createElement("li");
      const kind = document.createElement("span");
      kind.className = "kind";
      kind.textContent = KIND_LABEL[item.kind];

      const where = document.createElement("span");
      where.className = "where";
      const host = document.createElement("span");
      host.className = "host";
      const url = new URL(item.url);
      host.textContent = url.hostname + url.pathname;
      host.title = item.url;
      const size = document.createElement("span");
      size.className = "size";
      size.textContent = formatBytes(item.size) || "Stream";
      where.append(host, size);

      const button = document.createElement("button");
      button.type = "button";
      button.textContent = "Download";
      button.addEventListener("click", () => void enqueue(button, item.url, pageUrl, pageTitle));
      li.append(kind, where, button);
      return li;
    }),
  );
}

async function enqueue(button: HTMLButtonElement, mediaUrl: string, pageUrl: string | undefined, title?: string): Promise<void> {
  const original = button.textContent;
  button.disabled = true;
  button.textContent = "Adding…";
  const reply = await send({
    kind: "vg:download",
    mediaUrl,
    ...(pageUrl ? { pageUrl } : {}),
    ...(title ? { title } : {}),
  });
  if (reply.ok) {
    button.textContent = "Added";
    void pollJobs();
  } else {
    button.textContent = original;
    button.disabled = false;
    showError(reply.error);
  }
}

function showError(error: BridgeError): void {
  showSetup(errorText(error));
}

/** Refreshes recent jobs while the popup is open; it stops when the popup closes. */
async function pollJobs(): Promise<void> {
  const reply = await send({ kind: "vg:jobs" });
  const jobs = reply.ok ? reply.jobs.filter((job) => job.state !== "missing") : [];
  renderJobs(jobs);
  if (jobs.some((job) => job.state === "queued" || job.state === "running")) {
    setTimeout(() => void pollJobs(), JOB_POLL_MS);
  }
}

function renderJobs(jobs: JobStatus[]): void {
  recentSection.hidden = jobs.length === 0;
  recentEl.replaceChildren(
    ...jobs.map((job) => {
      const li = document.createElement("li");
      li.className = "job";
      const remote = job.state === "completed" && isWebUrl(job.remoteUrl) ? job.remoteUrl : undefined;
      const title = document.createElement(remote ? "a" : "span");
      title.className = "job-title";
      title.textContent = job.title;
      title.title = job.error ?? (remote ? "Open in cloud storage" : job.title);
      if (remote && title instanceof HTMLAnchorElement) {
        title.href = remote;
        title.addEventListener("click", (event) => {
          event.preventDefault();
          void chrome.tabs.create({ url: remote });
        });
      }
      const state = document.createElement("span");
      state.className = `job-state${job.state === "completed" ? " done" : job.state === "failed" ? " failed" : ""}`;
      state.textContent = jobLabel(job);
      li.append(title, state);
      if (job.state === "running") {
        if (job.uploading) li.classList.add("uploading");
        const bar = document.createElement("progress");
        bar.max = 1;
        if (job.fraction !== undefined && !job.postProcessing) bar.value = job.fraction;
        li.append(bar);
      }
      return li;
    }),
  );
}

async function renderSettings(pageUrl: string | undefined): Promise<void> {
  let settings = await loadSettings();
  const host = pageUrl ? new URL(pageUrl).hostname : undefined;

  overlayToggle.checked = settings.overlay;
  siteToggle.disabled = !host || !settings.overlay;
  siteToggle.checked = host ? !settings.disabledSites.includes(host) : false;
  siteName.textContent = host ?? "this site";

  overlayToggle.addEventListener("change", () => {
    settings = { ...settings, overlay: overlayToggle.checked };
    siteToggle.disabled = !host || !settings.overlay;
    void saveSettings(settings);
  });
  siteToggle.addEventListener("change", () => {
    if (!host) return;
    settings = toggleSite(settings, host, !siteToggle.checked);
    void saveSettings(settings);
  });
}

void main();
