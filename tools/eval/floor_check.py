#!/usr/bin/env python3
"""A floor act's verdict from the board's record and the trace (island phase15-S4).

  floor_check.py <run dir> drop|stall|hold

run-board.sh runs it after the table on the floor acts (floor-drop,
floor-stall, floor-hold: the encore with one of the emergency stop's failures
injected, violations.py floor-inject) and keeps the output as
<run dir>/floor.txt; a FAIL makes the act exit 1. Two halves:

The record (<run dir>/supervisor.bin, island_supervisor_record read over SWD
in the act's halted readout; decoded by the island's violations.py):
  - the output latched by a route deadline (cause 1), SWT0 never fired (the
    stall leaves the level spinning: route 3 is what must see it);
  - route 3 (the floor): its first verdict within the detection delay of its
    due, one miss that latched the direct path (floor_latches 1), the
    operator's direct slot called;
  - drop/stall: exactly one route-3 verdict and no vehicle-side fault (the
    direct path stopped the vehicle before its own due);
  - hold: a second verdict and the vehicle-side fault, at the held speed;
  - no route-3 due judged without a fresh kinematic_state (stale_at_due 0).

The trace (analysis.py's floor rows, the table's `floor:` terms): every
judged row PASS and none missing an observation.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "..", "..", "third-party", "safety-island", "tools", "board"))
import analysis as an  # noqa: E402
import render  # noqa: E402
import tlcommon as tl  # noqa: E402
import violations  # noqa: E402

KINDS = ("drop", "stall", "hold", "stall-after")


def record_checks(d, kind, hold_mm_s, det):
    """[(what, ok, detail)] from the decoded supervisor record."""
    out = []
    chk = lambda what, ok, detail="": out.append((what, bool(ok), detail))  # noqa: E731
    if d.get("magic") != violations.SUP_MAGIC:
        chk("record initialised", False, f"magic {d.get('magic', 0):#x}")
        return out
    if "floor_stage" not in d or len(d.get("route") or []) < 4:
        chk("record has route 3 (island phase15-S2)", False, "an image before route 3")
        return out
    r3 = d["route"][3]
    chk("output latched by a route deadline", d["latched"] and d["latch_cause"] == 1,
        f"latched {d['latched']}, cause {violations.SUP_CAUSE.get(d['latch_cause'], d['latch_cause'])}")
    chk("SWT0 did not fire", d["swt_fires"] == 0, f"first-timeout callbacks {d['swt_fires']}")
    late = None if not r3["fired"] else r3["fire_verdict_us"] / 1000.0 - r3["fire_due_ms"]
    chk("route 3 verdict within the detection delay of its due",
        late is not None and 0 <= late <= det,
        "no verdict" if late is None else f"verdict {late:+.3f} ms after the due at {r3['fire_due_ms']} ms "
        f"(detection delay {det:g} ms)")
    chk("one route-3 miss latched the direct path", d["floor_latches"] == 1, f"floor_latches {d['floor_latches']}")
    slot = (d.get("direct") or [{}, {}])[1]
    chk("the operator's direct slot braked", slot.get("calls", 0) > 0,
        f"calls {slot.get('calls', 0)}, handover {slot.get('handover', 0)}")
    chk("route-3 dues judged on fresh kinematic_state", d["stale_at_due"] == 0,
        f"stale_at_due {d['stale_at_due']}"
        + (f"; dues re-armed before any kinematic_state since boot {d['floor_unseen']}" if "floor_unseen" in d else ""))
    if kind in ("drop", "stall"):
        chk("one route-3 verdict", r3["fired"] == 1, f"verdicts {r3['fired']}")
        chk("no vehicle-side fault", not d["vehicle_fault"], f"vehicle_fault {d['vehicle_fault']}")
    else:
        chk("a second route-3 verdict (the direct path's due)", r3["fired"] >= 2, f"verdicts {r3['fired']}")
        chk("vehicle-side fault latched", d["vehicle_fault"] == 1,
            f"vehicle_fault {d['vehicle_fault']} at uptime {d['vehicle_fault_uptime_ms']} ms")
        chk("at the held speed", d["vehicle_fault_speed_mm_s"] == hold_mm_s,
            f"{d['vehicle_fault_speed_mm_s']} mm/s, held {hold_mm_s}")
    return out


def trace_checks(run_dir):
    """[(what, ok, detail)] from the table's floor rows."""
    ev, text, rows, cfg = render.load_run(run_dir)
    r = an.analyze(ev, rows, text, windows=cfg.get("windows"), entry_speed=cfg.get("entry_speed"))
    if r is None:
        return [("the act's events", False, "no injection in the run's events")], None
    out = []
    fl = [v for v in r["verdicts"] if v["term"].startswith("floor:")]
    if not fl:
        out.append(("floor rows", False, "no route-3 edges in the trace (floor_kind found none)"))
    for v in fl:
        if v["note"].startswith("info"):
            continue
        obs, ok = v["observed"], v["ok"]
        f = an.fmt(obs) if isinstance(obs, float) else obs
        out.append((v["term"], ok is True, f"{'-' if f is None else f} against {v['declared']}"))
    return out, (r["observed"].get("floor") or {})


def stall_after(run_dir, d):
    """floor-stall-after (act b): an observation, not a verdict. Route 2
    latches, the direct path brakes, the emergency operator takes the command
    over (handover) and then stalls. What reaches the vehicle after that, and
    what route 3 makes of it."""
    ev, text, rows, cfg = render.load_run(run_dir)
    st = an._first(ev, an.isl("SUPERVISOR_INJECT", lambda a: a == 0xFFFFFFF9))
    t = st["t_mono_ns"] if st else None
    cmds = [e for e in ev if e["source"] == "probe" and e.get("marker") == "island_emergency_control_cmd"]
    after = [e for e in cmds if t is not None and e["t_mono_ns"] > t]
    stop = an.standstill(ev, t) if t is not None else None
    v_at = an.velocity_at(ev, t) if t is not None else None
    r2 = (d.get("route") or [{}] * 4)[2]
    r3 = (d.get("route") or [{}] * 4)[3] if len(d.get("route") or []) > 3 else {}
    slot = (d.get("direct") or [{}, {}])[1]
    out = [f"floor stall-after: observation (act b, the comfortable stop inert, the operator stalled after its handover)",
           f"  latched {d.get('latched')} by {violations.SUP_CAUSE.get(d.get('latch_cause'), d.get('latch_cause'))}; "
           f"route 2 verdicts {r2.get('fired')}",
           f"  direct slot 1 (braking command): calls {slot.get('calls')}, handover {slot.get('handover')} at uptime "
           f"{slot.get('handover_uptime_ms')} ms",
           "  the stall (SUPERVISOR_INJECT 0xfffffff9): " + ("not in the trace" if t is None else
           f"v {'-' if v_at is None else f'{v_at:.2f}'} m/s then; island braking commands received after it "
           f"{len(after)} (last {((after[-1]['t_mono_ns'] - t) / 1e6) if after else 0:.0f} ms after); standstill "
           + ("never" if stop is None else f"{(stop - t) / 1e6:.0f} ms after")),
           f"  route 3: arms {r3.get('arms')}, verdicts {r3.get('fired')}, met at standstill {d.get('floor_met')}, "
           f"vehicle_fault {d.get('vehicle_fault')} ({d.get('vehicle_fault_speed_mm_s')} mm/s), stale_at_due "
           f"{d.get('stale_at_due')}",
           f"  SWT0 first-timeout callbacks {d.get('swt_fires')}"]
    print("\n".join(out))
    print(f"FLOOR stall-after: OBSERVED; braking commands after the stall {len(after)}, standstill "
          + ("never" if stop is None else f"{(stop - t) / 1e6:.0f} ms after the stall")
          + f", route 3 verdicts {r3.get('fired')}, vehicle_fault {d.get('vehicle_fault')}")
    return 0


def main():
    if len(sys.argv) != 3 or sys.argv[2] not in KINDS:
        sys.exit(__doc__.split("\n\n")[0])
    run_dir, kind = sys.argv[1], sys.argv[2]
    hold = int(os.environ.get("RB_FLOOR_HOLD_MM_S", "1000"))
    tick, switch, _ = tl.supervision_ms()
    det = tick + switch
    p = os.path.join(run_dir, "supervisor.bin")
    if kind == "stall-after":
        return stall_after(run_dir, violations.supervisor_decode(open(p, "rb").read()) if os.path.exists(p) else {})
    if os.path.exists(p):
        rec = record_checks(violations.supervisor_decode(open(p, "rb").read()), kind, hold, det)
    else:
        rec = [("the supervisor record (supervisor.bin)", False, "not read")]
    trc, f = trace_checks(run_dir)
    ok = all(c[1] for c in rec + trc)
    print(f"floor {kind}: record (island_supervisor_record over SWD)")
    for what, good, detail in rec:
        print(f"  {'PASS' if good else 'FAIL'} {what}: {detail}")
    print(f"floor {kind}: trace (analysis.py floor rows)")
    for what, good, detail in trc:
        print(f"  {'PASS' if good else 'FAIL'} {what}: {detail}")
    num = lambda k: "-" if (f or {}).get(k) is None else f"{f[k]:.2f}"  # noqa: E731
    head = (f"FLOOR {kind}: {'PASS' if ok else 'FAIL'}; call -> due {num('call_to_due')} ms, due -> verdict "
            f"{num('due_to_verdict')} ms, due -> direct command {num('due_to_direct')} ms")
    if kind == "hold":
        # the operator braked: the vehicle stopped before route 3's due; the
        # island, seeing the held speed, latched and then found the fault
        print(head + f", call -> standstill (the operator, unseen) {num('call_to_standstill')} ms, verdict -> "
              f"the direct path's due {num('verdict_to_due2')} ms, due2 -> vehicle fault "
              f"{num('due2_to_vehicle_fault')} ms")
    else:
        print(head + f", direct command -> standstill {num('direct_to_standstill')} ms, last sample -> "
              f"standstill {num('base_to_standstill')} ms")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
