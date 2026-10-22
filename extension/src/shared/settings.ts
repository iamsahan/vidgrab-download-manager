// User preferences, stored in chrome.storage.local and shared by the popup and content scripts.

import { isSaveDestination, type SaveDestination } from "./protocol";

export interface Settings {
  /** Show the hover button on videos. */
  overlay: boolean;
  /** Hostnames where the hover button is hidden. */
  disabledSites: string[];
  /** The last "Save to" choice in the video menu; unset means the app's default. */
  lastDestination?: SaveDestination;
}

export const DEFAULT_SETTINGS: Settings = { overlay: true, disabledSites: [] };
const KEY = "settings";

export function normalizeSettings(value: unknown): Settings {
  if (typeof value !== "object" || value === null) return { ...DEFAULT_SETTINGS };
  const v = value as Record<string, unknown>;
  const settings: Settings = {
    overlay: typeof v.overlay === "boolean" ? v.overlay : DEFAULT_SETTINGS.overlay,
    disabledSites: Array.isArray(v.disabledSites)
      ? v.disabledSites.filter((s): s is string => typeof s === "string").slice(0, 500)
      : [],
  };
  if (isSaveDestination(v.lastDestination)) settings.lastDestination = v.lastDestination;
  return settings;
}

export async function loadSettings(): Promise<Settings> {
  try {
    const stored = await chrome.storage.local.get(KEY);
    return normalizeSettings(stored[KEY]);
  } catch {
    return { ...DEFAULT_SETTINGS };
  }
}

export async function saveSettings(settings: Settings): Promise<void> {
  await chrome.storage.local.set({ [KEY]: settings });
}

export function onSettingsChanged(listener: (settings: Settings) => void): void {
  chrome.storage.onChanged.addListener((changes, area) => {
    if (area === "local" && changes[KEY]) listener(normalizeSettings(changes[KEY].newValue));
  });
}

/** The top-level site for this frame: embedded players follow the page they're on. */
export function siteKey(location: Location = window.location): string {
  const origins = location.ancestorOrigins;
  const top = origins && origins.length > 0 ? origins[origins.length - 1] : location.origin;
  try {
    return new URL(top ?? location.origin).hostname;
  } catch {
    return location.hostname;
  }
}

export function toggleSite(settings: Settings, host: string, disabled: boolean): Settings {
  const others = settings.disabledSites.filter((s) => s !== host);
  return { ...settings, disabledSites: disabled ? [...others, host] : others };
}
