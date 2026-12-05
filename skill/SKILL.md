---
name: claude-overlay
description: >
  See windows of apps on the user's Mac and point at things on their
  screen with arrows, boxes and labels, through a Hammerspoon overlay.
  Use when the user asks about something on screen in a desktop app
  (REAPER and its plugins today; any complicated app once it's added),
  says "show me", "point to it", "where is", "which button", mentions
  the overlay or F12 snapshots, or when an answer about an app's UI
  would be clearer drawn on their screen than described in text.
---

# Claude overlay (Hammerspoon)

A draw-only annotation layer for any app on the user's Mac. The user
takes snapshots of allowed apps' windows; Claude reads them and drops
JSON drawing commands into an inbox folder. Hammerspoon validates the
JSON and draws. Nothing in a command is ever executed.

- Repo (source, README): `~/repos/claude-overlay/`
- Running copy: `~/.hammerspoon/claude-overlay.lua`, loaded by
  `~/.hammerspoon/init.lua`

## Security rules (do not work around these)

- **Never write to `~/.hammerspoon/`.** The user installs reviewed
  copies themselves; Claude is denied there on purpose (permission
  deny rules and sandbox `denyWrite`). Don't retry a denied write with
  the sandbox off, another tool, or computer use.
- **Changes to the overlay go in the repo only.** Edit
  `~/repos/claude-overlay/overlay.lua`, then give the user the steps
  to review and install it:
  `git -C ~/repos/claude-overlay diff`, then
  `cp ~/repos/claude-overlay/overlay.lua ~/.hammerspoon/claude-overlay.lua`,
  then Hammerspoon menu → Reload Config.
- **Claude can't take snapshots.** Only the user's F12 does. Ask for
  one; don't try to capture the screen another way.
- **The user decides which apps can be captured.** Add an app only
  when the user asks for that app. Never widen capture to all apps.
  Warn before adding apps that show sensitive content (browsers, mail,
  chat, password managers, banking).

## Which apps it covers

Capture is limited to an allowlist in the overlay script. To see the
current list, read the **installed** copy (that's what's running):
`~/.hammerspoon/claude-overlay.lua`. Look for:

- `APPS`: exact owner names, e.g. `{ REAPER = true, Playtime = true,
  Helgobox = true }`
- `allowedOwner()`: extra substring matches (today `playtime` and
  `helgobox`, case-insensitive)

Matching is by the process that owns the window (`kCGWindowOwnerName`,
the name Activity Monitor shows), not the window title. Plugin windows
running inside a host app belong to that app. Plugins bridged into a
separate process belong to the helper process, so they may be missed.

If the repo and installed copies differ, the installed one is what's
running; `cmp` them to check.

### When the user's app isn't covered

Drawing works anywhere on screen; only *seeing* is limited. If the
app isn't on the list:

1. **Offer to add it.** Ask the user to confirm the app, and if unsure
   of its exact process name, ask them to check Activity Monitor (a
   sandboxed shell can't list other processes).
2. **Edit the repo copy**: add the name to `APPS` (exact match) or, for
   apps with changing helper names, to the substring check in
   `allowedOwner()`. Update the README's "Only windows owned by…"
   wording and the F12 description if they name apps. Commit on a
   branch in `~/repos/claude-overlay` only if the user asks.
3. **Give the install steps** above. The change does nothing until
   the user copies it and reloads.
4. **Meanwhile**, a screenshot the user pastes into chat lets Claude
   see the UI but not where the window sits on screen, so drawings
   can't be placed accurately from it. Explain in text instead, or
   draw with screen coordinates only if the user gives the window's
   position.

## The user's hotkeys

| Key | Does |
|-----|------|
| F12 | Snapshot the allowed apps' windows (also turns the overlay on) |
| F11 | Overlay on/off. Off clears drawings and deletes snapshots |
| F10 | Clear drawings; overlay stays on |

On a Mac keyboard these may need `fn`. The overlay starts OFF after a
Hammerspoon reload.

## Workflow

1. **Ask the user to press F12** (they may already have). A
   "● Claude overlay" pill shows while it's on.
2. **Read the manifest:**
   `~/repos/claude-overlay/run/snapshots/latest.json`. Each window has
   an `id` (`w1`, `w2`, …), `app`, `title`, `file` and `frame`
   (`x, y, w, h` in screen points), plus a top-level `scale`. If the
   window the user means isn't there, its app isn't on the allowlist
   (see above) or the window was hidden or minimized.
3. **Look at the images** with the Read tool:
   `~/repos/claude-overlay/run/snapshots/<file>`. Pick the window by
   its app and title.
4. **Work out coordinates** relative to that window's top-left, in
   screen points. **Don't trust `scale`:** older overlay versions
   saved Retina PNGs at 2× the frame size even when `scale` was 1.
   Get the real factor from the image: `sips -g pixelWidth <png>`, then
   points = pixels × `frame.w` ÷ pixelWidth. If the Read tool showed
   the image downscaled ("displayed at …, multiply by N"), convert
   to original pixels first. Include the title bar: y=0 is the top of
   the window frame.
5. **Draw** with the helper (one JSON object or an array):

   ```bash
   ~/repos/claude-overlay/bin/overlay '{"cmd":"arrow","win":"w1","from":[400,300],"to":[120,80],"text":"Click +"}'
   ```

   The sandbox must allow writes to `~/repos/claude-overlay/run/inbox`
   (`sandbox.filesystem.allowWrite` in `~/.claude/settings.json`). If
   `mktemp` fails with "Operation not permitted", that entry is
   missing: tell the user. Don't run the helper with the sandbox off.

6. **Check the result** in `~/repos/claude-overlay/run/status.json`:
   `applied` count and `errors`. "ignored, overlay is OFF" means ask
   the user to press F11 or F12. "unknown window" or "no longer on
   screen" means ask for a new F12 snapshot. If the inbox file is
   still there and `status.json` didn't change, Hammerspoon isn't
   running the overlay: ask the user to launch it or Reload Config.

Snapshots are deleted after 10 minutes, on the next snapshot, and when
the overlay turns off. If `latest.json` is missing, ask for F12 again.

## Commands

Common fields: `win` (window id from the manifest; omit for global
screen points), `color` (`red` default, `yellow`, `green`, `blue`),
`ttl` (seconds shown, default 20, max 300), `text` (max 200 chars,
wrapped at ~40 chars).

| cmd | Required fields | Notes |
|-----|-----------------|-------|
| `arrow` | `from:[x,y]`, `to:[x,y]` | Head at `to`; `text` label sits at `from` |
| `box` | `at:[x,y]` (top-left), `size:[w,h]` | Label below the box |
| `circle` | `at:[x,y]` (center), `radius` | Label below |
| `label` | `at:[x,y]` (top-left), `text` | Text only |
| `clear` | — | Removes all drawings |

Limits: 30 annotations on screen (oldest dropped), 50 commands per
call, 64 KB per file.

```json
[
  {"cmd":"clear"},
  {"cmd":"box","win":"w1","at":[1100,515],"size":[100,40],"color":"yellow","text":"Edit the mapping"},
  {"cmd":"arrow","win":"w1","from":[700,800],"to":[810,560],"text":"Target track"}
]
```

## Changing the overlay itself

Beyond the app list, the user may want other changes (new hotkeys,
colors, longer TTLs, new shapes). Same rule: edit the repo copy, keep
it draw-only (commands stay validated data; no `hs.ipc`, no executing
anything from the inbox, no Claude-triggered capture), and hand the
install to the user. Point out any change that loosens a security
property in the README's "Security model" section.

## Tips

- Start a new explanation with `clear` so old drawings don't confuse.
- Use a longer `ttl` (60–120) for multi-step instructions the user
  will follow at their own pace; number steps with `label`s.
- Arrows read best from empty space toward the target; put `from` in
  a blank area so the label doesn't cover controls.
- Drawings follow a `win` if the window has moved since the snapshot,
  but not if its contents scrolled, changed or the window resized.
  Ask for a new F12 then.
