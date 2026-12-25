import { Controller } from "@hotwired/stimulus";
import {
  SIDEBAR_ABS_MAX,
  SIDEBAR_DEFAULT_WIDTH,
  clampSidebarWidth,
} from "utils/sidebar_resize";
import {
  holdLayoutAnimating,
  markLayoutAnimating,
} from "utils/layout_animating";

// Drives the draggable divider on the left (accounts) sidebar. The chosen width is stored as a CSS variable on the root layout
// element and on <html> (consumed via `max-width: var(--left-sidebar-width)`) and persisted
// per-device in localStorage. Width changes compose with the show/hide toggle
// owned by app_layout_controller — collapsing wins via `w-0`, reopening
// restores the last width.
//
// Connects to data-controller="sidebar-resize"
export default class extends Controller {
  static targets = ["leftSidebar"];

  static STORAGE_KEY = "sure.sidebarWidth.left";
  // Keyboard nudge step (px) for the focusable divider handle.
  static KEY_STEP = 16;

  #drag = null;
  #onMove = null;
  #onUp = null;
  #handle = null;

  connect() {
    this.#applyStoredWidth();
  }

  // Ends a drag in progress as a pointerup would: Stimulus reuses this
  // controller if the element connects again, and a #drag left set would
  // ignore every later pointerdown (and keep the drag's cursor).
  disconnect() {
    this.#endResize();
  }

  // Double-clicking the divider restores its default width.
  reset() {
    this.#commitWidth(SIDEBAR_DEFAULT_WIDTH);
  }

  start(event) {
    const sidebar = this.#sidebar();
    // One drag at a time: a second one would orphan the first's hold on
    // utils/layout_animating and leave the page marked.
    if (!sidebar || this.#drag) return;

    event.preventDefault();
    // The pointer that started the drag: only its events move or end it, so
    // another pointer (a second finger the browser cancels to scroll) can't
    // end a mouse or stylus drag still held.
    // A click on the divider (no movement) changes nothing: its position,
    // read against the sidebars' current sizes, could clamp the width.
    this.#drag = {
      sidebar,
      pointerId: event.pointerId,
      startX: event.clientX,
      moved: false,
      release: holdLayoutAnimating(),
    };

    // Suppress the open/close transition so the panel tracks the pointer 1:1.
    sidebar.style.transition = "none";
    document.body.style.userSelect = "none";
    document.body.style.cursor = "col-resize";

    this.#onMove = (moveEvent) => {
      if (this.#isDragPointer(moveEvent)) this.#resize(moveEvent);
    };
    this.#onUp = (upEvent) => {
      if (upEvent.type !== "blur" && !this.#isDragPointer(upEvent)) return;
      // Where the pointer was released is the drag's final width.
      if (upEvent.type === "pointerup") this.#resize(upEvent);
      this.#endResize();
    };
    window.addEventListener("pointermove", this.#onMove);
    window.addEventListener("pointerup", this.#onUp);
    // The browser can take a touch over (scrolling) and cancel the pointer.
    window.addEventListener("pointercancel", this.#onUp);
    // A button released outside the window, or the window losing focus
    // mid-drag, isn't guaranteed to reach the listeners above: capture the
    // pointer, and end the drag when that capture or the focus is lost.
    this.#handle = event.currentTarget;
    try {
      this.#handle?.setPointerCapture?.(event.pointerId);
    } catch (_e) {
      // Not an active pointer (a synthetic event): the window listeners remain.
    }
    this.#handle?.addEventListener("lostpointercapture", this.#onUp);
    window.addEventListener("blur", this.#onUp);
  }

  #isDragPointer(event) {
    const id = this.#drag?.pointerId;
    return id === undefined || event.pointerId === id;
  }

  #resize(event) {
    if (!this.#drag) return;
    if (!this.#drag.moved && event.clientX === this.#drag.startX) return;
    this.#drag.moved = true;

    // The handle sits on the sidebar's right edge.
    const rect = this.#drag.sidebar.getBoundingClientRect();
    this.#setWidth(this.#clamp(event.clientX - rect.left));
  }

  #endResize() {
    if (!this.#drag) return;

    const { sidebar, release } = this.#drag;
    release();
    // Lay out the final width while transitions are still off, as a stored
    // width is applied: restored first, a width written by the last move but
    // not yet laid out would animate (max-width) after the drag ended.
    sidebar.getBoundingClientRect();
    sidebar.style.transition = "";
    document.body.style.userSelect = "";
    document.body.style.cursor = "";
    this.#teardownListeners();

    if (this.#drag.moved) this.#persist(this.#currentWidth());
    this.#drag = null;
  }

  // Arrow keys nudge the focused divider; Home resets to the default width.
  key(event) {
    const step = this.constructor.KEY_STEP;
    let next;
    if (event.key === "ArrowRight") {
      next = this.#currentWidth() + step;
    } else if (event.key === "ArrowLeft") {
      next = this.#currentWidth() - step;
    } else if (event.key === "Home") {
      next = SIDEBAR_DEFAULT_WIDTH;
    } else {
      return;
    }

    event.preventDefault();
    this.#commitWidth(next);
  }

  // From the keyboard or a double-click: the sidebar animates to the new
  // width (its open/close transition), so the page is marked as for a toggle.
  #commitWidth(rawWidth) {
    const width = this.#clamp(rawWidth);
    const sidebar = this.#sidebar();
    if (sidebar && width !== this.#currentWidth())
      markLayoutAnimating(sidebar);
    this.#setWidth(width);
    this.#persist(width);
  }

  #applyStoredWidth() {
    let stored = Number.NaN;
    try {
      stored = Number.parseInt(
        localStorage.getItem(this.constructor.STORAGE_KEY),
        10,
      );
    } catch (_e) {
      // Storage blocked (private mode / locked down) — fall back to default.
    }
    const requested = Number.isFinite(stored) ? stored : SIDEBAR_DEFAULT_WIDTH;
    const width = this.#clamp(requested);
    // Once the page is laid out, a different stored width would animate the
    // sidebar (its max-width) on every page load, laying out the activity
    // rows each frame. A restored width applies at once instead.
    const sidebar = this.#sidebar();
    if (sidebar) sidebar.style.transition = "none";
    this.#setWidth(width);
    if (sidebar) {
      sidebar.getBoundingClientRect();
      sidebar.style.transition = "";
    }
  }

  #clamp(rawWidth) {
    return clampSidebarWidth(rawWidth, {
      viewportWidth: window.innerWidth || 1280,
      absMax: SIDEBAR_ABS_MAX,
    });
  }

  #persist(width) {
    try {
      localStorage.setItem(this.constructor.STORAGE_KEY, String(width));
    } catch (_e) {
      // Private browsing / storage disabled — width still applies for this session.
    }
  }

  // Also on <html>, where the head script puts the stored widths before the
  // first paint: a Turbo visit swaps in a new layout element without this
  // inline width, so until this controller connects the sidebar takes the
  // <html> one. Kept in step, a resize since the page loaded can't make the
  // new page start at the old width and slide to this one.
  #setWidth(width) {
    this.element.style.setProperty("--left-sidebar-width", `${width}px`);
    document.documentElement.style.setProperty("--left-sidebar-width", `${width}px`);
  }

  #currentWidth() {
    const value = Number.parseInt(
      this.element.style.getPropertyValue("--left-sidebar-width"),
      10,
    );
    return Number.isFinite(value) ? value : SIDEBAR_DEFAULT_WIDTH;
  }

  #sidebar() {
    return this.hasLeftSidebarTarget ? this.leftSidebarTarget : null;
  }

  #teardownListeners() {
    if (this.#onMove) window.removeEventListener("pointermove", this.#onMove);
    if (this.#onUp) {
      window.removeEventListener("pointerup", this.#onUp);
      window.removeEventListener("pointercancel", this.#onUp);
      window.removeEventListener("blur", this.#onUp);
      this.#handle?.removeEventListener("lostpointercapture", this.#onUp);
    }
    this.#onMove = null;
    this.#onUp = null;
    this.#handle = null;
  }
}
