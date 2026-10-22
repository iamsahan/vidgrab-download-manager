// Hover download button for every <video>. Runs in all frames in the isolated world. The UI
// lives in a closed shadow root, so page CSS can't restyle it and page scripts can't reach in.
// All dynamic text is set with textContent; nothing from the page or the app is parsed as HTML.

import { errorText, jobLabel, optionLabel } from "../shared/format";
import { send } from "../shared/messages";
import {
  DESTINATION_LABEL,
  isFinalState,
  type BridgeError,
  type FormatOption,
  type ProbeResult,
  type SaveDestination,
} from "../shared/protocol";
import { siteKey, type Settings, loadSettings, onSettingsChanged, saveSettings } from "../shared/settings";
import { OVERLAY_CSS } from "./styles";

const MIN_WIDTH = 160;
const MIN_HEIGHT = 90;
const HIDE_DELAY_MS = 700;
const CLOSE_AFTER_SUCCESS_MS = 2_500;
const POLL_MS = 1_000;
/** How long the list of save destinations from the app is reused. */
const DESTINATIONS_TTL_MS = 60_000;
const SHORT_DESTINATION: Record<SaveDestination, string> = { local: "Mac", googleDrive: "Drive" };

const SVG_NS = "http://www.w3.org/2000/svg";
const ICON_DOWNLOAD = ["M12 4v11", "m7 10 5 5 5-5", "M5 20h14"];

interface CachedProbe {
  src: string;
  mediaUrl: string;
  probe: ProbeResult;
}

class Overlay {
  private readonly host = document.createElement("vidgrab-overlay");
  private readonly wrap = document.createElement("div");
  private readonly button = document.createElement("button");
  private readonly label = document.createElement("span");
  private readonly panel = document.createElement("div");
  private readonly cache = new WeakMap<HTMLVideoElement, CachedProbe>();
  /** The job started from each video, so its button can show progress. */
  private readonly jobs = new WeakMap<HTMLVideoElement, string>();
  private poll: ReturnType<typeof setInterval> | undefined;

  private video: HTMLVideoElement | null = null;
  private menuOpen = false;
  private busy = false;
  private enabled = true;
  private pointer = { x: -1, y: -1 };
  private frame = 0;
  private hideTimer: ReturnType<typeof setTimeout> | undefined;
  /** Destinations the app offers; more than one means cloud uploads are set up. */
  private destinations: SaveDestination[] = ["local"];
  private destination: SaveDestination | undefined;
  private destinationsFetchedAt = 0;
  private settings: Settings | undefined;

  constructor() {
    const root = this.host.attachShadow({ mode: "closed" });
    const sheet = new CSSStyleSheet();
    sheet.replaceSync(OVERLAY_CSS);
    root.adoptedStyleSheets = [sheet];

    this.wrap.className = "wrap";
    this.wrap.hidden = true;
    this.button.className = "btn";
    this.button.type = "button";
    this.button.setAttribute("aria-haspopup", "menu");
    this.button.setAttribute("aria-expanded", "false");
    this.label.textContent = "Download";
    this.button.append(icon(ICON_DOWNLOAD), this.label);
    this.panel.className = "panel";
    this.panel.hidden = true;
    this.panel.setAttribute("role", "menu");
    this.wrap.append(this.button, this.panel);
    root.append(this.wrap);

    this.button.addEventListener("click", (event) => {
      event.stopPropagation();
      if (this.menuOpen) this.closeMenu();
      else void this.openMenu();
    });
  }

  start(settings: Settings): void {
    this.apply(settings);
    onSettingsChanged((next) => this.apply(next));

    document.addEventListener("mousemove", (e) => this.onPointer(e.clientX, e.clientY), { capture: true, passive: true });
    window.addEventListener("scroll", () => this.reposition(), { capture: true, passive: true });
    window.addEventListener("resize", () => this.reposition(), { passive: true });
    document.addEventListener("fullscreenchange", () => this.mount());
    document.addEventListener(
      "mousedown",
      (e) => {
        if (this.menuOpen && !e.composedPath().includes(this.host)) this.closeMenu();
      },
      { capture: true },
    );
    document.addEventListener("keydown", (e) => {
      if (e.key === "Escape" && this.menuOpen) this.closeMenu();
    });
  }

  private apply(settings: Settings): void {
    this.settings = settings;
    this.enabled = settings.overlay && !settings.disabledSites.includes(siteKey());
    if (!this.enabled) this.hide();
  }

  // ---- tracking ---------------------------------------------------------------------------

  private onPointer(x: number, y: number): void {
    this.pointer = { x, y };
    if (!this.frame) this.frame = requestAnimationFrame(() => this.track());
  }

  /** rAF-throttled: at most one hit test per frame. */
  private track(): void {
    this.frame = 0;
    if (!this.enabled) return;
    const video = this.videoAt(this.pointer.x, this.pointer.y);
    if (video) {
      this.show(video);
    } else if (!this.menuOpen && !this.busy && !this.wrap.hidden) {
      this.scheduleHide();
    }
  }

  private videoAt(x: number, y: number): HTMLVideoElement | null {
    // elementsFromPoint sees videos covered by transparent player controls.
    for (const el of document.elementsFromPoint(x, y)) {
      if (el === this.host) return this.video;
      if (el instanceof HTMLVideoElement && isLargeEnough(el)) return el;
    }
    // Fallback for videos inside open shadow roots or under pointer-events tricks.
    for (const video of document.getElementsByTagName("video")) {
      const r = video.getBoundingClientRect();
      if (isLargeEnough(video) && x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) return video;
    }
    return null;
  }

  private show(video: HTMLVideoElement): void {
    clearTimeout(this.hideTimer);
    if (video !== this.video) {
      if (this.menuOpen) this.closeMenu();
      this.video = video;
    }
    this.mount();
    this.wrap.hidden = false;
    this.reposition();
    this.syncJob();
  }

  private scheduleHide(): void {
    clearTimeout(this.hideTimer);
    this.hideTimer = setTimeout(() => this.hide(), HIDE_DELAY_MS);
  }

  private hide(): void {
    clearTimeout(this.hideTimer);
    this.stopPolling();
    this.closeMenu();
    this.wrap.hidden = true;
  }

  /** Keeps the overlay visible in fullscreen by moving it into the fullscreen element. */
  private mount(): void {
    const fullscreen = document.fullscreenElement;
    const parent = fullscreen && !(fullscreen instanceof HTMLVideoElement) ? fullscreen : document.documentElement;
    if (this.host.parentNode !== parent) parent.append(this.host);
  }

  private reposition(): void {
    if (this.wrap.hidden || !this.video) return;
    if (!this.video.isConnected) {
      this.hide();
      return;
    }
    const r = this.video.getBoundingClientRect();
    const viewportWidth = document.documentElement.clientWidth;
    const right = Math.min(r.right, viewportWidth);
    this.wrap.style.top = `${Math.max(r.top, 0) + 10}px`;
    this.wrap.style.right = `${Math.max(viewportWidth - right, 0) + 10}px`;
  }

  // ---- menu -------------------------------------------------------------------------------

  private async openMenu(): Promise<void> {
    const video = this.video;
    if (!video) return;
    this.menuOpen = true;
    this.button.setAttribute("aria-expanded", "true");
    this.panel.hidden = false;

    if (video.mediaKeys) {
      this.renderMessage(errorText({ code: "drm_protected", message: "" }), "error");
      return;
    }
    const src = video.currentSrc;
    const cached = this.cache.get(video);
    if (cached && cached.src === src) {
      await this.refreshDestinations();
      if (this.menuOpen && this.video === video) this.renderOptions(cached.probe, cached.mediaUrl);
      return;
    }

    this.renderMessage("Finding qualities…", "loading");
    this.busy = true;
    const [reply] = await Promise.all([
      send(/^https?:/i.test(src) ? { kind: "vg:probe", videoSrc: src } : { kind: "vg:probe" }),
      this.refreshDestinations(),
    ]);
    this.busy = false;
    if (!this.menuOpen || this.video !== video) return; // closed or moved on meanwhile

    if (reply.ok) {
      this.cache.set(video, { src, mediaUrl: reply.mediaUrl, probe: reply.probe });
      this.renderOptions(reply.probe, reply.mediaUrl);
    } else {
      this.renderError(reply.error);
    }
  }

  private closeMenu(): void {
    this.menuOpen = false;
    this.button.setAttribute("aria-expanded", "false");
    this.panel.hidden = true;
    this.panel.replaceChildren();
  }

  private renderOptions(probe: ProbeResult, mediaUrl: string): void {
    const title = document.createElement("div");
    title.className = "title";
    title.textContent = probe.title;
    title.title = probe.title;

    const header: HTMLElement[] = [title];
    if (this.destinations.length > 1) header.push(this.destinationPicker());

    const items = probe.options.map((option) => {
      const { quality, meta } = optionLabel(option);
      const row = document.createElement("button");
      row.type = "button";
      row.className = "opt";
      row.setAttribute("role", "menuitem");
      const q = document.createElement("span");
      q.className = "quality";
      q.textContent = quality;
      const m = document.createElement("span");
      m.className = "meta";
      m.textContent = meta;
      row.append(q, m);
      row.addEventListener("click", () => void this.download(option, probe.title, mediaUrl));
      return row;
    });
    this.panel.replaceChildren(...header, ...items);
    items[0]?.focus({ preventScroll: true });
  }

  /** Segmented "Save to: Mac | Drive" control; the choice is remembered. */
  private destinationPicker(): HTMLElement {
    const row = document.createElement("div");
    row.className = "dest";
    const label = document.createElement("span");
    label.className = "dest-label";
    label.textContent = "Save to";
    const group = document.createElement("div");
    group.className = "seg";
    group.setAttribute("role", "group");
    group.setAttribute("aria-label", "Save to");

    const buttons = this.destinations.map((destination) => {
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = SHORT_DESTINATION[destination];
      button.title = DESTINATION_LABEL[destination];
      button.setAttribute("aria-pressed", String(destination === this.destination));
      button.addEventListener("click", () => {
        this.destination = destination;
        buttons.forEach((b, i) => b.setAttribute("aria-pressed", String(this.destinations[i] === destination)));
        if (this.settings) void saveSettings({ ...this.settings, lastDestination: destination });
      });
      return button;
    });
    group.append(...buttons);
    row.append(label, group);
    return row;
  }

  /** Asks the app which destinations exist (cached briefly) and picks the current one. */
  private async refreshDestinations(): Promise<void> {
    if (Date.now() - this.destinationsFetchedAt < DESTINATIONS_TTL_MS) return;
    const status = await send({ kind: "vg:status" });
    if (!status.ok) return;
    this.destinationsFetchedAt = Date.now();
    this.destinations = status.app.destinations?.length ? status.app.destinations : ["local"];
    const remembered = this.settings?.lastDestination;
    this.destination =
      remembered && this.destinations.includes(remembered) ? remembered : (status.app.defaultDestination ?? "local");
  }

  private async download(option: FormatOption, title: string, mediaUrl: string): Promise<void> {
    const video = this.video;
    this.renderMessage("Adding to VidGrab…", "loading");
    this.busy = true;
    const destination = this.destinations.length > 1 ? this.destination : undefined;
    const reply = await send({
      kind: "vg:download",
      mediaUrl,
      format: option.selector,
      title,
      ...(destination ? { destination } : {}),
    });
    this.busy = false;
    if (reply.ok && video) {
      this.jobs.set(video, reply.jobId);
      if (video === this.video) this.syncJob();
    }
    if (!this.menuOpen) return;
    if (reply.ok) {
      this.renderMessage(
        destination && destination !== "local" ? `Added. It will upload to ${DESTINATION_LABEL[destination]}.` : "Added to VidGrab",
        "ok",
      );
      setTimeout(() => this.closeMenu(), CLOSE_AFTER_SUCCESS_MS);
    } else {
      this.renderError(reply.error);
    }
  }

  // ---- job progress ------------------------------------------------------------------------

  /** Shows the current video's job on the button, polling only while the button is visible. */
  private syncJob(): void {
    const jobId = this.video ? this.jobs.get(this.video) : undefined;
    if (!jobId) {
      this.stopPolling();
      this.label.textContent = "Download";
      return;
    }
    if (this.poll === undefined) {
      void this.refreshJob(jobId);
      this.poll = setInterval(() => void this.refreshJob(jobId), POLL_MS);
    }
  }

  private async refreshJob(jobId: string): Promise<void> {
    const reply = await send({ kind: "vg:jobs", jobIds: [jobId] });
    const job = reply.ok ? reply.jobs[0] : undefined;
    if (!this.video || this.jobs.get(this.video) !== jobId) return; // moved to another video
    if (!job) {
      this.stopPolling();
      return;
    }
    this.label.textContent = jobLabel(job);
    if (isFinalState(job.state)) {
      this.stopPolling();
      if (job.state === "missing" || job.state === "cancelled") {
        this.jobs.delete(this.video);
        this.label.textContent = "Download";
      }
    }
  }

  private stopPolling(): void {
    clearInterval(this.poll);
    this.poll = undefined;
  }

  private renderError(error: BridgeError): void {
    this.renderMessage(errorText(error), "error");
  }

  private renderMessage(text: string, tone: "loading" | "ok" | "error"): void {
    const row = document.createElement("div");
    row.className = `msg ${tone}`;
    row.setAttribute("role", tone === "error" ? "alert" : "status");
    if (tone === "loading") {
      const spinner = document.createElement("span");
      spinner.className = "spinner";
      row.append(spinner);
    }
    const label = document.createElement("span");
    label.textContent = text;
    row.append(label);
    this.panel.replaceChildren(row);
  }
}

function isLargeEnough(video: HTMLVideoElement): boolean {
  const r = video.getBoundingClientRect();
  return r.width >= MIN_WIDTH && r.height >= MIN_HEIGHT;
}

function icon(paths: string[]): SVGSVGElement {
  const svg = document.createElementNS(SVG_NS, "svg");
  svg.setAttribute("viewBox", "0 0 24 24");
  svg.setAttribute("aria-hidden", "true");
  for (const d of paths) {
    const path = document.createElementNS(SVG_NS, "path");
    path.setAttribute("d", d);
    svg.append(path);
  }
  return svg;
}

// Injected once per frame even if Chrome re-runs the script after an extension update.
const marker = "__vidgrabOverlay";
const scope = window as unknown as Record<string, unknown>;
if (!scope[marker]) {
  scope[marker] = true;
  void loadSettings().then((settings) => new Overlay().start(settings));
}
