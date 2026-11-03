# Phase 10 - the checker closes the hand sums

**Goal:** every number the RTSS demo states about the island's reaction
is one `play_launch check` computes or the board checks at run time. No
term is added by hand in a contract comment, and no verdict can change
because a tool version drifted.

**Status (2026-11-03): tier 1 done (A1-A4); tier 2 done (G1, G2, G4; G3 not needed); tier 3 (links) done: P1-P4 and the island's adoption, P5 not adopted (user decision), P6 deferred.**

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

- **A1 done (island b250eae; nano-ros a3e32a1c0c, PR 3033 fixing issue
  2215).** The C++ subscription path now passes the message's stamp offset
  through its register call, so the availability's age row is fed like the
  other paths (no epoch on the board: the takes are counted, so the
  silence lease judges arrivals; max-age is not judged here). The
  observer no longer reports `silence-runtime` at arming, so the act's
  fault is a new detection and the rung is judged in it. Acceptance (user
  decision 2026-11-03): encore PASS, a and b n/a with the reason (odd_exit
  is a reported value fault, which no row the image bakes can see, nano-ros
  #2214), and an injected overrun FAIL. Board, image b250eae (gate image
  with no `island_debug_floor_*` symbol), one try each, load under 25:

  | act | SUMMARY | image route row |
  |---|---|---|
  | p10c-encore1 | PASS, table 9/9, trace-check PASS | hpc_loss/emergency_stop 245: met, PASS (detected 560 ms after the fault) |
  | p10c-a1 | PASS, table 8/8 (+1 n/a), trace-check PASS | odd_exit/takeover_request 205: n/a, reported fault (#2214) |
  | p10c-b1 | PASS, table 16/16 (+1 n/a), trace-check PASS | odd_exit/takeover_request 205: n/a, reported fault (#2214) |
  | p10c-floor-stall-now1 | floor check PASS (11/11 record, trace rows PASS); FAIL on the one table row, as intended | hpc_loss/emergency_stop: measured 300, declared 245, FAIL |

  The injected overrun is the new floor-inject act `floor-stall-now`
  (island fe37cae, marker 0xFFFFFFF8): the emergency operator's tick stops
  at the fault, whatever its state, so the rung's output is silent when the
  HPC loss is detected; the image reports `hazard-route-runtime` (measured
  300 > 245) and the floor (route 4) still stops the vehicle (last sample
  -> standstill 4614.28 ms of 6827). Done here: run-board.sh
  `floor-stall-now`, analysis.py `FLOOR_INJECT` 0xFFFFFFF8, floor_check.py
  `image_miss`. History: before 2215 every act's row read n/a ("detected
  32 s before the fault, at arming, never recovered").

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

## Tier 3 - links: transport measured, sourced and monitored

Design: rlm `docs/design/links.md`; plan: play_launch
`docs/roadmap/phase-97-links.md`. Replaces the serial-hop derivation
(L1/L2, below), dropped by user decision as impractical.

- **P1 one transport reader** (play_launch #0042's last reader): the
  per-manifest chain sum reads each hop by the same precedence as the walk.
  Acceptance: a two-subscriber fixture; the island's totals before/after
  recorded, any change explained.
- **P2 `links:`** in rlm: a subscriber names its link; `link-unsourced`,
  `transport-inline`. rlm and play_launch releases; `--explain` shows each
  edge's link and source.
- **P3 `measure` proposes link bounds** from an interception run (observed
  max x margin, the run named); the clock caveat.
- **P4 `check --against`**: `transport-exceeded`, `link-unmeasured`.
- **P5 runtime monitor** on a link (nano-ros realizer; the walk charges its
  detection; `link-unmonitored`).
- **P6 guaranteed links** (TSN, CAN schedule): deferred until a consumer has
  one (the AUO SGSS project's TSN phase).
- **Island adoption.** The serial link declared once with its measured
  source; the three inline `max_transport` copies dropped; the link
  monitored with a declared reaction. Board: encore, a, b PASS plus one act
  that delays the link past its bound and shows the link fault and the
  reaction.

Why not a derivation (the dropped L1/L2, user decision 2026-11-03):
contracts state only what can be held in practice. The serial hop is
mostly platform behaviour (batching, flush timing, scheduling of the
gateway and zenoh-pico), so a derivation from baud and frame size gives
only a lower bound beside the same measured number. The hop is measured,
written down with its source, checked against later runs, and monitored.

### Tier 3 results

- **P1 done (rlm f938c4e).** The island's three per-subscriber
  `max_transport` values (the phase-97 plan counted eleven; this contract
  has three: availability 56, kinematic_state 36, control_mode 143) were
  read by the walk and the derivation already, and by rlm's per-manifest
  `chain-latency` flat sum not at all (it read the deprecated topic-level
  key only). Totals before/after (`check --explain` on the island, play_launch
  0.23.0 against the P1 resolver): every hazard row, route and overrun row
  is unchanged (hpc_loss 5228.67, the supervised-fit rows 9992.33, 19741.33,
  26306.33, ...). One new warning: `chain-latency` on the event chain
  `island.emergency_stop` (budget 210): the flat sum is 149 (call_mrm) +
  235 (56 + 36 + 143, every hop of the manifest) = 384. The fallback sums
  every node and hop of the manifest, by design pessimistic, and the
  consumer drops it only where it traced the chain's route, which it does
  not for this reaction chain; before P1 it summed 0 transport and so did
  not fire. A warning, not a verdict; the walk's 188.33 for the chain is
  the number the hazard rows use.

- **P2 done (rlm v0.3.4).** `links:` at the root, `sub.<ep>.link` on a
  subscriber (only a subscriber names a link: a transport is the hop into
  one subscriber, phase 90 G3), `source.measured.run`, `link-unsourced`,
  `transport-inline`. A link's number is put on its subscribers at parse,
  so the walk and the derivation read it unchanged. `--explain` names the
  link and the source on a route's guard edge.
- **P3 done.** `measure <run> --model <m>` proposes each link's bound
  (observed publish -> take max x 1.2, the run named) or reports it
  unmeasured. The interception record sees only processes on this host,
  so the island's links are reported unmeasured, with the clock caveat;
  their source stays the board traces.
- **P4 done.** `check --against <run>`: `transport-exceeded` (error),
  `link-unmeasured` (warning), from the run's `interception/events.jsonl`.
- **Island adoption done (island main b2ed56d: c867e3f the links,
  e773c41 play_launch 0.24.0 + iso26262 1.1.0 relocked, 337e08f nano-ros
  3ae24e8063 = PR 3062, 388247c no monitor by decision, b2ed56d the board
  tools read phase 98's table words).** The three flows across the UART
  are three links with their measured sources and runs:
  `gate_availability` 56 ms (max 46.42, n 12), `localization_kinematic_state`
  36 ms (max 29.43, n 361), `gateway_control_mode` 143 ms (max 118.78, n
  5, includes the gateway's downsampling wait). The subscribers name their
  link; the three inline numbers are gone. They are kept apart rather than
  one UART number: 56 on kinematic_state would raise the hpc_loss overrun
  row 9992.33 by 20 ms past its FTTI (7.67 ms of slack) with no run having
  observed it. `--explain`: every row and route unchanged, the guard edge
  reads `link 'gate_availability'; measured`, no `transport-inline`.
- **Board on the links image (island b2ed56d, play_launch 0.24.0 on the
  host), one try each, load under 25:**

  | act | SUMMARY | image route row |
  |---|---|---|
  | p10e-encore1 | PASS, table 9/9, trace-check PASS | hpc_loss/emergency_stop 245: met, PASS (detected 574 ms after the fault) |
  | p10e-a1 | PASS, table 8/8 (+1 n/a), trace-check PASS | odd_exit: n/a, reported fault (#2214) |
  | p10e-b1 | PASS, table 16/16 (+1 n/a), trace-check PASS | odd_exit: n/a, reported fault (#2214) |

  A first set (p10d-*) ran before b2ed56d: play_launch 0.24.0 prints the
  table in phase 98's words (`level`, `mrc`, `dwell`), the island's
  `parse_explain` read none, and the tables came out 0/0 (vacuous). Fixed
  in b2ed56d; re-rendered offline, those runs give the same 9, 8 (+1),
  16 (+1) rows, and p10e is the clean rerun. The demo's contract check
  takes the renamed rule ids (`degradation-level-budget`,
  `fallback-without-mrc`) and the relocked iso26262 1.1.0.
- **P5 not adopted (user decision 2026-11-03).** Reason: the UART's
  clocks are not synchronised (no clock sync invented), so a link monitor
  could only time arrival gaps; on the availability that is an omission
  detector at the gate's period + the bound, 100 + 56 = 156 ms (+ the
  executor's check), tighter than the handler's 500 ms, which would replace
  hpc_loss's detector and its reaction (the image can start only the island
  supervisor's safe state, not call_mrm). The availability's gaps in normal
  driving reach 124.8 ms (846 gaps, p10a-a1/b1, p10c-a1/b1), leaving about
  31 ms against host-side scheduling. So: no runtime link monitor; the
  links stay measured and sourced, `measured-unsupervised` stays a
  warning, hpc_loss keeps its 500 ms detector and call_mrm, and every row
  and the encore act are unchanged. `check --against` holds the bound
  instead.
- **check --against, in place of the link-delay act.** A recorded run whose
  link exceeds its bound fails: play_launch's fixture
  `contract_takeover_named_link/run_over` (the island's shape, link
  `host_serial` 57 ms; one of two messages across it took 73.5 ms) gives
  `Links in ...: host_serial: 2 sample(s), max 73.50ms` and
  `error[transport-exceeded]: link 'host_serial': 1 of 2 message(s) took
  longer than its max_transport 57.00ms ...; the worst 73.50ms on
  /availability into /handler`, exit non-zero (play_launch 6c33f6e5, a
  test). Against the island's own runs the three links read
  `link-unmeasured`: the island's takes are on the board, outside the
  interception record, and across the UART the clocks are not comparable;
  their bounds stay sourced from the board traces.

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
