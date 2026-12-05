# RTSS@Work 2026 demo and evaluation -- task runner. All recipes live in modules
# (just/*.just); `just` lists them, `just <module>` lists one module's.
#
#   just l3 <recipe>        the L3 takeover demo: container, router, island gateway, acts
#   just carla <recipe>     the CARLA demo: laptop (CARLA, acb) and Orin (Autoware) halves
#   just booth <recipe>     the booth: start/stop the whole demo across laptop, Orin, board
#   just eval <recipe>      contract check, selftest, trace provenance
#   just island <recipe>    the safety island's own recipes, run in the submodule
#
# Conventions for every module:
#   - `set default-list`: `just <module>` with no recipe lists the module's recipes; it
#     never runs the first one (`just booth` alone must not start an act).
#   - `set working-directory := '..'`: each module runs from the repo root.
#   - a comment line above each public recipe: it is the recipe's line in the list.
#   - helpers start with `_`, so the list leaves them out.
# The modules share just/common.just. docs/setup.md sets the hosts up; docs/usage.md runs the booth.

set default-list

mod l3 'just/l3.just'
mod carla 'just/carla.just'
mod booth 'just/booth.just'
mod eval 'just/eval.just'
mod? island 'third-party/safety-island/justfile'
