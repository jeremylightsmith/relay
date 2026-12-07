// RE527 — the story map's two sticky header rows grow to fit a long name.
//
// The grid's first two tracks are `minmax(56px, auto) minmax(40px, auto)`, so a wrapped activity
// or step name makes its row taller instead of painting over the first body cell. The activity
// row pins at `top:0`. The step row must pin right under it, at the activity row's REAL height,
// and CSS can't express that: a sticky `top` can't reference another row's size. So
// HamacaWeb.StoryMapComponents renders the step row's `top` as `var(--story-map-h1, 56px)`, and
// this hook keeps `--story-map-h1` equal to the grid's first resolved row track. With no JS, or a
// value it can't parse, the CSS fallback (the 56px minimum) applies, which is the pre-RE527
// offset.
//
// WHY IT LIVES ON #story-map-surface, NOT #story-map-grid: the grid's `style` is server-rendered
// and changes with the map, so a property set there would fight every patch. The surface renders
// with no `style`, and the property inherits from it into the grid. LiveView's morphdom still
// strips client-set attributes the server didn't render, so `updated()` re-applies the value
// after every patch (LiveView calls it synchronously after the morph, before paint). Compare
// against the element's CURRENT value, never a cached one, or a wiped value is never restored.
//
// The grid is looked up by id on every measure rather than cached: an empty board renders no
// grid, and the first activity creates a new one (see StoryMapDnD's `gridOrigin()`).
//
// The ResizeObserver can't loop: writing the property moves sticky offsets but never changes the
// grid's box size, and the write is skipped when the value is unchanged.
const SURFACE_ID = "story-map-surface"
const GRID_ID = "story-map-grid"
const PROPERTY = "--story-map-h1"

const StoryMapHeaderRows = {
  mounted() {
    this.observed = null
    this.observer = new ResizeObserver(() => this.measure())
    this.observe()
    this.measure()
  },

  updated() {
    this.observe()
    this.measure()
  },

  destroyed() {
    this.observer.disconnect()
    this.observed = null
  },

  // Follows the grid across a re-render: observes the current node and drops the old one.
  observe() {
    const grid = document.getElementById(GRID_ID)
    if (grid === this.observed) return
    if (this.observed) this.observer.unobserve(this.observed)
    if (grid) this.observer.observe(grid)
    this.observed = grid
  },

  // Copies the grid's first resolved row track ("84px" of "84px 40px 210px 44px") to the
  // surface. No grid (an empty board) or an unparseable value leaves the CSS fallback in charge.
  measure() {
    const grid = document.getElementById(GRID_ID)
    if (!grid) return

    const first = getComputedStyle(grid).gridTemplateRows.trim().split(/\s+/)[0]
    const px = parseFloat(first)
    if (Number.isNaN(px)) return

    const value = `${px}px`
    if (this.el.style.getPropertyValue(PROPERTY) !== value) this.el.style.setProperty(PROPERTY, value)
  },
}

export default StoryMapHeaderRows
