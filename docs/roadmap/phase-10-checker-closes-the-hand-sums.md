# Phase 10 - the checker closes the hand sums

**Goal:** every number the RTSS demo states about the island's reaction
is one `play_launch check` computes or the board checks at run time. No
term is added by hand in a contract comment, and no verdict can change
because a tool version drifted.

**Status (2026-11-02): tier 1 A2-A4 done, A1 blocked on nano-ros issue 2215; tier 2 done (G1, G2, G4; G3 not needed); tier 3 not started.**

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

- **A1 not met; blocked on nano-ros (issue 2215).** What the image does at
  nano-ros 4153448193 (the generated entry, `build-board/
  zephyr_entry_nros_main_generated.cpp`): it bakes the ladder (hpc_loss:
  emergency_stop, route 245 ms, output emergency_control_cmd; odd_exit:
  takeover_request 205 on takeover_request_state, comfortable_stop 149 with
  no output row, emergency_stop 189), so it does emit `hazard-route-runtime`
  on a miss. It judges nothing during an act, for three reasons found on the
  board's own traces (p16f-e1/b1, p16g-a1):
  1. the hazard observer reads the availability's age row, and the C++
     subscription path never feeds an age row (nano-ros issue 2215, open,
     filed here: `add_arena_subscription_c_callback_with_capture` attaches
     no age cell; no epoch on the board either). The row reports
     `silence-runtime` at arming, both hazards read `hazard-detected` then
     and never recover, so the act's real fault is never a new detection
     and no rung is judged in it;
  2. odd_exit, a reported (value) fault, was lowered onto that silence row
     (nano-ros #2214, PR 3013, fixed here: a hazard whose `on:` names no
     omission class is no longer observed through it);
  3. the rung outputs are periodic publishers (the operator's 30 Hz
     command, the handler's 10 Hz request state), and the observer judges
     a count that moves, so "answered" is "a tick ran", not "the rung's
     reaction left"; nothing requests a mode, so it never follows a fall.
  Done here: the acts read the image's verdict (tools/eval/analysis.py
  `image_route`, one table row per act: FAIL on a `hazard-route-runtime`,
  PASS when the hazard is detected in the act and no verdict comes, n/a
  with the reason otherwise; selftest added, f51bcd9). On every recorded
  act the row reads n/a ("detected 32 s before the fault, at arming, never
  recovered"). The trace's own route rows (the checker's route beside the
  measured one, per rung) were already in every act's table. Left: issue
  2215 is a nano-ros policy decision (a stamp offset through the C++
  register call, or arrival evidence for the silence lease with no epoch);
  until it lands, "every rung judged by the image" and "an injected
  overrun shows the miss" cannot be shown on this board.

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

### Tier 2 results

- **G1 done: a core key (rlm v0.3.2 1a9001d; play_launch 0.23.0, ebe1c4c2 + release ea18e049).**
  `supervise: { ..., resume: { after: <n> periods | <duration> } }`. Once
  the reaction has run, the path that normally publishes its output takes
  it over again; silent for `after`, the reaction resumes it, once. The
  checker charges the gap, `after` + the supervision's detection, once on
  every overrun row whose fallback is that reaction; `<n> periods` are the
  periods of the path whose safe state the reaction's walk ends at (the
  island: /mrm_emergency_stop_operator/on_timer, 30 Hz). Why a core key
  and not an extension derive target (written in rlm
  docs/design/extension-system.md section 11): where it is charged (only
  the overrun rows, after a latch) is the core walk's knowledge, which an
  extension does not have; its inputs (a timer's period, the supervision's
  tick and switch) are core facts, not domain physics; and it states a
  platform behaviour beside `mechanism:` and `observes:`. It does not
  misstate the model: the key says what the island does (Kconfig
  RESUME_PERIODS 3) and the checker derives the milliseconds, charged as
  added time on the fallback's settle as the hand sum was.
- **G2 done (rlm v0.3.2, docs only).** The rule, which rlx already
  enforced: inside one extension file a key's last segment is unique
  (`rlx-ambiguous-key` at load), so a bare name never has two meanings and
  the full path is also accepted; an expression sees only its own file's
  keys, so a second extension may declare `settle.decel` again; two used
  extensions meet only in the contract, which writes `<extension>/<key>:`
  (`extension-key-ambiguous`). extension-system.md section 12's open item
  is closed; extension-guide.md says it.
- **G3 not needed** (G1 chose the core key).
- **G4 done (island main d1bc57a; this repo pins it, play_launch 0.23.0 in CI).** Every
  `supervise:` states `resume: { after: 3 periods }`; the comment sums
  went. The FTTI rows, play_launch 0.23.0 `--explain`, before -> after
  (before: the checker's row, with the hand-added 100 ms beside it):

  | row | before (checker) | hand sum | after (checker) | FTTI |
  |---|---|---|---|---|
  | hpc_loss floor overrun (route 3) | 9890.33 | 9990.33 | 9992.33 | 10000 |
  | hpc_loss response-check overrun (route 4) | 6725.00 | 6825.00 | 6827.00 | 10000 |
  | hpc_loss call_mrm overrun (route 0) | 5379.67 | - | 5481.67 | 10000 |
  | odd_exit floor overrun | 19639.33 | 19739.33 | 19741.33 | 30000 |
  | odd_exit response-check overrun | 16474.00 | - | 16576.00 | 30000 |
  | odd_exit two-fault chain (comfortable overrun) | 26204.33 | 26304.33 | 26306.33 | 30000 |
  | odd_exit call_mrm overrun (route 1) | 15128.67 | - | 15230.67 | 30000 |
  | nominal rows (hpc_loss 5228.67, odd_exit 21393.67 / 14977.67) | unchanged | | unchanged | |

  Why +2 ms against the expected 9990.33 / 19739.33 / 26304.33: the hand
  sum took 99 + 1 (the island truncates 1000/30 to a 33 ms period, 3 x 33
  = 99, plus the 1 ms tick). The checker reads the operator's timer
  (`update_rate: 30`, 33.33 ms, 3 periods = 100.00) and charges the
  supervision's whole detection, tick 1 + switch 1 = 2. Both differences
  are in the safe direction; the numbers were not forced. Tightest slack:
  hpc_loss floor overrun, 7.67 ms of 10 s. The call_mrm overrun rows now
  carry the gap too (the hand sums named only three rows). 0 errors,
  `check --locked --strict`. The demo's L3 takeover contracts state the
  same key (README.md: 9992.33 and 26632.33, no verdict moved).
  docs/island-variants were regenerated from the island contract as it is
  now (they still lacked the phase 15/16 supervisions); the 65 km/h one
  now also fails `supervised-fit` on hpc_loss, as the L3 65 km/h variant
  has since play_launch 0.21.0 (the floor's overrun at 18.06 m/s), so its
  expectation is `ladder-rung-budget` without the "only error" mark. 15/15
  verdicts as expected under the pinned 0.23.0 wheel.

  Board regression on the G4 image (island d1bc57a's tree on nano-ros
  dc244aafd4, ELF sha256 fc5cbb489557e8bd..., no `island_debug_floor_*`
  symbol; the budget table from the 0.23.0 resolver,
  `PLAY_LAUNCH_CHECK` = the ros-launch-resolve build of play_launch
  ebe1c4c2 while the wheels were building). The image now lowers hpc_loss
  only (#2214), so `stored` lists one hazard where it listed two:

      SUMMARY p10r-encore1 encore: PASS; load 34.62 at act; table 8/8 PASS (+1 n/a), total 3497.03 of 5228.67 ms; trace-check PASS, trace 20,062 of 53,248 B over 40.7 s; stored 3 (hazard-detected x1, hazard-recovered x1, silence-runtime x1); serial in act 0/0 (overruns/bad frames); heap peak 68208 of 92672 B; supervisor not driven, SWT0 fires 0, spin gap max 98.929 ms, priorities spin 5 / reaction 3 AGREE with the plan
      SUMMARY p10r-a1 a: PASS; load 27.00 at act; table 8/8 PASS (+1 n/a); trace-check PASS, trace 30,724 of 53,248 B over 55.4 s; stored 3 (hazard-detected x1, hazard-recovered x1, silence-runtime x1); serial in act 0/0 (overruns/bad frames); heap peak 68120 of 92672 B; supervisor not driven, SWT0 fires 0, spin gap max 99.328 ms, priorities spin 5 / reaction 3 AGREE with the plan
      SUMMARY p10r-b1 b: PASS; load 18.99 at act; table 16/16 PASS (+1 n/a), total 16000.40 of 21393.67 ms; trace-check PASS, trace 31,246 of 53,248 B over 54.4 s; stored 3 (hazard-detected x1, hazard-recovered x1, silence-runtime x1); serial in act 0/0 (overruns/bad frames); heap peak 68392 of 92672 B; supervisor not driven, SWT0 fires 0, spin gap max 98.923 ms, priorities spin 5 / reaction 3 AGREE with the plan

  The "+1 n/a" is A1's image row (not judged, issue 2215). Two earlier
  tries on the same image (p10-encore1, p10-a1) passed their acts but
  failed trace-check: the host's load (40-144, other users) held the act
  past the trace buffer (51 KB of 53 KB in 94-133 s); p10-b1 was refused
  at load 49. The rerun waited for a 1-min load under 25 before each act.
  Not run: the floor acts (no floor-inject image change in this phase).

## Tier 3 - the serial hop derived (rlm issue 55)

- **L1 a transport derive target** in rlm (issue 55 steps 2-3): a link's
  transport is derived from its placement (baud, frame size, framing and
  middleware overhead, queueing behind the other topics on the link).
- **L2 a serial-link extension** derives the island's hop.
  Acceptance: the derived hop is within the measured one (81 ms) or the
  difference is explained; the contract stops writing 81 by hand.

### Tier 3 status

- **L1, L2 not started** (2026-11-02). What they need, found while
  scoping: rlx can derive only `settle.duration`, `hazard.detection`,
  `hazard.ftti` and `settle.speed_lost`, and an extension's keys live only
  in the hazard and settle contexts; a transport target needs a new key
  context (a subscriber endpoint, or a link in the platform file, as issue
  55 step 2 places the per-class figure), the consumer's lowering of a
  derived `max_transport` onto the edge (issue 55 step 1, play_launch
  #0042, is the precondition), an rlm release, a play_launch release
  (about 2.5 h of wheels), a nano-ros pin bump and the island's own
  extension registered under the ament resource `rlm_extensions`. The
  arithmetic is the open question: frame bytes at 921,600 baud and the
  queue behind the other topics on the link (kinematic_state, control_cmd,
  control_mode, operation_mode_state) account for some milliseconds; the
  measured hop is 18.53-46.42 ms (56 ms budget), so most of it is the
  gateway's and zenoh-pico's scheduling, which no placement fact states.
  A derived number below the measured maximum cannot replace the measured
  budget, so L2's likely honest outcome is "derived lower bound, measured
  budget kept, difference explained".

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
