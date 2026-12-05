# claude-overlay

A draw-only annotation layer, so Claude can point at things on screen
(arrows, boxes, labels) while you work in REAPER, Fusion, Ableton
Live and the other apps on the allowlist.

![Claude's annotations drawn over a ReaLearn mapping dialog in REAPER:
colored boxes around the source, target, knob range and takeover
settings, each with a short note](docs/annotated-mapping.webp)

*A ReaLearn mapping dialog in REAPER, annotated by Claude. You press
F12 to snapshot the window, ask a question, and Claude draws its
answer on top of the app itself. The drawings fade out after a set
time.*

## Security model

- **Draw only.** Commands are JSON data in `run/inbox/`, validated
  against a fixed list (`arrow`, `box`, `circle`, `label`, `clear`).
  Nothing is evaluated or executed. `hs.ipc` is not used.
- **You trigger every snapshot.** Only the F12 hotkey captures, and
  only windows owned by the apps in `APPS` in `overlay.lua` (REAPER,
  Playtime, Helgobox, Fusion, Claude, Ableton Live). There is no
  command for it.
- **Visible.** A "● Claude overlay" pill shows while it's on, and every
  snapshot flashes a 📷 alert.
- **Kill switch.** F11 toggles it. It starts OFF. Turning it off
  clears drawings and deletes snapshots.
- **Short-lived files.** Snapshots are deleted after 10 minutes, on the
  next snapshot, on OFF, and on reload.
- **Permissions.** Hammerspoon needs Screen Recording only. It does not
  need Accessibility; decline that prompt.

## Install

Hammerspoon runs a reviewed *copy* of `overlay.lua` from
`~/.hammerspoon/`, which Claude is blocked from writing to (see
[Claude Code setup](#claude-code-setup)). Edits in this repo do
nothing until you review and copy them.

1. **Clone to `~/repos/claude-overlay`.** The path is fixed: the
   overlay reads commands from and writes snapshots to
   `~/repos/claude-overlay/run/` (`ROOT` near the top of
   `overlay.lua`). To clone elsewhere, change `ROOT` before copying
   the script, and use your path wherever this README says
   `~/repos/claude-overlay`.

   ```
   git clone https://github.com/memestreak/claude-overlay ~/repos/claude-overlay
   ```

2. `brew install --cask hammerspoon` and launch it. Leave "Launch at
   login" off if you want it running only during sessions.
3. Copy the script and create the config:

   ```
   cp ~/repos/claude-overlay/overlay.lua ~/.hammerspoon/claude-overlay.lua
   ```

   `~/.hammerspoon/init.lua`, containing only:

   ```lua
   claudeOverlay = dofile(os.getenv("HOME") .. "/.hammerspoon/claude-overlay.lua").start()
   ```

4. Hammerspoon menu → Reload Config. Grant Screen Recording when asked
   (System Settings → Privacy & Security → Screen & System Audio
   Recording), then reload again.
5. Set up Claude Code as described next.

To update: `git -C ~/repos/claude-overlay diff`, review, re-run the
`cp`, reload config.

To capture another app, add its process name (as Activity Monitor
shows it) to `APPS` in `overlay.lua`, then update as above.

## Claude Code setup

Two pieces: settings that enforce the security model, and a skill
that teaches Claude how to use the overlay.

### Settings

Merge these into `~/.claude/settings.json`. They assume Claude Code's
Bash sandbox is on (`"sandbox": {"enabled": true}`).

```json
{
  "permissions": {
    "deny": [
      "Edit(~/.hammerspoon/**)",
      "Write(~/.hammerspoon/**)"
    ]
  },
  "sandbox": {
    "filesystem": {
      "allowWrite": ["~/repos/claude-overlay/run/inbox"],
      "denyWrite": ["~/.hammerspoon"]
    }
  }
}
```

| Setting | What it does |
|---------|--------------|
| `permissions.deny` | Blocks Claude's file-editing tools from `~/.hammerspoon/`, in every permission mode |
| `sandbox.filesystem.denyWrite` | Blocks shell commands (any program they run) from writing there, enforced by macOS |
| `sandbox.filesystem.allowWrite` | Lets `bin/overlay` drop commands in the inbox. Without it, Claude can't draw |

Together they keep the running script out of Claude's reach: changes
only take effect when you copy them in yourself. Without them, the
"reviewed copy" step protects nothing.

One gap remains: Claude can ask to run a command outside the sandbox,
and if you approve it, `denyWrite` doesn't apply. To remove that
option entirely, also set `"allowUnsandboxedCommands": false` under
`sandbox`. The catch is that commands that really need to run outside
the sandbox will fail instead of asking.

Setting names change between Claude Code versions; check them against
the current Claude Code settings docs.

### Skill

[`skill/SKILL.md`](skill/SKILL.md) teaches Claude the workflow: ask
for an F12 snapshot, read `latest.json` and the images, convert image
pixels to points, draw with `bin/overlay`, check `run/status.json`,
and follow the security rules above. Install it as a personal skill:

```
mkdir -p ~/.claude/skills/claude-overlay
cp ~/repos/claude-overlay/skill/SKILL.md ~/.claude/skills/claude-overlay/
```

New Claude Code sessions load it when you ask about something on
screen, or when you mention the overlay.

## Use

| Keys  | Action                                   |
|-------|------------------------------------------|
| F10   | Clear annotations (overlay stays on)     |
| F11   | Overlay on/off                           |
| F12   | Snapshot the allowed apps' windows for Claude (turns the overlay on if off) |

On a Mac keyboard, F10–F12 may need `fn` unless "Use F1, F2, etc. keys
as standard function keys" is on (System Settings → Keyboard). If F11
still shows the desktop, turn off that shortcut under Keyboard
Shortcuts → Mission Control.

Snapshots land in `run/snapshots/` with `latest.json` describing each
window (`w1`, `w2`, …), its title and its frame in screen points.

Draw with `bin/overlay '<json>'`. Coordinates are screen points; with
`"win": "w1"` they are points relative to that window's top-left, and
follow the window if it moves. Optional fields: `text`, `color`
(red/yellow/green/blue), `ttl` (seconds, default 20, max 300).

```json
{"cmd":"arrow","win":"w1","from":[400,300],"to":[120,80],"text":"Click +"}
{"cmd":"box","win":"w1","at":[100,60],"size":[40,40],"color":"yellow"}
{"cmd":"circle","win":"w1","at":[120,80],"radius":30}
{"cmd":"label","win":"w1","at":[20,20],"text":"Step 1"}
{"cmd":"clear"}
```

Results and errors from the last batch are in `run/status.json`.

## Uninstall

Remove the line from `~/.hammerspoon/init.lua` (or Hammerspoon itself)
and revoke Screen Recording in System Settings.
