#!/usr/bin/env python3
"""A floor act's verdict from the board's record and the trace (island phase15-S4).

  floor_check.py <run dir> drop|stall|stall-now|hold|stall-after

run-board.sh runs it after the table on the floor acts (floor-drop,
floor-stall, floor-hold: the encore with one of the emergency stop's failures
injected, violations.py floor-inject) and keeps the output as
<run dir>/floor.txt; a FAIL makes the act exit 1. Two halves:

The record (<run dir>/supervisor.bin, island_supervisor_record read over SWD
in the act's halted readout; decoded by the island's violations.py):
  - the output latched by a route deadline (cause 1), SWT0 never fired (the
    stall leaves the level spinning: route 3 is what must see it);
  - route 4 (island phase16, the floor's response check): the first floor
    verdict, within the detection delay of its due, one miss that latched
    the direct path (response_latches 1), the operator's direct slot called;
    route 3 never missed (the response check came first);
  - drop/stall: exactly one route-4 verdict, the direct path's own response
    check met, route 3 ended at standstill with no miss (the handler clears
    it when it sees the standstill), and no vehicle-side fault;
  - hold: a second route-4 verdict and the vehicle-side fault found by route
    4, at the held speed;
  - no floor due judged without a fresh kinematic_state (stale_at_due 0).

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

KINDS = ("drop", "stall", "hold", "stall-after", "stall-now")


def record_checks(d, kind, hold_mm_s, det):
    """[(what, ok, detail)] from the decoded supervisor record."""
    out = []
    chk = lambda what, ok, detail="": out.append((what, bool(ok), detail))  # noqa: E731
    if d.get("magic") != violations.SUP_MAGIC:
        chk("record initialised", False, f"magic {d.get('magic', 0):#x}")
        return out
    if "floor_stage" not in d or len(d.get("route") or []) < 5 or "response_latches" not in d:
        chk("record has route 4 (island phase16)", False, "an image before the response check")
        return out
    r3 = d["route"][3]
    r4 = d["route"][4]
    chk("output latched by a route deadline", d["latched"] and d["latch_cause"] == 1,
        f"latched {d['latched']}, cause {violations.SUP_CAUSE.get(d['latch_cause'], d['latch_cause'])}")
    chk("SWT0 did not fire", d["swt_fires"] == 0, f"first-timeout callbacks {d['swt_fires']}")
    late = None if not r4["fired"] else r4["fire_verdict_us"] / 1000.0 - r4["fire_due_ms"]
    chk("route 4 (the response check) verdict within the detection delay of its due",
        late is not None and 0 <= late <= det,
        "no verdict" if late is None else f"verdict {late:+.3f} ms after the due at {r4['fire_due_ms']} ms "
        f"(detection delay {det:g} ms)")
    chk("one route-4 miss latched the direct path", d["response_latches"] == 1,
        f"response_latches {d['response_latches']}, floor_latches {d['floor_latches']}, armed against "
        f"{d['response_ref_mm_s']} mm/s, shed at the last verdict {d['response_last_shed_mm_s']} mm/s")
    chk("route 3 never missed (the response check came first)", r3["fired"] == 0 and d["floor_latches"] == 0,
        f"route 3 verdicts {r3['fired']}, floor_latches {d['floor_latches']}")
    slot = (d.get("direct") or [{}, {}])[1]
    chk("the operator's direct slot braked", slot.get("calls", 0) > 0,
        f"calls {slot.get('calls', 0)}, handover {slot.get('handover', 0)}")
    chk("floor dues judged on fresh kinematic_state", d["stale_at_due"] == 0,
        f"stale_at_due {d['stale_at_due']}"
        + (f"; dues re-armed before any kinematic_state since boot {d['floor_unseen']}" if "floor_unseen" in d else ""))
    if kind in ("drop", "stall", "stall-now"):
        chk("one route-4 verdict", r4["fired"] == 1, f"verdicts {r4['fired']}")
        chk("the direct path's response check met (no false early verdict)", d["response_met"] >= 1,
            f"response_met {d['response_met']}, waits {d['response_waits']}")
        chk("route 3 ended at standstill without a miss (met, or cleared by the handler)",
            r3["fired"] == 0 and not r3["armed"] and (d["floor_met"] >= 1 or r3["dones"] >= 1),
            f"route 3 arms {r3['arms']}, dones {r3['dones']}, met {d['floor_met']}, armed {r3['armed']}")
        chk("no vehicle-side fault", not d["vehicle_fault"], f"vehicle_fault {d['vehicle_fault']}")
    else:
        chk("a second route-4 verdict (the direct path's response check)", r4["fired"] >= 2, f"verdicts {r4['fired']}")
        chk("vehicle-side fault latched", d["vehicle_fault"] == 1,
            f"vehicle_fault {d['vehicle_fault']} at uptime {d['vehicle_fault_uptime_ms']} ms")
        chk("found by route 4 (the response check)", d.get("vehicle_fault_route") == 4,
            f"vehicle_fault_route {d.get('vehicle_fault_route')}")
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
        out.append(("floor rows", False, "no floor-route edges in the trace (floor_kind found none)"))
    for v in fl:
        if v["note"].startswith("info"):
            continue
        obs, ok = v["observed"], v["ok"]
        f = an.fmt(obs) if isinstance(obs, float) else obs
        out.append((v["term"], ok is True, f"{'-' if f is None else f} against {v['declared']}"))
    return out, (r["observed"].get("floor") or {})


def image_miss(run_dir):
    """phase 10 A1, floor-stall-now: the operator's tick stopped at the fault,
    so the emergency rung's output is silent when the HPC loss is detected; the
    image's hazard observer must judge the rung's route a miss
    (`hazard-route-runtime`, measured over the declared route)."""
    ev, text, rows, cfg = render.load_run(run_dir)
    r = an.analyze(ev, rows, text, windows=cfg.get("windows"), entry_speed=cfg.get("entry_speed"))
    ir = (r or {}).get("image_route") or {}
    miss = ir.get("status") == "miss"
    detail = (f"hazard-route-runtime {ir.get('hazard')}/{ir.get('rung')}: measured {ir.get('measured')} ms, "
              f"declared {ir.get('declared')} ms" if miss else f"status {ir.get('status')}")
    return [("the image reported the emergency rung's route missed", miss, detail)]


def hold_wire(run_dir):
    """island phase15-S7, floor-hold: what reached the host after the
    vehicle-side fault: mrm_state MRM_FAILED / EMERGENCY_STOP, the island's
    braking command still at its rate, the hazard lights still ENABLE."""
    out = []
    chk = lambda what, ok, detail="": out.append((what, bool(ok), detail))  # noqa: E731
    ev, text, rows, cfg = render.load_run(run_dir)
    vf = an._first(ev, an.isl("SUPERVISOR_VEHICLE_FAULT"))
    t = vf["t_mono_ns"] if vf else None
    chk("SUPERVISOR_VEHICLE_FAULT in the trace", t is not None)
    if t is None:
        return out, {}
    mrm = [e for e in ev if e["source"] == "probe" and e.get("marker") == "mrm_state" and e["t_mono_ns"] > t]
    failed = next((e for e in mrm if (e.get("value") or {}).get("state") == "MRM_FAILED"), None)
    lag = None if failed is None else (failed["t_mono_ns"] - t) / 1e6
    chk("mrm_state MRM_FAILED after the fault", failed is not None,
        "never" if failed is None else f"{lag:.1f} ms after the fault, behaviour "
        f"{failed['value'].get('behavior')}")
    chk("the behaviour stays EMERGENCY_STOP", failed is not None and failed["value"].get("behavior") == "EMERGENCY_STOP"
        and all((e.get("value") or {}).get("behavior") == "EMERGENCY_STOP" for e in mrm),
        ", ".join(f"{e['value'].get('state')}/{e['value'].get('behavior')}" for e in mrm[:4]) or "-")
    chk("no state after MRM_FAILED but MRM_FAILED", failed is not None and all(
        (e.get("value") or {}).get("state") == "MRM_FAILED" for e in mrm if e["t_mono_ns"] >= failed["t_mono_ns"]),
        f"{len(mrm)} mrm_state changes after the fault")
    cmds = [e["t_mono_ns"] for e in ev if e["source"] == "probe" and e.get("marker") == "island_emergency_control_cmd"
            and t < e["t_mono_ns"] <= t + 1_000_000_000]
    chk("the island's braking command goes on (1 s after the fault)", len(cmds) >= 25, f"{len(cmds)} commands")
    hz = an._last(ev, lambda e: e["source"] == "probe" and e.get("marker") == "island_hazard_lights_cmd",
                  before=t + 1_000_000_000)
    chk("the hazard lights command stays ENABLE", hz is not None and "ENABLE" in str(hz.get("value")),
        "-" if hz is None else str(hz.get("value")))
    return out, dict(fault_to_failed=lag, cmds_1s=len(cmds))


def stall_after(run_dir, d):
    """floor-stall-after (island phase15-S6): the encore with the handler's
    fault tick overrun, so route 0 latches and the direct path brakes; the
    emergency operator takes the command over on its first OPERATING tick
    and then stalls. PASS: the direct path resumes the operator's slot after
    RESUME_PERIODS of its 33 ms period, the island's braking command keeps
    reaching the vehicle, the vehicle stops, and route 3 records no miss and
    no vehicle-side fault."""
    out = []
    chk = lambda what, ok, detail="": out.append((what, bool(ok), detail))  # noqa: E731
    ev, text, rows, cfg = render.load_run(run_dir)
    if d.get("magic") != violations.SUP_MAGIC or "resumed_1" not in d:
        chk("record has the resume words (island phase15-S6)", False,
            f"magic {d.get('magic', 0):#x}, resumed_1 {d.get('resumed_1')}")
        d = {}
    st = an._first(ev, an.isl("SUPERVISOR_INJECT", lambda a: a == 0xFFFFFFF9))
    t = st["t_mono_ns"] if st else None
    rs = an._first(ev, an.isl("SUPERVISOR_RESUME", lambda a: (a >> 28) == 1), after=t) if t is not None else None
    t_rs = rs["t_mono_ns"] if rs else None
    cmds = [e["t_mono_ns"] for e in ev if e["source"] == "probe" and e.get("marker") == "island_emergency_control_cmd"]
    stop = an.standstill(ev, t) if t is not None else None
    v_at = an.velocity_at(ev, t) if t is not None else None
    ms = lambda a, b: None if a is None or b is None else (b - a) / 1e6  # noqa: E731
    if d:
        r0 = d["route"][0]
        r3 = d["route"][3] if len(d["route"]) > 3 else {}
        slot = (d.get("direct") or [{}, {}])[1]
        periods = d.get("resume_periods", 0)
        lim = periods * 33
        chk("output latched by a route deadline", d["latched"] and d["latch_cause"] == 1,
            f"latched {d['latched']}, cause {violations.SUP_CAUSE.get(d['latch_cause'], d['latch_cause'])}")
        chk("route 0 (the hpc_loss reaction) missed its due", r0.get("fired", 0) >= 1,
            f"verdicts {r0.get('fired')}"
            + (f", first {r0['fire_verdict_us'] / 1000 - r0['fire_due_ms']:+.3f} ms after its due" if r0.get("fired") else ""))
        chk("the operator took the braking command over", slot.get("handover") == 1,
            f"handover {slot.get('handover')} at uptime {slot.get('handover_uptime_ms')} ms")
        chk("the direct path resumed the operator's slot", d.get("resumed_1") == 1,
            f"resumed at uptime {d.get('resume_uptime_ms_1')} ms, {d.get('resume_uptime_ms_1', 0) - slot.get('handover_uptime_ms', 0)} ms "
            f"after the handover")
        chk(f"after {periods} periods of silence (>= {lim} ms, at most a tick late)",
            lim <= d.get("resume_silent_ms_1", 0) <= lim + 2, f"silent {d.get('resume_silent_ms_1')} ms")
        chk("no route-3 miss", r3.get("fired", 0) == 0,
            f"route 3 arms {r3.get('arms')}, verdicts {r3.get('fired')}, met {d.get('floor_met')}, deferred "
            f"{d.get('floor_waits')}")
        r4 = d["route"][4] if len(d["route"]) > 4 else {}
        chk("no route-4 miss (island phase16: the response check met)", r4.get("fired", 0) == 0,
            f"route 4 arms {r4.get('arms')}, verdicts {r4.get('fired')}, met {d.get('response_met')}, deferred "
            f"{d.get('response_waits')}, no reference {d.get('response_unref')}")
        chk("no vehicle-side fault", not d["vehicle_fault"], f"vehicle_fault {d['vehicle_fault']}")
        chk("route-3 dues judged on fresh kinematic_state", d["stale_at_due"] == 0, f"stale_at_due {d['stale_at_due']}")
    chk("the stall in the trace (SUPERVISOR_INJECT 0xfffffff9)", t is not None,
        "-" if t is None else f"v {'-' if v_at is None else f'{v_at:.2f}'} m/s then")
    chk("SUPERVISOR_RESUME (slot 1) after it", t_rs is not None,
        "-" if t_rs is None else f"{ms(t, t_rs):.2f} ms after the stall")
    after = [c for c in cmds if t is not None and c > t and (stop is None or c <= stop)]
    before = [c for c in cmds if t is not None and c <= t]
    seq = before[-1:] + after
    gaps = [(b - a) / 1e6 for a, b in zip(seq, seq[1:])]
    chk("the island's braking command reaches the vehicle after the stall", len(after) > 0,
        f"{len(after)} commands from the stall to standstill; longest gap {max(gaps) if gaps else 0:.1f} ms")
    chk("its longest gap stays within the resume span + two periods", bool(gaps) and max(gaps) <= 99 + 2 * 33.34 + 20,
        f"longest {max(gaps) if gaps else 0:.1f} ms (bound {99 + 2 * 33.34 + 20:.1f}, the probe's host clock)")
    chk("standstill", stop is not None,
        "never" if stop is None else f"{ms(t, stop):.0f} ms after the stall, {ms(t_rs, stop) or 0:.0f} ms after the resume")
    ok = all(c[1] for c in out)
    print("floor stall-after: record (island_supervisor_record over SWD) and trace")
    for what, good, detail in out:
        print(f"  {'PASS' if good else 'FAIL'} {what}: {detail}")
    f = lambda v: "-" if v is None else f"{v:.2f}"  # noqa: E731
    print(f"FLOOR stall-after: {'PASS' if ok else 'FAIL'}; stall -> resume {f(ms(t, t_rs))} ms (record: silent "
          f"{d.get('resume_silent_ms_1', '-')} ms), resume -> standstill {f(ms(t_rs, stop))} ms, longest command gap "
          f"{f(max(gaps) if gaps else None)} ms, vehicle_fault {d.get('vehicle_fault', '-')}")
    return 0 if ok else 1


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
    wire, wv = hold_wire(run_dir) if kind == "hold" else ([], {})
    trc = trc + wire + (image_miss(run_dir) if kind == "stall-now" else [])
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
              f"{num('due2_to_vehicle_fault')} ms, vehicle fault -> MRM_FAILED on the wire "
              f"{'-' if wv.get('fault_to_failed') is None else format(wv['fault_to_failed'], '.1f')} ms, braking "
              f"commands in the second after {wv.get('cmds_1s', '-')}")
    else:
        print(head + f", direct command -> standstill {num('direct_to_standstill')} ms, last sample -> "
              f"standstill {num('base_to_standstill')} ms")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
