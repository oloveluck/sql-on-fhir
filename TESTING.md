# Testing sql-on-fhir

This needs Racket and a source checkout.

## Results

| Suite | What it checks | Result |
|---|---|---|
| The shared SQL on FHIR test suite (from FHIR/sql-on-fhir.js, `tests/vendor/sql-on-fhir-tests`) | each test's view over its resources gives its expected rows (as a multiset, columns in order where the test says so); a view the test calls invalid is rejected | 144/144 |
| The IG's own example views (`tests/tck-test.rkt`) | the ten ViewDefinitions the package publishes as examples are each accepted as published (they carry R6's `resourceDefinition`); what `$sql-run` holds a view to (required elements, required bindings, the definition's constraints) refuses none of the 133 views the suite runs | 10/10, 133/133 |
| The definition's rules (`definition.rkt`'s tests) | the constraints the IG's StructureDefinition states (`sql-name`, `sql-expressions`), read from it and evaluated as FHIRPath on the view; required elements; `resourceDefinition` | passes |
| The operations (`operations.rkt`'s tests) | `$sql-run` and `$sql-export` by their OperationDefinitions: the three ways to name a view, `patient`, `group`, `_since` (as instants), `_limit`, `header`, the formats; a SQLQuery or a SQLView as the subject; what is refused (`parameters` with a ViewDefinition, `_format=fhir` in an export, an unresolvable patient or group, two outputs of one name) and what is `not-supported` (`source`, Parquet) | passes |
| The source language (`tests/language-test.rkt`; `compile.rkt`, `decompile.rkt`, `parser/lexer.rkt`, `sof.rkt`) | `LANGUAGE.md` against the code: its grammar is `parser/grammar.rkt`'s rule for rule, its keywords and constant types the lexer's and the compiler's (and the IG's), each of its 13 examples compiles to the JSON beside it and is a view, each error example gives the message shown, its table names every element of the IG's ViewDefinition. And the law it states — a view decompiled and compiled again is the same view, and is written the same way again — over the shared suite's 144 views and the IG's 10 examples (148 come back unchanged, every valid one among them; 5 have no text and 1 is refused, all six views the suite expects to fail), the document's examples, and 600 views grown at random from every shape a select takes | passes |
| Queries and SQL views (`script.rkt`, `library.rkt`, `query.rkt`, `annotations.rkt`, `sources.rkt`, `operations.rkt`; `tests/language-test.rkt`, `tests/cli-test.rkt`) | a `.sql` file compiled to the IG's resources without running anything: a query to its SQLQuery, `CREATE VIEW` to a SQLView, `fhir.<Type> alias` to a ViewDefinition derived for the paths the SQL reads; LANGUAGE.md's section-11 examples compile to what is shown beside them; a Library written back as SQL compiles to the same Library (a query but for its SQL text, which the IG defines as the file), over 400 Libraries grown at random; the IG's five example Libraries read as data and written back are themselves; the IG's annotated `.sql` example is built into the Library it publishes; a query runs over the tables it names (dependencies resolved by the IG's algorithm, parameters bound, `_limit`); its problems are at their line and column | passes |
| The grammar in its three forms (`tests/grammar-test.rkt`, `tests/antlr-test.rkt`) | the hand-written parser against the parser brag builds from `parser/grammar.rkt`: the same tree or the same refused token on 7,085 texts and on every sequence of up to three tokens of the 37 kinds (52,060); ANTLR 4.13.2's lexer and parser over `parser/SqlOnFhir.g4`: the same tokens on 8,556 texts, the same nesting on the 2,147 read and the same refused token on the other 4,938 (run where `SQL_ON_FHIR_ANTLR` names the jar) | passes |
| Value sets and concept maps as tables (`terminology.rkt`, `query.rkt`, `operations.rkt`, `tests/cli-test.rkt`) | the standard's draft 3.1.0-draft, "Terminology in SQL": its two worked examples give the rows its page shows; a member or a mapping is one row; content that cannot be told whole (a page of an expansion, codes that are not here, a conditional mapping) is refused before any SQL; an operation answers `not-found` or `processing` as the draft says. The shared suite has no test of it | passes |
| Spec driven (`tests/spec-driven-test.rkt`) | the modules that implement what the IG states name its urls and codes through the generated modules (`guide/`) and type none as text | passes |
| The feature list (`tests/features-test.rkt`, and each module's own tests) | `features.rkt`, the one table of what the package does, against what it lists: every element of the IG's ViewDefinition, every parameter of its two OperationDefinitions and every output format code is a row and no row names one the IG lacks; every definition a row points to is in its file; the elements the engine reads, the inputs the operations read, the engine's functions, the formats written, the inputs refused, the commands and `(require sql-on-fhir)`'s exports are the rows that say so; every file of the shared suite is some row's | passes |
| The guide (`tests/guide-test.rkt`) | every view in guide.md parses strictly; the worked example and cheat sheet give the rows the text states; the common problems behave as written | passes |
| The command line (`tests/cli-test.rkt`) | `raco sql-on-fhir run` in a process of its own: a view missing a required element or breaking a rule of the definition, a path that is not FHIRPath, R4 data read with `--fhir-version 4.0.1`, the warning for a path to an element the version lacks, for a view with no `status`, for a view whose `fhirVersion` is not the version read, and for data the view reads that the read left out (an element the version lacks, a value that is not valid FHIR) and none for data it does not read, a `#lang sql-on-fhir` file that does not compile — the text on stdout and stderr and the exit status | passes |
| What the read left out (`unread.rkt`'s tests) | a view's paths as the elements they walk (functions left out, `ofType` narrowing a choice, columns under their `forEach`); which dropped values concern which paths; the sentences, counted over the resources. Over the shared suite's 133 running views it says nothing | passes |
| The manual (`tests/docs-test.rkt`) | scribblings/sql-on-fhir.scrbl renders with no broken reference to its own sections or bindings | passes |
| The generated model | the files under `model/` and `guide/` equal a fresh generation from `spec/` | `raco sql-on-fhir check` |

## Where the model and the suite come from

| What | From | How |
|---|---|---|
| the model (`ViewDefinition`, `#lang sql-on-fhir`, required-binding checks) | `spec/hl7.fhir.uv.sql-on-fhir.tgz`: 3.0.0-ballot, published to the FHIR registry from HL7's [FHIR/sql-on-fhir-v2](https://github.com/FHIR/sql-on-fhir-v2) | generated by the fhir package's codegen (`target.rkt`) |
| the operations' definitions (`$sql-run`, `$sql-export`) | the same package's OperationDefinitions | generated as data (`model/operations.rkt`) |
| the test suite | the shared suite from [FHIR/sql-on-fhir.js](https://github.com/FHIR/sql-on-fhir.js), at the commit in its `SOURCE.txt` | vendored verbatim |

The vendored copies are byte-identical to what `raco sql-on-fhir fetch` pulls.

## Running them

```sh
raco test .                     # unit tests and the shared suite
raco sql-on-fhir features       # what the package does, as a list (features.rkt)
raco sql-on-fhir compile v.sof  # source text to ViewDefinitions; decompile goes back
raco sql-on-fhir tck [-v]       # the shared suite with its report (floor 144)
raco sql-on-fhir check          # the generated model is up to date with spec/
raco sql-on-fhir regen          # regenerate the model
raco sql-on-fhir fetch [--version V] [--tests-commit SHA]   # pull the IG package and the suite again
```
