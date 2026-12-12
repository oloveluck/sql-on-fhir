# Experiments on running views

Ideas from programming-language implementation applied to the view engine, each stated as a
hypothesis, measured, and kept here whether it won or lost (fhirpath's EXPERIMENTS.md is the model).
The first is the Core IR's phase 3 (the fhir repository's `docs/core-ir.md`): a view lowered to a
`row-program` and run by back ends of the IR.

## Where a view's time goes (2026-12-10, before any change)

Measured first, as the brief for phase 3 asked: if FHIRPath and the row loops were a small share of
a view's time there would be little for a row-program to win. One machine, the engine as it was
(FHIRPath's default already ir-closure with its four passes on every path), the data read as R4.
CPU time outside collection; a profile of the same runs (Racket's sampling profiler, 1 ms).

| view (resources) | reading JSON text | first run (lazy reads + evaluation) | run again (nodes read) | FHIRPath's share of that | `view-rows` | with a read log | csv | ndjson |
|---|---|---|---|---|---|---|---|---|
| eCQM patients (76) | 0.8 ms | 1.9 | 0.86 | 78% | 1.96 | 2.86 | 0.18 | 0.34 |
| eCQM observations (47) | 0.38 | 1.2 | 0.78 | 84% | 1.34 | 1.58 | 0.10 | 0.46 |
| eCQM encounters (86) | 1.0 | 1.88 | 1.0 | 75% | 1.84 | 2.62 | 0.12 | 0.54 |
| US Core Observations x20, a wide view (2,780) | 198 | 63 | 38 | 79% | 57.5 | 79.5 | 16.5 | 29.5 |

What that says:
- **A command over files is reading JSON text** (198 ms of ~310 for the wide view): the IR cannot
  touch it.
- **Of a run in memory, reading the nodes is about 40%** (a lenient node reads a field when a path
  first asks for it: 63 ms the first run, 38 ms again), FHIRPath's evaluation about 45%, and what is
  the engine's own — the select items' loops, the product of their row-sets, building rows, the call
  of each path (an environment, `%rowIndex` put into the constants, the static verdict looked up) —
  about 15% (the profile of the wide view, run again: `eval-expr` 11.6% self, `product` 7.3%,
  `item-rows` 5.5%).
- **One function was a third of FHIRPath's share**: `getReferenceKey(Patient)`, which view.rkt
  rewrites into `where(reference.matches('^Patient/[^/]+$')).reference.replaceMatches('^[^/]+/','')`.
  Its two regular expressions (Racket's `regexp-replace*` alone is 465 ns for a trivial match) were
  30% of the wide view (`str3` 14%, `str2` 13.6%, `compile-pattern` 6%); a two-column view of `id` and
  `subject.getReferenceKey(Patient)` over 2,780 Observations took 7.7 ms where `subject.reference`
  took 2.6.
- The read log costs 30-40% of a run (`node-drops` asked of every node afterwards), and the output
  formats 30-50%: not the IR's either.

So a row-program could win the engine's own 15% and whatever the paths' calls cost beyond their
evaluation; the one large thing was getReferenceKey. Built for that measurement: the lowering and
two back ends (they cost nothing where they do not win), and one row pass, `refkey`.

## The benchmark

**`tests/bench.rkt`** — read as R4, `eval-view` over nodes read anew for every pass (reading is part
of a view's cost):
- **ecqm**: five views over the cql package's eCQM test data (262 resources), ten times a pass;
- **wide**: two wide views over US Core's examples twenty times (4,600 resources);
- **suite**: every view of the shared suite over its own resources (small inputs: a view's own
  compiling shows here), five times a pass.
Arms are switched in one build (`BENCH_ARMS`: `engine`, `ir`, `ir/none`, `tree`, or
`<engine|ir|tree>:<FHIRPath passes>:<row passes>`); rounds alternate their order; each workload
reports the least and the median CPU time outside collection; every pass's row count is a checksum
every arm must give. `BENCH_NEW_VIEWS=1` reads each view anew for every pass too, as `view-rows`
does: the IR's route keeps a view node's compiled program with the node, so with the same node it
does not compile the view again.

## Results (2026-12-10)

25 rounds, the eleven arms alternated in one process each round, least CPU time outside collection
a pass (median beside it). The machine was SHARED: other agents were building and testing in the
same checkouts, load average 2.5 to 3.3 on four cores before and after; differences of a millisecond
or two are noise. Every arm gave every workload's checksum. `ir` is the closure back end with
FHIRPath's four passes and the row pass `refkey`; `ir:-:-` neither; `ir:<p>:-` one FHIRPath pass
alone; `ir:-:refkey` the row pass alone; `tree` the reference back end with the defaults.

The same view nodes every pass (what a program that keeps its ViewDefinition does):

| arm | ecqm | wide | suite |
|---|---|---|---|
| engine | 41 ms (44) | 55 (59) | 19 (21) |
| engine, FHIRPath passes off | 40 (45) | 55 (59) | 19 (21) |
| ir | **32** (35) | **44** (48) | **12** (14) |
| ir, no passes | 37 (40) | 50 (55) | 12 (13) |
| ir, FHIRPath passes only | 39 (42) | 51 (54) | 12 (13) |
| ir, refkey only | 31 (35) | 45 (49) | 12 (13) |
| ir, types only | 35 (41) | 50 (54) | 12 (13) |
| ir, fold only | 35 (39) | 51 (55) | 12 (14) |
| ir, scopes only | 34 (39) | 48 (54) | 12 (13) |
| ir, fuse only | 34 (39) | 48 (55) | 12 (13) |
| tree | 34 (40) | 52 (57) | 13 (14) |

Each view read anew every pass (`BENCH_NEW_VIEWS=1`, what `view-rows` over a file does):

| arm | ecqm | wide | suite |
|---|---|---|---|
| engine | 39 (41) | 54 (58) | 18 (21) |
| engine, FHIRPath passes off | 38 (42) | 53 (58) | 18 (20) |
| ir | 37 (41) | **44** (49) | 43 (46) |
| ir, no passes | 40 (44) | 51 (55) | 36 (38) |
| ir, FHIRPath passes only | 40 (43) | 50 (55) | 36 (38) |
| ir, refkey only | 38 (41) | 46 (49) | 43 (46) |
| ir, types / fold / scopes / fuse only | 39 / 40 / 39 / 39 | 51 / 51 / 50 / 50 | 36 / 34 / 35 / 34 |
| tree | 41 (46) | 52 (58) | 39 (43) |

What that says:
- **The row pass is the gain.** `refkey` takes the views that call getReferenceKey from ~37 to ~31 ms
  (eCQM) and ~50 to ~45 (wide): with it the IR route is ~20% faster than the engine on both, with
  the same nodes; with new nodes 5% (eCQM) and 19% (wide).
- **FHIRPath's passes do not matter here**, on either route (engine with them and without: level;
  each alone on the IR: within the noise of none). A view's paths are short navigations, which the
  passes leave as they are.
- **The engine's own share is what the row-program wins without the pass**: ~10% (37 against 41,
  50 against 55), the ~15% the profile showed less what the back end itself costs; on the suite's
  tiny inputs, where a view's own calls are most of a run, 12 against 19.
- **A view compiled anew costs more on the IR route**: lowering, verifying and staging, ~25 µs a
  view without the row pass and ~35 µs with it (the suite's 144 views five times: 36 and 43 ms
  against the engine's 18). It pays for itself after a few hundred resources; the suite's views
  have a handful each.
- `tree` (the reference) is within 10% of the closure back end: the closure staging buys little,
  since a view's time is in FHIRPath and reading, which both back ends share.

## Not built, with the reason

- **Streaming a product's rows to the sink.** A select's row-sets are combined only after each is
  computed, as the engine does: one of them may raise, and the error rule says the view raises
  and gives no row. Streaming would push the rows of the parts before the raising one. Measured:
  the product is 7% of the wide view, so the saving would be a few percent at most.
- **Hoisting a where, or computing a column once per focus.** Both are already so in the engine's
  plan and in the lowering: a where is asked once per resource, a column once per item of its
  forEach.
- **Skipping a forEach whose path the resource lacks** (fhirpath's Need analysis): the navigation
  it would save is one field look-up on a lazy node.
- **The `ast-of` memo is an engine change**, not the IR's: the engine rewrote each path's text into
  an AST every time a view was compiled; it is remembered by the text now (bounded at 4,096), and
  both routes benefit. The engine arms above include it.

## The default, behind a tier (2026-12-12)

The owner asked for the route to be the default. Measured before flipping, a process that takes
the route pays two fixed costs the per-resource saving (3 to 4 µs) has to earn back:

| cost | size | earned back after |
|---|---|---|
| the route's modules and FHIRPath's IR loaded (37 files, 2 MB of code; with the collection it triggers) | 60–100 ms a process | some 20,000 resources if nothing else has loaded FHIRPath's IR; about 1,000 once FHIRPath's own tier has (then it is 4 ms) |
| a view node's program made (lowered 9 µs, verified 9 µs, staged at its first run) | ~35 µs over the engine's plan | about ten resources |

Flipped outright: `raco sql-on-fhir tck` 605 -> 792 ms, one view over 267 files 928 -> 1,051 ms.
So `eval-view` is tiered by two numbers, one for each cost: the engine for a process's first 1,000
resources (`SQL_ON_FHIR_COMPILE_AFTER`; by then FHIRPath's own tier has nearly always loaded its
IR, which is most of the load), and after that the route for a call of 16 resources or more
(`current-view-least-call`), the engine for a smaller one. `SQL_ON_FHIR_ENGINE=engine|ir` name one
route.

| workload (tests/bench.rkt, least of 9 rounds) | engine | route at once | default |
|---|---|---|---|
| ecqm, the same view nodes | 37 ms | 26 | 27 |
| wide | 51 ms | 41 | 40 |
| suite (two or three resources a call), the same view nodes | 24 ms | 11 | 23 |
| suite, each view read anew (`BENCH_NEW_VIEWS=1`) | 23 ms | 46 | 25 |
| one `$sql-run` of a two-column view over three inline resources | 120 µs | 136–142 | 116–122 |

The first cut had the first number alone, and the fourth row was 47 ms by default: in a process
past the budget, a view read anew for each small call paid 34 µs for a program it used once
(`$sql-run` reads its view at every call: 15 to 20% of such a call). With the second number small
calls stay the engine's. What that gives up is the third row's 11 ms: a node its caller KEEPS and
asks of a few resources at a time would be twice as fast by the route. Telling the two apart needs
a count per node; no caller in the family keeps a node for small calls, so it is not built.

Whole commands (CPU, least of fifteen alternating runs; default / engine / at once): the suite
598 / 600 / 784 ms; a view over 267 files 952 / 925 / 1,045 ms (with the switch never taken: 907,
so the 27 ms is noise); over 2,120 files 1,185 / 1,200 / 1,215 ms.
