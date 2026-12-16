# Contributing to Windowstead

Windowstead is a tiny Godot 4 desktop-overlay colony sim. Contributions are welcome — this is a small, focused project and easy to jump into.

## Prerequisites

- **Godot 4** (editor or command-line). The `just` targets use the version pinned in `godot-toolchain.json` and look for the matching binary in `.tools/`. Any Godot install works: set `GODOT_BIN=/path/to/godot`.
- A text editor or IDE with GDScript support.
- Git (for PRs).

## Running locally

```bash
# Run the game
mise exec -- just --justfile .justfile run

# Headless smoke test (automated)
mise exec -- just --justfile .justfile test
```

The `just` targets run a Godot binary from `.tools/`. Unzip the Linux build listed in `godot-toolchain.json` into `.tools/` before the first run. If a target does not find the binary, set `GODOT_BIN` to its path.

## Project structure

```
project.godot          # Godot project root
scenes/main.tscn       # Main UI scene (world strip, HUD, popup menu panels)
scripts/               # GDScript modules — see the table below
theme/theme.tres       # Theme resources
tests/                 # Headless test suites (test_runner.gd is the main entry)
docs/                  # Design, positioning, and workflow documents
export_presets.cfg     # Linux/Windows/macOS/Web export presets
```

The game is modular: one scene, a UI facade, and a scene-free simulation core. `main.gd` drives the tick loop, rendering, worker motion, and UI wiring. `colony_sim.gd` owns the colony state dictionary and all worker/task/economy logic, and runs without any UI nodes. The remaining modules hold pure, testable logic. `dock_theme.gd` is the exception: it applies theme overrides to controls it resolves under the dock root node it is given, while holding no scene references of its own. `game_state.gd` handles persistence (desktop `user://` or web `localStorage`) and is the project's only autoload.

| Script | Role |
|--------|------|
| `scripts/main.gd` | UI facade: tick loop, rendering, worker motion, UI wiring; delegates simulation to `ColonySim` |
| `scripts/colony_sim.gd` | Scene-free colony simulation: game-state dictionary, worker/task/economy logic |
| `scripts/game_state.gd` | Save/load autoload singleton (desktop `user://` + web `localStorage`) |
| `scripts/constants.gd` | Centralised immutable game constants (worker names, tick rate, build costs, thresholds) |
| `scripts/layout_math.gd` | Pure layout math for dock and tile geometry; grid dimensions per orientation |
| `scripts/dock_theme.gd` | Dock theme and style construction for the dock control tree |
| `scripts/tile_render.gd` | Pure tile appearance helpers: per-tile styleboxes and accent colors |
| `scripts/worker_renderer.gd` | Pure worker sprite rendering: pixel-art texture generation and crowd offsets |
| `scripts/worker_cap_logic.gd` | Worker capacity and recruit-eligibility logic, free of scene dependencies |
| `scripts/colony_stance.gd` | Colony stance data model — nudges task selection without micromanagement |
| `scripts/rotating_goal.gd` | Rotating colony goal data model — resource targets, build targets, completion rewards |
| `scripts/goal_progression.gd` | Goal progression controller — per-tick progress, completion, and rotation |
| `scripts/goal_reward.gd` | Goal reward system — applies small temporary bonuses on goal completion |
| `scripts/milestone_manager.gd` | Fixed early-game milestone goals (sits above rotating micro-goals) |

## Dev workflow

1. **Branch from `main`.** Use descriptive names: `fix/issue-NN-short`, `feat/short-description`.
2. **Make one focused change.** Windowstead is small, but scope discipline keeps PRs reviewable.
3. **Smoke test before pushing.** Run the headless test at minimum. If you touch rendering or UI, launch the editor and verify the game runs.
4. **Open a PR.** Link the issue number in the PR body.

## Testing

The smoke test runs the game headless and exercises the save/load cycle:

```bash
mise exec -- just --justfile .justfile test
```

Run every suite in `tests/` with `mise exec -- just --justfile .justfile validate`. CI runs the same matrix.

If your change touches persistence, add a corresponding test to `tests/test_runner.gd`.

## PR process

- PRs target `main`.
- Link the related issue in the PR description.
- Keep descriptions concise: what changed and why.
- No merge conflicts expected on `main` — pull before pushing.

## Code style

- GDScript idioms: `const`, `var`, `func`, `@onready` for node references.
- Use `String()` casts when concatenating with `+` or `%` formatting.
- Put new logic in the narrowest module that fits, and keep pure-logic modules free of scene references so they stay headless-testable.

## What to work on

Check the [issues](https://github.com/misospace/windowstead/issues) for open work. Small fixes are great starting points. If you want to propose something new, open an issue first.
