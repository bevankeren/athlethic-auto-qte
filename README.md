# Auto-QTE — [UPD] Realistic Athletics

Client-side auto-timing for every timed event in **\[UPD\] Realistic Athletics** (Roblox, place `127100844198974`):

| Event | Key | Status |
|---|---|---|
| 100 m | `100` | works |
| 110 m hurdles | `110` | works |
| 200 m | `200` | works |
| 400 m | `400` | works |
| 4x100 m relay | `RL` | works |
| Long jump | `LJ` | works |
| Triple jump | `TJ` | works |
| High jump | `HJ` | works |
| Javelin throw | `JT` | works |
| Hammer throw | `HT` | works |
| Shot put | `SP` | works |

## What it does

- Captures the game's own `ContextActionService` bind handlers (`SprintLeft/Right/Lean`, `Jump*`, `Triple*`, `High*`, `Jav*`, `Ham*`, `Shot*`) via a `__namecall` hook.
- Recovers the live per-event state table from the bound handler's closure upvalues.
- Runs a `Heartbeat` loop that mirrors each client's built-in `devAuto()` timing logic (the reference auto used in Studio) and drives the game's **own** bound handlers with `Enum.UserInputState.Begin` / `.End`.
- Because input goes through the game's real handlers, timing, grading, PB updates and the built-in coach/tutorial all behave like genuine player input.

## Timing logic (per event)

- **Track / hurdles / relay**: queues the start on `gunAt`, alternates left/right steps at `Config.interval(v, tune.vmax)`, dips at `< 2 m` remaining, clears hurdles at `hurdles.me.ideal`, taps relay `ring`/`giveRing` windows.
- **Long jump**: steps the run-up, takes off in the `zone` at the board gap threshold, presses landing at `flightT - LandLead`.
- **Triple jump**: run-up steps, hop/step/take-off windows (`state.win[1..2]`), zone take-off, landing press.
- **High jump**: run-up steps, plant press when the plant window opens, arch press at `ArchAt`.
- **Javelin**: run-up, zone hold start, release at the ideal angle.
- **Hammer**: ready beat, spin beats from `spin:lead(T)`, release from `spin:off(T)` (includes the first-attempt tail sequence).
- **Shot put**: starts the turn, presses each foot at `put:startOf(i)`, strikes at `put.ideal`.

## Usage

```lua
loadstring(game:HttpGet("<raw file url>"))()
```

or paste / execute `auto_qte.luau` with your executor while in the game.

Load it in the menu or during a practice session; the hook stays installed and captures binds every time you enter an event.

### Controls

- `RightShift` — toggle ON / OFF

### Console API

```lua
AutoQTE.Enable()
AutoQTE.Disable()
AutoQTE.Toggle()
AutoQTE.SetPrecisionWait(true) -- bounded sub-frame wait (<= 14 ms) for exact deadlines
AutoQTE.Status()               -- { enabled, precisionWait, event, phase, fired, err, binds, avgDtMs, cached }
```

## Notes

- Client-side only; no server remotes are fired directly by the script.
- Re-executing the script safely replaces the previous loop and HUD.
- `SlowClock`, `Config`, `LongJump`, `TripleJump`, `HighJump`, `Javelin`, `Hammer`, `Shot`, `Relay`, `Hurdles` and `Relaying` are read live from the game with built-in fallbacks.
