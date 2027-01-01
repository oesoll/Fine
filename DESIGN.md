# Fine Design System

## 1. Direction

Fine is a quiet native workspace: a light glass navigation rail beside a
single uninterrupted white terminal canvas. The memorable moment is the
material boundary itself — translucent navigation ends at one hairline, then
the conversation becomes pure paper.

Fine preserves session identities, resume behavior, model choices and terminal
output. Presentation and metadata scheduling stay separate from the child CLI.

## 2. Color and material

- `canvas`: system white (`NSColor.textBackgroundColor`)
- `ink`: system label color; terminal ANSI uses the role palette below
- `secondaryInk`: system secondary label color
- `divider`: black at 7% opacity
- `hoverFill`: black at 4% opacity
- `selectedFill`: white at 62% opacity
- `selectedRim`: white at 72% opacity
- `controlFill`: black at 5% opacity
- `controlActive`: system label color
- `sidebarMaterial`: SwiftUI `.ultraThinMaterial`
- `glassSheenTop`: white at 30% opacity
- `glassSheenMiddle`: white at 10% opacity
- `glassTintBottom`: cool system window gray at 8% opacity
- `glassEdge`: black at 8% opacity

Outside the new-conversation home, glass is restricted to the sidebar. It uses native material over a truly
transparent window, a restrained top-left luminance veil, and a one-point
refractive edge beside the workspace. It uses no outer drop shadow. The
terminal never uses blur, tint, or translucent text. The home composer stays
clear system Liquid Glass (macOS 26+), tinted per theme (October 2026): night
`#090B13` at 62% on dark, milk white at 55% on paper. The earlier 12% tint let
the placeholder vanish into city lights; an opaque card read better but lost the
glass, so only the tint deepened. The suggestion pills use the same glass and
tint. Older systems get the same colour over ultra-thin material; Reduce
Transparency makes it solid.

## 3. Typography

- UI body: SF Pro system, 13 pt, medium
- Section label: SF Pro system, 10 pt, semibold, +0.25 tracking
- Home eyebrow: 12 pt with a breathing cyan signal dot, above the title
- Home title: Pretendard Regular, 30–38 pt, -1.4 tracking; the last word carries a
  pale cyan → lavender gradient (deep teal → violet on paper). Words resolve
  from a 10 pt blur one by one (70 ms stagger, critically damped) when the line changes
- Home prompt: Pretendard Regular 16 pt; captions Pretendard 11.5 pt
- Machine voice (key hints, Latin-only chips, timers): SF Mono 11–12 pt. Labels
  containing Hangul use Pretendard instead — monospaced fonts have no Hangul,
  and the fallback kept monospaced spaces, so words drifted apart
- Prompt: SF Pro system, 16 pt, regular
- Metadata: SF Pro system, 10 pt, medium, tabular where numeric
- Terminal: libghostty (Menlo 13 with the system Hangul fallback) and the role-based ANSI palette
- Terminal status: SF Mono, 10 pt, medium

Korean text must remain legible without artificial uppercase transformation.

## 4. Geometry and spacing

- Base unit: 4 pt
- Sidebar width: 248 pt
- Window split gap: 0 pt
- One physical pixel inside the trailing edge of the glass sidebar, with no layout gap
- Sidebar content inset: 12 pt
- Row height: 36 pt minimum
- Row radius: 8 pt
- Compact control radius: 9 pt
- Home composer radius: 20 pt
- Home content width: 720 pt maximum; 24–48 pt adaptive outer inset
- Titlebar clearance: 40 pt
- Terminal content inset: 12 pt block, 16 pt inline
- Terminal status rail: 20 pt above an 8 pt bottom inset
- Claude footer crop: one terminal row, replaced by the Fine status rail
- Model and account overlays fit the workspace up to 456 pt wide, with 16 pt outer insets
- The home model picker grows with its rows to 376 pt high, then scrolls the list

The app owns one fixed-height shell. Sidebar lists own their vertical scroll;
the terminal owns the remaining workspace. The white workspace remains
edge-to-edge, while terminal glyphs sit inside a quiet reading inset.

## 5. Reusable primitives and states

### `FineSplitShell`

The 248 pt sidebar meets the workspace directly. The inset line leaves the
10 pt resize target and the width of the terminal untouched.

States: home, live terminal, terminal error.

### `GlassSidebar`

Glass reflects the workspace beneath the transparent titlebar. Its trailing
edge uses white at 18% in dark mode and black at 16% in light mode. If the
custom blur filters are unavailable, AppKit provides the sidebar material.
It contains the new-conversation action, open sessions, and
recent transcripts. Harness marks use 12 pt glyphs inside 15 pt slots.

States: normal, hover, selected, drop target.
Open conversations support local drag ordering with a subtle target outline;
reordering saves once at drop and preserves selection and the existing PTY.
VoiceOver provides move-up and move-down actions. Long names stay on one line.

### `SidebarRow`

Unboxed at rest. Hover uses `hoverFill`; selected uses `selectedFill` plus the
single-pixel `selectedRim`. Close controls appear only on hover or selection.

### `WorkspaceComposer`

The composer fits a single row of controls whenever their ideal widths allow.
On narrower surfaces the harness and account stay together above the model
and send controls. The keyboard hint yields space first. At the smallest
window width with a 460 pt sidebar, both Find and Send still fit.

The message and search drafts belong to the window and live only in memory.
Opening a conversation releases the home view. A late search result cannot
navigate the user away from a newer selection. Returning to Home reuses the
window's model catalog for up to three minutes. Manual refresh is immediate.

### `CompactControl`

Model and harness controls share a 32 pt height and 9 pt corner radius.
Switching the harness resets the model to its terminal default.

### `ModelPickerPanel`

Home and session controls share the same choice rows, model search and
thinking-depth control. A check indicates the saved choice. Arrow keys
move focus, Return chooses that row and Escape dismisses the overlay.
The session form applies changes only on explicit restart.

Connected models are grouped in a provider menu. Search spans all providers
and appears for multiple providers or more than eight models. Retired free
aliases remain valid in saved conversations. Their former composer preferences
resolve to the terminal default. Unavailable accounts require a new choice.

`FineOverlay` keeps presentation inside the window. Native popovers used
to reorder windows during AppKit layout and could crash ViewBridge.
Reduce Transparency and Increase Contrast use an opaque surface. Reduce
Motion keeps only the fade.

### `WhiteTerminal`

Edge-to-edge xterm surface (white / neutral #1e1e1e). The 16 ANSI slots are
painted by role, not by name, because Claude's `*-ansi` themes emit 97 for
emphasis, 37 for secondary text, 94 for inline code and links, 91 for its
accent, and 31/33/34/36 for syntax: so light mode maps 97 to near-black and 37
to gray. Accents are a few calm glamour-like hues (claude-mods' glamour-dark was
the reference; nothing is injected into the agent). One palette serves every
harness, with a 4.5:1 minimum contrast so Codex's truecolor (dark-tuned)
highlighting stays legible in light mode. ANSI 100 remains the submitted-prompt
surface. Sessions drop an inherited NO_COLOR. `TerminalColorCaptureTests`
(FINE_CAPTURE=1) renders real captured Claude/Codex screens in both themes.
The glyph grid uses the terminal content inset so prompts do not touch the
window edge. Fine clips Claude Code's final built-in hint row and replaces it
with a compact status rail showing the session's actual provider/model and
effort; this avoids adding a second status row. OpenCode sessions crop nothing:
that TUI draws its own input and status rows at the bottom. The status rail is interactive:
hover adds only a subtle neutral fill, and click opens a compact native model
and effort picker. Applying a selection resumes the same transcript with the
new configuration rather than creating an unrelated conversation.

States: loading/blank, interactive, resumed, error.

## 6. Motion and interaction

- Session selection: immediate; terminal views are never animated through reparenting
- Hover: opacity/fill only, 120–160 ms equivalent
- Buttons: no scale, bounce, shimmer, or perpetual animation
- Home panorama: a fixed 160 × 72 character grid. Values change at 8 fps as the
  mountain scene travels through the cells, with a seamless 180-second loop
- Cache the tiny glyph atlas and update only changed character cells. Keep one
  960 × 720 RGBA frame buffer (2.6 MiB) plus the current display image; no video
  decoder, browser engine, translating layer, or per-frame SwiftUI state
- Pause the panorama when its window is occluded/minimized, in Low Power Mode,
  or with Reduce Motion; Reduce Transparency removes the decorative layer
- Reduced-motion users receive the same layout with no essential motion loss
- Every icon button keeps a tooltip and a minimum 24 pt target

## 7. Accessibility constraints

- Text and terminal content target WCAG AA contrast on white
- Selection is communicated by fill and weight, not color alone
- Open rows have a small running-state dot and no harness mark or leading bubble.
  Recent rows retain their trailing harness mark. Open rows receive native mouse
  events across their full 37 pt height, including padding, for selection and drag.
  A single selection block slides between rows with WorkspaceManager's 0.3 s
  critically damped spring. The work area crossfades over 150 ms. Reduce Motion
  disables both. Drag targets mark the boundary above/below a row, and dropping
  inserts there without exchanging the two sessions.
- Keyboard shortcuts and native menu behavior remain unchanged
- Focusable controls use native focus handling
- Korean labels must not truncate before the close/status affordances

## 8. Accepted debt and replacement triggers

- The sidebar material uses the system compositor rather than a custom
  refraction shader. Replace only if macOS changes native material rendering or
  the sidebar becomes unreadable over common wallpapers.
- The terminal is libghostty (shared with sm through `../GhosttyTerminal`), not an
  xterm web view. The web view cost one WebKit process per tab (about 650 MB for
  seven tabs, 2026-10-31). The package is public (github.com/oesoll/GhosttyTerminal) and its
  release carries the prebuilt engine, so a clone builds without Zig; a sibling
  `../GhosttyTerminal` checkout takes over when present.
- Sessions run through an interactive login shell (`zsh -ilc`) so that a
  Finder-launched Fine sees the same `~/.zshrc` environment as a terminal:
  provider keys, `~/.opencode/bin` ahead of Homebrew, and the same `ccv`. The
  shell `exec`s the agent, so nothing interactive lingers. Replace with a
  captured environment snapshot only if shell startup ever becomes visible.


## New-conversation home (September 2026)

Light and dark mode each remember their own background: all 15 ascii.rest landscapes,
a small Aurora window, the user's photo, or a plain surface. Light defaults
to the forest; dark keeps the existing photo (including the user's Overdose
artwork). Images stay outside the repository.

Panoramas sit at the top of the workspace and fade into the theme's base colour
using the same mask and lower gradient as the original dark album composition.
ASCII panoramas take min(62% of width, 90% of height) with proportional cover
scaling; the artwork mask holds full strength to 60% and the page fade starts at
70% of the window, so the scene reads behind the glass composer. Home text picks
white/black from the median luminance under it (the gap color of a dot field)
and carries a soft wide halo instead of a hard outline. The bottom-right glass
chip names the current background and credits ascii.rest.

Only a visible animated home scene needs a WebKit player. A picker pauses
playback. Low Power Mode, Reduce Motion and terminal backgrounds use bundled
still images. Reduce Transparency removes decorative scenes. The terminal
uses libghostty with a dark backing over artwork.

The sidebar collapses (toggle beside the appearance toggle, ⌃⌘S). It is one view
moved by offset: collapsed it slides off the leading edge; a 6pt hot zone on the
left edge brings it over the workspace (same veil, light shadow, and the
terminal and its black glass are cleared beneath it); pinning from there only
moves the workspace. Clicking empty home background enters a viewing mode: the
greeting, composer, chip and sidebar fade away and the scene stays; any click
or key brings them back (the key is consumed) and refocuses the composer. The white/blue radial
glow behind the composer is removed; only the artwork mask and lower fade remain. The small Aurora option preserves a complete
2:1 scene between the greeting and composer, in either theme. The original
200 × 100 grids, palettes and 15 fps motion are unchanged. Reduce Transparency
removes decorative artwork. The input remains a light surface in light mode.

The bottom-right background button and View → Home Background open an in-window
picker with independent light/dark choices. Command–Left/Right on the home cycles
available backgrounds on key release; holding either chord for 0.5 seconds opens
the picker without changing the current background. Repeat events are consumed,
and losing window focus cancels the pending press. Plain arrow keys and terminal
line-navigation chords remain untouched. Command–Up/Down select the previous/next
conversation using the same shared navigation path as the existing CLI.

The unmodified TypeScript scene and canvas renderer are vendored under
`Sources/Fine/Scenes/ascii-rest/` with the MIT license and pinned commit/hashes.
A small lifecycle adapter is bundled with `bun build Sources/Fine/Scenes/scene.ts
--target browser --format iife --outfile Sources/Fine/Scenes/scene.js`. Normal
Swift builds use the checked-in JavaScript and need no JavaScript toolchain or
network access. A nonpersistent WKWebView loads only local files, with a CSP
blocking network requests. Native visibility, Reduce Motion and Low Power Mode
pause playback; resuming continues from the same scene time. The artwork never
accepts pointer input. A single live WebView survives selection changes. The next
scene renders before a 220 ms ease-out crossfade releases the previous pixels.
Interrupting a fade starts from the composited presentation, not an old target;
only two canvas layers exist, and only the current scene animates. Scene clocks
survive switching away and back. Reduced Motion switches without the fade.

Picker tiles use bundled static PNGs generated from the original canvas with
`swift scripts/generate-scene-previews.swift Sources/Fine/Scenes`. No live WebViews
are created by the picker. Arrow keys follow its three-column grid, Return closes
it, Escape dismisses, and focus returns to the composer. Changing the picker mode
also changes the visible app mode, so preview and saved choice stay consistent.

Headline, note and caption choose the stronger black/white contrast against their
actual screen region: image crop, artwork mask, theme scrim, and lower fade are
included. Scene first frames provide stable lighting estimates; photos use their
actual pixels. A small text shadow separates glyphs from the halftone pattern
without restoring the removed white/blue bloom.

The headline and supporting sentence are centered above the composer. The
composer remains bounded at 720 pt, with 22 pt text insets and a visible focus
rim. Model controls use a 32 pt height.
Harness selection moves onto its own row when the controls' ideal widths no
longer fit. Session context sits below the composer, outside the control row.
Short windows scroll the composition vertically; long prompts scroll within
the native multiline field after eight lines. Existing selection persistence,
model discovery, submission, terminal sessions, and sidebar styling are retained.

Reduce Transparency removes the decorative ASCII layers and makes the composer
opaque. Decorative drawing ignores hits and is hidden from accessibility.
The model picker retains its existing in-window overlay to avoid the AppKit
popover crash path. HomePresentationTests render minimum, normal, and wide
workspace sizes plus a long-input state to
`.build/home-design-review/` for visual inspection.


## Home direction (October 27, 2026)

Reference: the "kurage" ASCII home. Every ASCII scene is dots on black, so a
workspace with a panorama behind it is night-based in both themes: the page
base, fade, scrim and composer are dark even when the app is light. The light
theme's ivory fade under a night scene had split the screen in two and turned
the conversation tab's black glass muddy at the bottom. Paper remains for plain
and small-window backgrounds.

Home text keeps the theme's ink. It no longer flips black/white from sampled
luminance, which split one sentence into differently lit words. Legibility comes
from a faint, wide ellipse of the page base colour blurred 30 pt behind each text
block — just enough to quiet the dots, never a visible plate.

Below the composer, outlined pills offer `/찾기` and up to three recent
conversations that are not already open (click resumes). Controls are outlined
pills (9 pt radius, 32 pt high), the find action is a ghost icon, the right
edge shows `↩ 보내기 · ⌥↩ 줄바꿈` and an outlined ↗ send square that fills
with ink once there is text. A static hairline grid (28 pt, 3.5% white) sits over
night scenes, masked by the same fade.

Sidebar status dots speak only when something differs: breathing cyan while
working, amber when the agent waits on you, red on error, a hollow ring when the
process stopped. A running, quiet tab shows no dot.

Recent times are the last exchanged message, not the file modification time:
resuming a Claude transcript appends bookkeeping records, and Codex bumps
`updated_at` on resume, so restarting Fine had stamped every open conversation
"just now". Claude uses the last user/assistant `timestamp`; Codex uses `recency_at`.

## Mixed-harness recent conversations

Recent rows share one chronological list across Claude, Codex, and OpenCode.
The text begins at the row inset; a relative timestamp and a 15 pt monochrome
vector logo sit at the right edge. Each logo occupies a fixed 18 pt slot, so
long titles truncate before the metadata. The native button exposes both title
and harness to accessibility and shows them in its tooltip. Template assets
follow the interface ink; no brand colors or raster images are used.

## 9. Resource budget and demand loading

- Recent conversations initially publish 30 rows. The lazy list requests the next
  30 at its end; one extra record determines whether another page exists.
- Claude transcript bodies are read only for the requested window of titles and
  explicitly open older sessions. Unchanged files read zero body bytes; append
  updates read only new bytes in 64 KiB chunks. Cache only short titles, file
  identity/offsets, and an unfinished line capped at 256 KiB. Oversized tool
  records are skipped and large completed-line buffers are released.
- Transcript discovery still enumerates filename/mtime metadata for sorting.
  The first read of a requested transcript scans the file to preserve its latest
  summary. If first-page I/O becomes material, replace this with a persistent
  title index; do not silently drop older summary records.
- Native Codex/OpenCode queries use read-only SQLite cursors and stop after the
  requested number of valid titles, including past placeholder/empty titles.
- Coalesce overlapping recent scans. Stop the scan timer when no window shows
  recents and no open session needs a title. Skip periodic scans while all
  Fine windows are hidden.
- Reuse the current harness's model catalog for three minutes when returning
  home. An explicit refresh bypasses that interval.
- Once a local sm conversation is identified, stop its metadata timer while
  the tab is hidden. Recheck when the tab returns. Initial discovery stays
  active so Fine can save the conversation ID for restoration.
- libghostty renders terminal content with Metal. A hidden sm tab can detach
  its live surface after ten minutes and keep the last scene for reattachment.
  The CLI owns transcript loading.
- Use a still image behind the terminal, in Low Power Mode and with Reduce
  Motion. Pause the home scene while a picker covers it.

## Model selection polish

Selection and keyboard focus remain independent in both pickers. Only the
selected row has a check. Missing account and search failure states use
actionable text. The composer keeps its transparent surface.

Codex runtime resume identity follows the unique writable rollout in the PTY process
group (including npm's native child). Read-only history and overlapping writers
never replace the saved identity. This also updates the next relaunch after
`/resume` or a fork. The existing metadata timer performs this bounded local
lookup; if its cost becomes material, replace lsof with native process-FD queries.

## Liquid Glass sidebar (November 2026, macOS 26+)

The sidebar is a mirror of the main area, as in Music on macOS 27 (SEOL 11/12: "the
side panel is the main area's mirror"). The whole main area — the home scene or the
conversation tab's terminal on its black glass — lives in one hosting view with
`backgroundExtensionEffect`; the system draws a horizontally flipped, blurred copy
of whatever is there under the sidebar, live, from the render server. Nothing else
sits under the sidebar: the home scene and its grid stay in the main area.

The sidebar is built in three steps, as SEOL laid out on 11/12: the mirror, then a
blur, then a flat dark layer. The blur reuses the effect's own variable-blur layer
but redraws its strength map as a gentle straight ramp — strongest at the window's
left edge (`liquidSidebarBlur`, 20 pt) and sharpening toward the seam, where it is
`liquidSidebarSharpEdge` (0.3) of that — instead of the system's ramp, which turned
sharp only in the last few points and left a crisp band by the seam. Nothing is laid over the mirror. Gray and black layers (tried 11/12) lifted the
reflection's blacks and made the sidebar read as a panel with its own color (SEOL:
"the side tab itself has a color and draws the reflection on it — that is what is
unnatural"). Instead the sidebar holds its own backdrop layer (MirrorBlurTuner) that
takes the mirror beneath it and applies a variable blur, then saturation, then a
brightness multiply (slightly cool) — black stays black, only light is lowered. The
blur is strongest at the window's left edge and falls in a straight line to zero at
the seam, so the mirror continues the main area's detail there and melts into light
to the left. Over that sits the sidebar's base gray (Music's #252A2E,
`liquidSidebarBase` scales it) with a lighten blend — the brighter of the two wins.
Where something reflects, the sidebar shows the reflection, not its own color; where
nothing does, it returns to its gray (SEOL's reading of Music, 11/12; Music measures
gray (35,38,41) in its dark areas and its bulbs at about half brightness). The gray
seen across the panel is the blur and the base, not a layer laid over the mirror.
On the real app SEOL preferred it without the base (11/12, "it was just right before
this install"), so `liquidSidebarBase` defaults to 0 — max with black, i.e. no base;
raise it to bring the gray back. Values differ by what the main area shows (SEOL 11/12: more reflection
on the home, less over a terminal): home — blur 20, saturation 1.4, brightness ×0.75;
terminal — blur 16, saturation 1.1, brightness ×0.45. Keys `liquidSidebar…` and
`liquidSidebarHome…`, all live.

Do not rewrite the system mirror's own blur layer: SwiftUI resets it on updates and a
timer that re-applied our values made it flash sharp, then fog (11/12). The variable
blur reads its map's alpha; an alpha-only gray CGImage is never created (nil), which
silently dropped the whole adjustment for a while — the map is RGBA.

Why the minimum is macOS 26: with a lower deployment target the effect's portals
get no flip or offset and sit on top of the main area as a stale copy (reproduced
11/12 with a lab app at 14 vs 26). Apply the effect to the main area as one view,
not to the terminal or the web view alone: Fine's terminal is one NSView claimed
by whichever container is in the window, and a web view alone mirrors upside down.
