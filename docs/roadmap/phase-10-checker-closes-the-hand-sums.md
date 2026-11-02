# Phase 10 - the checker closes the hand sums

**Goal:** every number the RTSS demo states about the island's reaction
is one `play_launch check` computes or the board checks at run time. No
term is added by hand in a contract comment, and no verdict can change
because a tool version drifted.

**Status (2026-11-02): tier 1 in progress (A2-A4 done; A1 open).**

## Why

A review of the open items in play_launch and rlm (2026-11-02) against the
island and the demo found two kinds of gaps:

- **Built, not used.** Features that already ship but that the island and
  the demo never adopted: the per-rung route model and its runtime monitor
  (play_launch phase 96, nano-ros `hazard-route-runtime`), worst-case
  proofs (phase 91 E5), extension locking (E7) and severity profiles (E6).
- **Not expressible.** Two terms the checker cannot charge today, so they
  live in comments:
  - the direct path's resume gap (island phase 15 S6): up to 100 ms once
    per latch, hand-added to hpc_loss (9890.33 + 100 = 9990.33 of
    10000 ms) and to odd_exit and the two-fault chain;
  - the serial hop's transport (57 -> 81 ms, sized by hand from the
    measured link). rlm issue 55 decided "transport is a consequence of
    placement" but steps 2-3 are not started, and an extension can derive
    only `settle.duration`, `hazard.detection` and `hazard.ftti`.

## Tier 1 - adopt what is built (island + demo only)

- **A1 route monitor per rung.** The island image reports
  `hazard-route-runtime` (nano-ros phase 96 W4.2: the fire stamped, the
  rung's first output, judged against `rungs[].route_ms`). The acts read
  it; the timeline shows the checker's route beside the measured one.
  Acceptance: encore, a, b PASS with every rung's route judged and none
  over; an injected overrun shows the miss.
- **A2 worst-case proofs.** The floor and comfortable settles derived by
  `vehicle.braking` state their monotonicity in entry speed, so `check`
  proves the bound over the speed range instead of at 4.17 m/s.
  Acceptance: `--explain` prints `worst case: proved` for each derived
  settle; no `worst-case-unknown` under `--strict`.
- **A3 locked extensions.** `rlm.lock` beside the island contract and the
  demo contracts (`check --update-lock`); CI runs `check --locked`.
  Acceptance: a changed extension version fails CI with `lock-mismatch`.
- **A4 severity profile.** `use: { iso26262: "^1" }` in the island
  contract. Acceptance: derived criticalities unchanged (iso26262 is the
  default scale), and the profile is named in `--explain`.

### Tier 1 results

- **A2 done (island c061dbe).** Nothing to add to the contract:
  vehicle.braking 1.1.0 (bundled with play_launch 0.22.1) already states
  its monotonicity, and `--explain` prints `worst case: proved increasing
  in entry_speed, response; decreasing in decel, jerk` for all three
  derived settles (comfortable on odd_exit; emergency on hpc_loss and
  odd_exit). `check --strict` passes with 0 errors. Both CI scripts (the
  island's and this repo's `.github/check-contracts.sh`) now run
  `check --locked --strict`, so a settle whose claim the checker cannot
  decide fails CI instead of warning.
- **A3 done (island c061dbe; this repo, the commit that pins it).**
  `rlm.lock` beside the island contract (vehicle.braking 1.1.0, iso26262
  1.0.0, each with its sha256), and beside `demo/l3/contracts` and
  `docs/island-variants` (vehicle.braking 1.1.0). The docs/demo-l4
  contracts state no `use:` and need none (`--locked` passes them).
  Acceptance shown on the island contract: a lock naming vehicle.braking
  1.0.9 gives `error[lock-mismatch] ... vehicle.braking 1.0.9 is locked
  but not installed; resolved 1.1.0`, a lock with another sha256 gives
  `error[lock-mismatch] ... changed since it was locked`. 15/15 demo
  verdicts unchanged under the pinned wheel.
- **A4 done (island c061dbe).** `use: { iso26262: "^1" }`; the checker
  refuses `severity_levels:` beside a profile (`severity-scale-conflict`),
  so the list went. The resolved SystemModel is identical apart from line
  numbers and the source hash: same `severity_levels`, same
  `node_criticality` (/mrm_handler, /availability_gate high). `--explain`
  names `iso26262 1.0.0 profile sha256 9d0c941e... bundled with the
  checker`. The demo's own contracts keep their `severity_levels:` (the
  unit names the island contract only).

## Tier 2 - the resume gap charged (rlm, play_launch, island)

- **G1 the key.** The checker charges a supervised settle's takeover gap:
  a supervised route that hands back and can be resumed states how long
  its output may be silent before the supervisor resumes it. Design
  first: a core key on `supervise:` (e.g. `resume: { after: 3 periods }`)
  versus a new extension derive target. The walk adds it once per latch
  to every hazard whose reaction crosses the settle. rlm + play_launch,
  tests, release.
- **G2 rlx key naming.** Settle the rule for how an expression names a
  key when two contexts declare the same name (extension-system.md
  section 12), needed before a second extension sits beside
  `vehicle.braking`.
- **G3 island.supervisor extension** (only if G1 chooses the extension
  route): `share/safety_island_bringup/rlm/`, registered with ament.
- **G4 the island adopts it.** The contract states the gap; the comment
  sums go. Acceptance: hpc_loss reads 9990.33 in `--explain` (not in a
  comment), odd_exit 19739.33, the two-fault chain 26304.33; 0 errors.

## Tier 3 - the serial hop derived (rlm issue 55)

- **L1 a transport derive target** in rlm (issue 55 steps 2-3): a link's
  transport is derived from its placement (baud, frame size, framing and
  middleware overhead, queueing behind the other topics on the link).
- **L2 a serial-link extension** derives the island's hop.
  Acceptance: the derived hop is within the measured one (81 ms) or the
  difference is explained; the contract stops writing 81 by hand.

## Held

- Provenance field (`source:`, play_launch phase 85 D7): nice to have.
- `bounded_by:` decomposition (phase 85 D10): waits on the WG ruling.
- rlm issue 52 (two derivations of the mapper input): `priority-check`
  already catches disagreement after the fact.

## Rules

- rlm and play_launch: fast-forward to main; releases by the usual tag.
- nano-ros: PR with auto-merge, then the island pin.
- Island main linear; the demo pins the island after each landing.
- Board acts as in the runbook; regression encore, a, b after any image
  change.
