import { DESTINATION_LABEL, type BridgeError, type FormatOption, type JobStatus } from "./protocol";

export function formatBytes(bytes: number | undefined): string {
  if (bytes === undefined || !Number.isFinite(bytes) || bytes <= 0) return "";
  const units = ["B", "KB", "MB", "GB", "TB"];
  let value = bytes;
  let unit = 0;
  while (value >= 1000 && unit < units.length - 1) {
    value /= 1000;
    unit += 1;
  }
  return `${value.toFixed(value < 10 && unit > 0 ? 1 : 0)} ${units[unit]}`;
}

/** Splits an option into a headline ("1080p") and details ("MP4 · 240 MB"). */
export function optionLabel(option: FormatOption): { quality: string; meta: string } {
  const quality = option.audioOnly ? "Audio only" : option.height ? `${option.height}p` : "Best quality";
  const meta = [option.ext.toUpperCase(), formatBytes(option.approxBytes)].filter(Boolean).join(" · ");
  return { quality, meta };
}

/** User-facing copy for every error code. */
export function errorText(error: BridgeError): string {
  switch (error.code) {
    case "not_installed":
      return "The VidGrab app isn't installed on this Mac.";
    case "app_unavailable":
      return "Couldn't reach the VidGrab app. Open it and try again.";
    case "tool_missing":
      return "VidGrab needs a quick setup. Open the app to finish.";
    case "drm_protected":
      return "This video is protected and can't be downloaded.";
    case "probe_failed":
      return "Couldn't find a downloadable stream. Play the video for a few seconds, then try again.";
    case "timeout":
      return "VidGrab took too long to respond. Try again.";
    case "destination_unavailable":
      return "That cloud account isn't connected. Connect it in VidGrab Settings, under Cloud.";
    case "extension_reloaded":
      return "VidGrab was updated. Reload this page to continue.";
    case "invalid_request":
    case "internal_error":
      return "Something went wrong. Try again.";
  }
}

/** Short status for a job, as shown on the overlay button and in the popup. */
export function jobLabel(job: JobStatus): string {
  switch (job.state) {
    case "queued":
      return "Waiting";
    case "running":
      if (job.uploading) return job.fraction === undefined ? "Uploading" : `Uploading ${Math.floor(job.fraction * 100)}%`;
      if (job.postProcessing) return "Finishing";
      return job.fraction === undefined ? "Downloading" : `${Math.floor(job.fraction * 100)}%`;
    case "paused":
      return "Paused";
    case "completed":
      return job.destination && job.destination !== "local" ? `In ${DESTINATION_LABEL[job.destination]}` : "Downloaded";
    case "failed":
      return "Failed";
    case "cancelled":
      return "Cancelled";
    case "missing":
      return "Removed";
  }
}
