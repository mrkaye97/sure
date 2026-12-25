// Pure geometry helpers for the resizable app sidebar.
//
// Kept free of any DOM access so the clamping logic can be unit-tested in
// isolation. Must be kept in sync with
// test/javascript/utils/sidebar_resize_test.mjs, and with the inline script in
// app/views/layouts/shared/_head.html.erb, which repeats these bounds to apply
// the stored width before the first paint.

// Width of the always-visible icon navbar to the left of the sidebar.
export const SIDEBAR_NAVBAR_WIDTH = 84;
// Smallest a sidebar may shrink to while still being usable.
export const SIDEBAR_MIN_WIDTH = 240;
// Minimum breathing room the center content must always keep so the dashboard
// stays legible no matter how wide the sidebar is dragged.
export const SIDEBAR_MIN_MAIN_WIDTH = 400;

export const SIDEBAR_DEFAULT_WIDTH = 320;
// Hard upper bound, regardless of how much room is available.
export const SIDEBAR_ABS_MAX = 480;

// Clamp a requested sidebar width to a value that respects the bounds
// AND guarantees the center column keeps at least SIDEBAR_MIN_MAIN_WIDTH.
//
// rawWidth   - desired width in px (e.g. derived from the pointer position)
// viewportWidth - window.innerWidth
export function clampSidebarWidth(
  rawWidth,
  {
    viewportWidth,
    navbarWidth = SIDEBAR_NAVBAR_WIDTH,
    min = SIDEBAR_MIN_WIDTH,
    minMain = SIDEBAR_MIN_MAIN_WIDTH,
    absMax = Number.POSITIVE_INFINITY,
  } = {},
) {
  const available = viewportWidth - navbarWidth - minMain;
  // Never let the computed max fall below `min`; if the viewport is genuinely
  // too small we pin to `min` and accept the squeeze rather than going invalid.
  const max = Math.max(min, Math.min(absMax, available));
  const clamped = Math.min(Math.max(rawWidth, min), max);
  return Math.round(clamped);
}
