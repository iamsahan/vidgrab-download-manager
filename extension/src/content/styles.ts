// Overlay styles, applied as a constructed stylesheet inside the shadow root. Constructed
// sheets aren't affected by the page's CSS or blocked by its style-src policy.

export const OVERLAY_CSS = `
:host { all: initial; }
.wrap {
  position: fixed; z-index: 2147483647;
  display: flex; flex-direction: column; align-items: flex-end; gap: 6px;
  font: 13px/1.35 -apple-system, BlinkMacSystemFont, "Segoe UI", system-ui, sans-serif;
  color: #f5f5f7; -webkit-font-smoothing: antialiased;
}
.wrap[hidden], .panel[hidden] { display: none; }
.btn {
  display: inline-flex; align-items: center; gap: 6px;
  height: 30px; padding: 0 12px 0 10px; border: 0; border-radius: 15px;
  background: rgba(18, 18, 22, .82); color: #fff; font: inherit; font-weight: 600;
  cursor: pointer; backdrop-filter: blur(12px);
  box-shadow: 0 2px 10px rgba(0, 0, 0, .35), inset 0 0 0 1px rgba(255, 255, 255, .14);
  transition: background-color .15s ease, transform .1s ease;
}
.btn:hover, .btn[aria-expanded="true"] { background: #4f46e5; }
.btn:active { transform: scale(.97); }
.btn:focus-visible, .opt:focus-visible { outline: 2px solid #a5b4fc; outline-offset: 2px; }
svg { width: 16px; height: 16px; flex: none; fill: none; stroke: currentColor; stroke-width: 2; stroke-linecap: round; stroke-linejoin: round; }
.panel {
  width: 264px; max-height: min(60vh, 420px); overflow: auto; padding: 6px; box-sizing: border-box;
  border-radius: 12px; background: rgba(22, 22, 27, .95); backdrop-filter: blur(16px);
  box-shadow: 0 12px 32px rgba(0, 0, 0, .45), inset 0 0 0 1px rgba(255, 255, 255, .1);
}
.title {
  padding: 6px 8px 8px; margin-bottom: 4px; font-weight: 600; color: #fff;
  white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
  border-bottom: 1px solid rgba(255, 255, 255, .08);
}
.dest { display: flex; align-items: center; gap: 8px; padding: 2px 8px 8px; }
.dest-label { color: rgba(255, 255, 255, .6); font-size: 12px; white-space: nowrap; }
.seg { display: flex; flex: 1; gap: 2px; padding: 2px; border-radius: 8px; background: rgba(255, 255, 255, .08); }
.seg button {
  flex: 1; border: 0; border-radius: 6px; padding: 4px 6px; background: transparent;
  color: rgba(255, 255, 255, .75); font: inherit; font-size: 12px; cursor: pointer;
}
.seg button:hover { color: #fff; }
.seg button[aria-pressed="true"] { background: #4f46e5; color: #fff; font-weight: 600; }
.seg button:focus-visible { outline: 2px solid #a5b4fc; outline-offset: 1px; }
.opt {
  display: flex; width: 100%; align-items: center; justify-content: space-between; gap: 10px;
  padding: 8px; border: 0; border-radius: 8px; background: transparent; color: inherit;
  font: inherit; text-align: left; cursor: pointer;
}
.opt:hover { background: rgba(99, 102, 241, .32); }
.quality { font-weight: 600; }
.meta { color: rgba(255, 255, 255, .6); font-variant-numeric: tabular-nums; white-space: nowrap; }
.msg { display: flex; align-items: flex-start; gap: 8px; padding: 10px 8px; color: rgba(255, 255, 255, .85); }
.msg.error { color: #fca5a5; }
.msg.ok { color: #86efac; }
.spinner {
  width: 14px; height: 14px; margin-top: 1px; flex: none; box-sizing: border-box; border-radius: 50%;
  border: 2px solid rgba(255, 255, 255, .25); border-top-color: #fff; animation: spin .8s linear infinite;
}
@keyframes spin { to { transform: rotate(360deg); } }
@media (prefers-reduced-motion: reduce) {
  .btn { transition: none; }
  .spinner { animation-duration: 2.4s; }
}
`;
