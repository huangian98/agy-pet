# Gemini Antigravity Desktop Pet (`agy-pet`)

A transparent, always-on-top macOS desktop pet powered by the **Gemini** spritesheet and audio assets from [`hunmer/aboutme-pets`](https://github.com/hunmer/aboutme-pets), wired to **Antigravity** lifecycle hooks (`hooks.json`).

## Features

- **Transparent Always-on-Top Overlay:** Native macOS Swift (`AppKit` + `WKWebView` + `Network`) floating window with alpha-transparent WebP spritesheets and optional M4A sound effects (toggleable via **Mute Audio**).
- **Tight Click-Through Hitbox:** Dynamically toggles `ignoresMouseEvents` so clicks pass through transparent margins around the character.
- **Drag & Bounce Physics:** Drag and toss the pet anywhere on screen with 60fps gravity, wall/ceiling/floor bounces, and sliding friction.
- **Interactive & Autonomous:**
  - **Double-click** the pet to open/focus **Antigravity** (`/Applications/Antigravity.app`)
  - **Single-click** for reactions & speech bubbles
  - **Hover/rub over head** for head-petting animations and floating heart particles
  - **Right-click** (or use the menu bar icon) to **Feed Tokens / Random Snack**, play any of **100 categorized animations**, resize, toggle **Autonomous Wandering** (walking & running), **Mute Audio**, **Drop to Floor**, or **Quit**
- **Antigravity Lifecycle Reactions:**
  - `SessionStart` → Curtsy greeting
  - `PreInvocation` → Thinking bubble animation
  - `PostToolUse` → Reacts by tool type (`Write Code`, `Busy Clicking`, `Sorting & Archiving`, `Eat Tokens`, etc.)
  - `Stop` → Celebrates on completion, or reacts to errors/cancellations

## Build & Run

```bash
./build.sh
./run.sh
```

## Auto-Start with Antigravity (macOS LaunchAgent)

Install the event-driven `AgyPetWatcher` LaunchAgent so `AgyPet` automatically starts when `Antigravity.app` launches and closes when it quits:

```bash
./install-launchagent.sh
```

To uninstall:

```bash
./uninstall-launchagent.sh
```

## Enable the Antigravity Plugin Globally

Symlink or copy `plugin/` into your global Antigravity plugins directory so the pet reacts across all workspaces:

```bash
mkdir -p ~/.gemini/config/plugins
ln -s "$(pwd)/plugin" ~/.gemini/config/plugins/agy-pet
```

## Asset Attribution

Gemini pet spritesheets and audio in `assets/gemini/` are from [`hunmer/aboutme-pets`](https://github.com/hunmer/aboutme-pets) (non-commercial; attribution required).
