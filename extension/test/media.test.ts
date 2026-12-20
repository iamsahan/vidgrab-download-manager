import { describe, expect, it } from "vitest";
import { TabMediaStore, candidates, classify, fileStem, jobTitle, type SniffedMedia } from "../src/background/media";

describe("classify", () => {
  it.each([
    ["https://cdn.example.com/master.m3u8?token=1", undefined, "hls"],
    ["https://cdn.example.com/playlist", "application/vnd.apple.mpegurl", "hls"],
    ["https://cdn.example.com/manifest.mpd", undefined, "dash"],
    ["https://cdn.example.com/stream", "application/dash+xml; charset=utf-8", "dash"],
    ["https://cdn.example.com/movie.mp4", undefined, "file"],
    ["https://cdn.example.com/blob", "video/webm", "file"],
  ] as const)("%s (%s) is %s", (url, type, kind) => {
    expect(classify(url, type)).toBe(kind);
  });

  it.each([
    ["https://cdn.example.com/seg-001.ts", undefined],
    ["https://cdn.example.com/chunk.m4s", "video/mp4"],
    ["https://cdn.example.com/seg", "video/mp2t"],
    ["https://cdn.example.com/subs.vtt", undefined],
    ["https://rr1---sn.googlevideo.com/videoplayback?itag=22", "video/mp4"],
    ["https://cdn.example.com/page.html", "text/html"],
    ["blob:https://example.com/123", "video/mp4"],
    ["data:video/mp4;base64,AAAA", "video/mp4"],
    ["not a url", "video/mp4"],
  ] as const)("ignores %s", (url, type) => {
    expect(classify(url, type)).toBeNull();
  });
});

describe("TabMediaStore", () => {
  const media = (url: string, extra: Partial<SniffedMedia> = {}): SniffedMedia => ({
    url, kind: "hls", frameId: 0, seenAt: 1, ...extra,
  });

  it("dedupes by URL and fills in a late size", () => {
    const store = new TabMediaStore();
    expect(store.add(1, media("https://a/x.m3u8"))).toBe(true);
    expect(store.add(1, media("https://a/x.m3u8"))).toBe(false);
    expect(store.add(1, media("https://a/x.m3u8", { size: 10 }))).toBe(true);
    expect(store.list(1)).toEqual([media("https://a/x.m3u8", { size: 10 })]);
  });

  it("caps each tab and keeps the newest entries", () => {
    const store = new TabMediaStore();
    for (let i = 0; i < 50; i++) store.add(1, media(`https://a/${i}.m3u8`));
    const list = store.list(1);
    expect(list).toHaveLength(40);
    expect(list[0]?.url).toBe("https://a/10.m3u8");
  });

  it("round-trips through JSON and drops junk", () => {
    const store = new TabMediaStore();
    store.add(7, media("https://a/x.m3u8"));
    const restored = TabMediaStore.fromJSON({ ...JSON.parse(JSON.stringify(store)), 8: [{ nope: true }], 9: "bad" });
    expect(restored.list(7)).toEqual(store.list(7));
    expect(restored.list(8)).toEqual([]);
  });

  it("clears a tab", () => {
    const store = new TabMediaStore();
    store.add(1, media("https://a/x.m3u8"));
    expect(store.clear(1)).toBe(true);
    expect(store.clear(1)).toBe(false);
  });
});

describe("candidates", () => {
  const sniffed: SniffedMedia[] = [
    { url: "https://cdn/b.mp4", kind: "file", frameId: 0, size: 5_000_000, seenAt: 1 },
    { url: "https://cdn/other-frame.m3u8", kind: "hls", frameId: 3, seenAt: 1 },
    { url: "https://cdn/master.m3u8", kind: "hls", frameId: 2, seenAt: 2 },
    { url: "https://cdn/variant.m3u8", kind: "hls", frameId: 2, seenAt: 3 },
    { url: "https://cdn/big.mp4", kind: "file", frameId: 0, size: 90_000_000, seenAt: 4 },
  ];

  it("orders frame, page, same-frame manifests, then files", () => {
    const urls = candidates(
      { frameUrl: "https://player.example/embed/1", pageUrl: "https://blog.example/post", frameId: 2, sniffed },
      10,
    );
    expect(urls).toEqual([
      "https://player.example/embed/1",
      "https://blog.example/post",
      "https://cdn/master.m3u8",
      "https://cdn/variant.m3u8",
      "https://cdn/other-frame.m3u8",
      "https://cdn/big.mp4",
      "https://cdn/b.mp4",
    ]);
  });

  it("dedupes, skips non-web URLs and respects the limit", () => {
    const urls = candidates({
      frameUrl: "https://site/watch",
      pageUrl: "https://site/watch",
      videoSrc: "blob:https://site/abc",
      sniffed: [],
    });
    expect(urls).toEqual(["https://site/watch"]);
    expect(candidates({ pageUrl: "https://p", sniffed })).toHaveLength(4);
  });
});

describe("jobTitle", () => {
  const hls = "https://cdn.example/v/123/master.m3u8?token=a.b";

  it("reads the file stem", () => {
    expect(fileStem(hls)).toBe("master");
    expect(fileStem("https://v.example/remote_control.php?file=x/y")).toBe("remote_control");
  });

  it("replaces a placeholder probe title with the page title", () => {
    expect(jobTitle(hls, "master", "Great video")).toBe("Great video");
    expect(jobTitle(hls, undefined, "Great video")).toBe("Great video");
    expect(jobTitle(hls, "  ", "Great video")).toBe("Great video");
  });

  it("keeps a real title", () => {
    expect(jobTitle(hls, "Real title", "Page")).toBe("Real title");
  });

  it("falls back to whatever exists", () => {
    expect(jobTitle(hls, "master", undefined)).toBe("master");
    expect(jobTitle(hls, undefined, undefined)).toBeUndefined();
  });
});
