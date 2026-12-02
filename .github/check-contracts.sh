#!/usr/bin/env bash
# `play_launch check` on every evaluation contract in this repository, each
# against the verdict it is MEANT to give. Run by .github/workflows/check.yml;
# runs the same way locally:
#
#   just eval::contract-check                   # the pinned wheel, in build/l3-ci
#   PLAY_LAUNCH=/path/to/play_launch .github/check-contracts.sh
#
# The expectations below are the PINNED release's verdicts (check.yml,
# PLAY_LAUNCH_VERSION). A source-built play_launch that calls itself the same
# version can disagree, so run it with the pin.
#
# A contract is `<stem>.contract.yaml`, the provider sidecar of
# `<stem>.launch.xml` beside it. Build trees, third-party (the island's own
# contracts are checked by its CI) and experiments are not searched. Exit 0
# when every verdict matches its expectation. The launch files read the
# island's parameter files from third-party/safety-island/src, so the
# submodule must be checked out.
#
# Moved here from the island repo's EXPECT_EVAL list (its phase 14 P2).
set -u
cd "$(dirname "$0")/.."
PL="${PLAY_LAUNCH:-play_launch}"

# Expected verdict per contract stem, as "<exit>:<rule id>"; anything not
# listed must pass (0). An exit-1 row passes only when the output names its
# rule as `error[<rule>]`: a contract can exit 1 for another reason, and a
# play_launch too old to parse it exits 1 with `error[manifest-parse]`, which
# is never an expected verdict (phase9-W22, DX 2.4). A rule ending in `!`
# must be the ONLY error the output names (phase10-B5).
# EVALUATION
declare -A EXPECT_EVAL=(
    # play_launch 0.24.0 (rlm v0.3.3, phase 98) names the rules in the
    # standards' words: ladder-rung-budget is degradation-level-budget,
    # ladder-unterminated is fallback-without-mrc. play_launch 0.25.0 (rlm
    # v0.3.8): a time limit is not a budget, so fault-reaction-budget is
    # fault-reaction-time and degradation-level-budget is
    # degradation-level-time.
    # docs/demo-l4/run.sh: each "B" run is a one-number change that the
    # checker must REJECT. A pass here would be the regression.
    [docs/demo-l4/stage0-interface-broken]=1:rate-hierarchy
    [docs/demo-l4/l4_current]=1:fault-reaction-time         # 500 ms watchdog
    [docs/demo-l4/stage2-noFloor]=1:fallback-without-mrc
    [docs/demo-l4/stage2-rungBudget]=1:degradation-level-time
    # phase8-W6's one-line variants of the takeover contract: each must
    # fail its comfortable-stop rung and nothing else (demo/l3/contracts/
    # README.md). The base contract and the island's own contract pass
    # since play_launch 0.13.0 (phases 82-84: the service-edge walk, the
    # takeover keys, window-expiry).
    # play_launch 0.21.0: 65kmh also fails supervised-fit on hpc_loss (the
    # floor's overrun at 18.06 m/s, 17674.33 ms of 10 s), README.md.
    [demo/l3/contracts/l3_takeover_window20]=1:degradation-level-time     # 31719.67 ms
    [demo/l3/contracts/l3_takeover_65kmh]=1:degradation-level-time        # 31449.67 ms
    # phase10-B5: the same two one-line variants of the island's OWN
    # contract (docs/island-variants/), whose detection (100 ms) and
    # comfortable-stop route (149 ms) are the island's, not the composed
    # demo's; the 20 s one raises takeover_request_timeout with it, so the
    # comfortable-stop rung is the only error.
    [docs/island-variants/safety_island_window20]=1:degradation-level-time!  # 31393.67 ms
    # phase10-G4: regenerated from the island contract as it is now (the
    # supervised floor and its response check, phase 15/16, and `resume:`),
    # the 65 km/h one also fails supervised-fit on hpc_loss, as the L3
    # variant does since play_launch 0.21.0: at 18.06 m/s the floor's
    # overrun rows (its own settle twice) do not fit 10 s. The speed bound
    # speaking; its comfortable-stop rung still fails as before.
    [docs/island-variants/safety_island_65kmh]=1:degradation-level-time        # 31123.67 ms
)

[ -f third-party/safety-island/src/safety_island_bringup/package.xml ] || {
    echo "third-party/safety-island is not checked out: git submodule update --init third-party/safety-island" >&2; exit 2; }

contracts() {
    find . \( -path ./third-party -o -path './build*' -o -path ./experiments \
              -o -path ./play_log -o -path ./.git \) -prune \
          -o -name '*.contract.yaml' -print
}

echo "play_launch: $(command -v "$PL") ($("$PL" --version 2>/dev/null)); contracts: evaluation"
fail=0 n=0
while read -r c; do
    [ -n "$c" ] || continue
    stem="${c%.contract.yaml}"; stem="${stem#./}"
    launch="$stem.launch.xml"
    spec="${EXPECT_EVAL[$stem]:-0}"
    want="${spec%%:*}" rule=""
    [ "$spec" != "$want" ] && rule="${spec#*:}"
    only=0; [ "${rule%!}" != "$rule" ] && { only=1; rule="${rule%!}"; }
    n=$((n + 1))
    if [ ! -f "$launch" ]; then
        echo "FAIL $stem: no $launch beside the contract"; fail=1; continue
    fi
    # --locked (phase10-A3): an extension other than the one the rlm.lock
    # beside the contract pins is `error[lock-mismatch]` (demo/l3/contracts
    # and docs/island-variants carry one; a contract with no `use:` needs
    # none); --strict (phase10-A2): an undecided worst-case claim is an error.
    out="$(timeout 120 "$PL" check --locked --strict "$launch" 2>&1)"; got=$?
    out="$(printf '%s\n' "$out" | sed 's/\x1b\[[0-9;]*m//g')"
    summary="$(printf '%s\n' "$out" | grep -E 'manifest\(s\) checked' | tail -1)"
    why=""
    if printf '%s\n' "$out" | grep -qF 'error[manifest-parse]'; then
        why="the contract did not parse (error[manifest-parse]): play_launch too old for its grammar?"
    elif [ "$got" != "$want" ]; then
        why="exit $got, expected $want"
    elif [ -n "$rule" ] && ! printf '%s\n' "$out" | grep -qF "error[$rule]"; then
        why="exit $got as expected, but no error[$rule] in the output"
    elif [ "$only" = 1 ]; then
        others="$(printf '%s\n' "$out" | grep -oE 'error\[[a-z0-9-]+\]' | sort -u | grep -vxF "error[$rule]" | paste -sd' ' -)"
        [ -z "$others" ] || why="error[$rule] as expected, but also $others"
    fi
    if [ -z "$why" ]; then
        echo "ok   $stem (exit $got${rule:+, error[$rule]}) $summary"
    else
        echo "FAIL $stem: $why $summary"
        printf '%s\n' "$out" | grep -E 'error\[|warning\[' | head -20 | sed 's/^/     /'
        fail=1
    fi
done < <(contracts | sort)
[ "$n" -gt 0 ] || { echo "no contract found"; fail=1; }
echo "$n contract(s) checked; $([ $fail = 0 ] && echo 'every verdict as expected' || echo 'VERDICT MISMATCH')"
exit $fail
