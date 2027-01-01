# Phase 0 — bounded OTCA GPU spike

## Reproduce from the repository root

```sh
G=/Applications/Godot.app/Contents/MacOS/Godot
P=main-quest/life-game
"$G" --path "$P" --script res://spike/phase0_spike.gd -- selftest
"$G" --path "$P" --script res://spike/phase0_spike.gd -- bench
"$G" --path "$P" --script res://spike/phase0_spike.gd -- validate4
"$G" --headless --path "$P" --script res://tests/test_runner.gd
"$G" --headless --path "$P" --quit-after 5
"$G" --path "$P" --quit-after 5
```

Godot 4.7.2 stable, Metal 4.0 Forward+, Apple M5 CPU and Apple M5 (Apple9) GPU. Run compute windowed: headless has no local RenderingDevice on this setup. RLE provenance and learning-only use: `note-credits.md`. The programmed 2058² templates have 66,418/24,135 live cells (ON/OFF); population depends on phase and extent.

## Diagnosis and regression checks

- The inherited glider test passed. I added a failing L → block assertion: even after 70,656 steps, the fourth tile stayed dark and unrelated displays filled with debris. Independently decoded the RLE and compared the original GPU buffers against [zoomlife HashLife](https://github.com/yggi/zoomlife/blob/main/src/lib/hashlife-ta.js): zero bit differences at 0, 256 and 4,096. HashLife reproduced the broken display at 35,328; later full buffers differ because HashLife has unbounded space.
- [zoomlife blocks.js](https://github.com/yggi/zoomlife/blob/main/src/lib/blocks.js) aligns 2048² interiors five cells into the RLE. Center `[768,1280)` therefore starts at RLE offset 773 (3,746 ON bits; previously 3,663). OR the overhangs at internal seams and trim the five external rows/columns on each side before simulation. Retaining the external fragments damaged the circuit. In HashLife, changing just that crop restored the L at 35,328 and the block at 70,656. The GPU evolves the entire padded grid with zero guards, without replacing any tiles.
- [Golly metafier](https://github.com/AlephAlpha/golly/blob/master/Scripts/Python/metafier.py) describes the first communication cycle; [seam.js](https://github.com/yggi/zoomlife/blob/main/src/lib/seam.js) explains the display delay. The first period primes the field. Display generation k appears at (k+1) × 35,328. This tests display states, not a separate register decoder.
- The committed fixture is a blinker touching two edges across its cycle. It checks deaths, births and survival, comparing all 512² center bits for each of 16 tiles to the initial ON display or zero. A temporary mutation disabling only the crop failed at 35,328 (`.??./O???/..?./....`, exit 1). `validate4 0` rejected a vacuous test (exit 2).
- GPU `validate4` passed without reseeding: 0 and 35,328 `..../OOO./..../....`, 70,656 `.O../.O../.O../....`, 105,984 `..../OOO./..../....`. Period times 4.400, 4.583, 4.706 s. This establishes two transitions for this fixture; arbitrary edge patterns and long runs remain untested.
- `selftest`: full packed output matched scalar CPU B3/S23 after six steps on seeded 35% random 2208×91 with dead guards, crossing word and workgroup seams (1.190 ms GPU). Normal game: 153 checks, zero failures. Five-frame headless and windowed main-scene smokes exited cleanly.

## Wall-clock benchmark and decision

All OFF tiles, 32 cells/word, two GPU buffers, barrier after each dispatch, 64 steps per submit/sync. Timed host recording through final sync, excluding setup, readback, decoding and rendering. Each 300-step sample precedes a full 35,328-step measurement on the same field.

| N | Grid | MiB/buffer | 300 steps | ms/gen | Projected period | Full period | Full ms/gen |
|---|---|---:|---:|---:|---:|---:|---:|
| 1 | 2176² | 0.5645 | 16.672 ms | 0.0556 | 1.963 s | 0.478 s | 0.0135 |
| 4 | 8320² | 8.2520 | 47.111 ms | 0.1570 | 5.548 s | 4.422 s | 0.1252 |

N=4 uses 16.50 MiB GPU state plus 8.25 MiB for a packed reset copy, excluding templates, readback, driver and rendering. Short samples include startup effects. GPU contention matters: validation periods reached 8.851 s during concurrent testing.

**Conditional go** for slow, exact stepping. Allow roughly 9 s to see the first new display from raw templates, then 4–5 s per tick on this Mac before rendering overhead. No-go for multiple full ticks per second with this approach. The spike blocks; interactive Start/Stop needs interruptible batches and progress between submissions. Budget speed in underlying generations per second and measure frame latency with rendering before setting a slider maximum. No UI integration or packaging in this phase.
