# CLAUDE.md — sql-on-fhir

Part of the fhir family (conventions, HTDP style and the package map live in the main `fhir` repo's
CLAUDE.md). Collection `sql-on-fhir`; `raco sql-on-fhir`.

- **The source language** (2026-11-24; `LANGUAGE.md` is its definition). The owner: "I also want the
  lang to have a source text form for creating things like view definitions. The view definition
  json is the intermediate form and it should look like a sql dialect that includes fhirpath and
  allows for sof files. This should be clearly specified in this repo." So: `.sof` files hold
  statements — `[CREATE VIEW name WITH (element = json, …) AS] [DECLARE c [type] = v, …] SELECT
  items FROM Resource [WHERE p AND p]` — each compiling to ONE ViewDefinition. Three rules carry it:
  keywords are in CAPITALS (FHIRPath's own words are lower case, so `value as Quantity AS q` has no
  ambiguity and a path needs no parsing by us); between keywords stands FHIRPath as it is (a bare
  path is its tokens' text, comments out, a line break one space; `"…"` holds one verbatim); text
  and resource say the same both ways (the LAW: `(sof->views (view->sof v)) = (list v)`).
  - `parser/lexer.rkt` (hand-written `tokenize`: a Tok keeps its offsets, line, column and the gap
    before it, so a path is rebuilt from its tokens — `path-text`; a keyword after `.` or `%` is a
    word), `parser/grammar.rkt` (brag, THE grammar: LANGUAGE.md prints its rules with the `/` cuts
    removed, and the test holds the two equal — there is no second parser to keep in step; views
    are small, brag's speed does not matter here), `compile.rkt` (`compile-sof`: tree -> JSON, each
    statement with the loc of its first token; pure — no model loaded), `decompile.rkt`
    (`view->sof`: one canonical layout; every choice decided by what compiles back — `bare-path?`
    re-lexes), `sof.rkt` (`read-sof`: compiled AND held to `read-view` and the engine's static
    refusals, problems at the statement; `source-text?`: a file's first character tells JSON `{`
    and forms `(` from text).
  - The order rule, which is what makes the mapping one to one (LANGUAGE.md 5.4): the items of a
    SELECT are the table's columns in the order written; leading columns are the select's own
    `column`, each `(SELECT …)` an entry of `select`, a run of columns AFTER a parenthesised item a
    nested select of those columns alone, a `(… UNION ALL …)` group the `unionAll` and last. The
    outermost SELECT is a pseudo-select whose parts are the view's `select` list. The decompiler
    parenthesises a columns-only select exactly when it would otherwise merge with the run before.
  - `#lang sql-on-fhir` (lang/reader.rkt) reads text, or — beginning with `(` — the generated
    forms as before; a text module provides the same `resources`/`->nodes`/`->json`
    (lang/text-module.rkt). `raco sql-on-fhir run x.sof`, `compile x.sof [-o dir]`, `decompile
    v.json…`. workspace.rkt reads source text (an ad-hoc `query("view", "SELECT …")`, a `.sof`
    file: every statement an artifact, `run` the first); fhir's `workspace-language-of` maps
    `.sof`, fhir-mcp's `view-facts` reads a `.sof` file's name and type through `sof->views`.
  - Held (`tests/language-test.rkt`): the document's grammar = grammar.rkt; its keywords and
    constant types = the lexer's and compiler's = the IG's value[x] types; its 13 examples compile
    to the JSON beside them; its error examples give their messages; its element table covers the
    IG's ViewDefinition (through features.rkt's `view` rows). The law over the suite's 144 views
    and the IG's 10 (148 unchanged, every valid one; 5 unwritable, 1 refused: all expectError
    views), the document's examples, and 600 random views. A planted bug (OR NULL compiled as
    forEach) fails four of its cases.
  - Cannot say, refused by name (`exn:fail:unwritable`): id/extension/modifierExtension below the
    top level, an empty list, a one-branch unionAll, a constant without exactly one value.
  - No behaviour of the JSON route changed: 144/144, every earlier test as it was; tests 1,297 -> 1,582.
  - Not done: a `.sof` file of several views is one table in a workspace (its first); a stored
    ViewDefinition is not yet handed back as `.sof` by fhir-mcp's edit/export (`view->sof` is
    there for it); the Provenance content type of a `.sof` source is still `application/json`.
- **The grammar, formally: the tokens as data, and an ANTLR file** (2026-12-07). The owner: "i would
  like the grammar more formally defined. Maybe with brag and as an altlr file?" The brag grammar
  (`parser/grammar.rkt`) was already the parser's definition; the tokens were a hand-written
  tokenizer and a table of prose. Now ONE grammar in three forms, each held to the others:
  - `parser/lexical.rkt` — the tokens as regular expressions in DATA (`rules`, `fragments`: a Re is a
    string, a fragment's name, `(any Item…)`, `(not Item…)`, `(seq …)`, `(alt …)`, `(star r)`,
    `(plus r)`, `(opt r)`), read as ANTLR reads lexer rules (the longest match; of two rules matching
    the same text, the earlier; `skip` rules; text no rule matches is an error). `reference-tokens`
    is that reading as a tokenizer; `lexer-rules-text` prints the rules in ANTLR's notation
    (LANGUAGE.md 3.4 prints the same lines). `UNCLOSED_COMMENT` is an error rule: without it the
    longest-match rule reads `a /* b` as `a`, `/`, `*`, `b`.
  - `parser/antlr.rkt` — `parser/SqlOnFhir.g4`, GENERATED (`racket parser/antlr.rkt`): grammar.rkt's
    rules by notation alone (`/` cuts dropped, `[x]` -> `x?`, `"x"` -> `'x'`, sof-file -> sofFile,
    EOF on the first rule) and lexical.rkt's rules after them. `antlr-reserved`: a rule may not be
    named by a word ANTLR keeps — the WITH rules were `options`/`option`, which ANTLR reads as the
    start of an options block; they are `elements`/`element` now (grammar.rkt, compile.rkt
    `elements-of`, LANGUAGE.md).
  - `parser/lexer.rkt` stays the tokenizer the parser uses (it keeps places and gaps and says what
    is wrong), held to `reference-tokens`.
  - **One token model.** A `.` or `%` and the word directly after it is ONE token, `MEMBER`
    (`.family`, `.TYPE`, `%NULL`): the tokenizer used to decide "a word after a dot is no keyword"
    by looking back, which no lexer rule can say. grammar.rkt: `ptok` takes MEMBER, `type : TYPE
    (WORD MEMBER* | STRING)`; compile.rkt refuses a `%` member in a type's name; decompile.rkt's
    `bare-path?` allows it. The one text read differently: a dotted type name with spaces around
    its dot (`TYPE Observation . referenceRange`) is no longer a type name.
  - **Held** (`tests/grammar-test.rkt`, `tests/grammar-corpus.rkt`): the kept `.g4` = what the two
    definitions make; LANGUAGE.md's ```antlr block = `lexer-rules-text`; the tokenizer =
    `reference-tokens` (types, texts, places, and the place of text that is no token) over 8,498
    texts — the document's statements, the suite's and the IG's views decompiled, 1,500 sentences
    derived at random from grammar.rkt's own rules (`sentence`: all read by the brag parser), 2,830
    of those with one token removed, doubled, swapped or replaced, 1,000 token soups, 3,000
    character soups. `tests/antlr-test.rkt` (run where `SQL_ON_FHIR_ANTLR` names
    antlr-4.13.2-complete.jar and java/javac are there; the docs workflow fetches the jar from
    Maven Central, pinned by SHA-256, and runs it): the ANTLR tool reads the file with `-Werror`
    and says nothing; its lexer gives the reference's tokens on all 8,498; of the 7,016 that are
    tokens throughout, its parser and brag's both read 2,119 — the rules nested the same way in
    every one (`brag-skeleton` against the tree `tests/antlr/Check.java` prints; the Java only
    calls and prints) — and both refuse 4,897. They agreed at the first run; two planted slips in
    the `.g4` (`OR NULL` -> `OR`, MEMBER without `%`) fail 570 checks.
  - features.rkt has two rows ("the tokens, formally", "the grammar for other tools"; a row's NAME
    may hold no word in capitals but a keyword — language-test). Suite 1,595 -> 1,672 tests,
    144/144. antlr.org is not reachable from a session (403); repo1.maven.org is. The ANTLR test
    takes about 70 s (brag over 7,000 texts is most of it).
  - **The forms are transformations of one another, and that is held** (2026-12-07, later; the
    owner: "The defined grammars should all be transformations of each other and that should be
    verified. They are meant to be equivalent."). The first cut generated the ANTLR file from the
    other two, one way, and compared texts. Now `parser/notation.rkt` holds ONE abstract Grammar
    (a Prod's Expr: a token's symbol, a mark's string, `(rule name)`, seq, alt, opt, star, plus,
    and brag's `(cut e)`) with a reader and a writer for each notation — `read-brag`/`write-brag`
    (grammar.rkt, and LANGUAGE.md's block, which is brag's notation without cuts),
    `read-antlr-parser`/`write-antlr-parser`; `uncut`; `camel`/`decamel` — and lexical.rkt reads
    ANTLR's lexer notation back (`antlr->re`, `read-lexer-rules`). antlr.rkt is built on them
    (its own ad hoc rewriting is gone) and has `read-antlr-grammar`: the `.g4` text back into the
    Grammar, the lexical rules and the fragments (a token no parser rule names is the error
    rule; the marks are the tokens the parser names by their own text). The one thing not
    carried between notations is brag's cut, which changes the tree and no sentence: equality is
    of the uncut grammars. `tests/grammar-test.rkt`, six laws: a reader undoes its writer (the
    grammar, 2,000 random grammars, 2,000 random token rules); each kept text is exactly what
    its writer writes; the three texts are one Grammar and the three statements of the tokens
    one set of rules; from any one text the other two are written as kept; the brag grammar
    written FROM the `.g4`, built as a parser at test time (`parser-from`: a `#lang brag` module
    in a temporary directory), reads and refuses the same 1,000 texts as the parser in use,
    with the same nesting; the hand tokenizer = the lexical rules over the corpus (8,556 texts)
    and over EVERY text of up to five characters of fifteen kinds of character (813,616).
    Regenerating the `.g4` through the new modules was byte-identical; two differences planted
    in it fail five of the tests. The corpus generator (`sentence`) walks the Grammar now, so
    the corpus's numbers moved (ANTLR: 8,556 texts, 7,085 tokens throughout, 2,147 read, 4,938
    refused). Still by test and not by construction: the hand tokenizer (it carries places,
    gaps and the wording of errors) — and, since the next entry, the hand parser, by the
    owner's decision: what runs is written by hand, what is published is shown equal to it.

  - **The parser that runs is written by hand; brag and ANTLR publish the grammar** (2026-12-07,
    later still; the owner: "I want the actual parse to be based on the hand written one for
    performance. Antlr and brag are means as ways to publish the grammar and should be shown as
    equivalent to the faster parser"). `parser/parse.rkt` (`parse-tokens`: tokens -> a Parsed |
    a Refused; `refusal-message`) is recursive descent, one function to a rule, each headed by
    the rule as grammar.rkt writes it; the grammar needs one token to choose and in three places
    two, so it never goes back, and the token it refuses is the first no statement could hold
    there. Its tree is the tree brag makes (cut tokens out, groups spliced), so compile.rkt's
    reading of it did not change; beside the tree it answers `starts` (each tree's first token,
    a cut one too: `start-of` in compile.rkt). compile.rkt no longer requires grammar.rkt or
    brag: grammar.rkt is loaded by the tests alone (it stays a `#lang brag` module, so `brag-lib`
    stays a dependency). The messages are the ones brag's errors were turned into (`unexpected
    word `x``, `the statement ends after `FROM``).
    - **Held** (`tests/grammar-test.rkt` law 5, `tests/grammar-corpus.rkt` `hand-outcome`,
      `brag-outcome`): the parser brag builds from grammar.rkt gives the same tree, token for
      token (Toks at the leaves), or refuses at the same token (the end of the text counted as
      one) — over the corpus's 7,085 texts that are tokens throughout (2,147 read, 4,938
      refused) and over EVERY sequence of up to three tokens of the 37 kinds (52,060 texts). They
      agreed at the first run; two slips planted in parse.rkt (a select's items not ended by
      UNION, a tag's parts swapped) fail three tests. `tests/antlr-test.rkt` compares ANTLR's
      parser with the parser in use (it was brag's), and now also WHERE each refuses
      (`tests/antlr/Check.java` prints the first syntax error's token): the same token on all
      4,938.
    - **Measured** (one machine): the document's and the suite's 166 statements (5,832 tokens),
      tokens to tree: 2.7 ms by hand, about 346 ms by brag (the tokenizer: 4.2 ms); `compile-sof`
      over the 5,556 corpus texts that lex 8.0 s -> 0.47 s. Loading `sql-on-fhir/compile` is the
      same 250 ms either way (fhirpath's parser is most of it): the gain is per statement.
    - **Found by it**: a problem said of a select that keeps no token (`(SELECT UNION ALL
      SELECT), (SELECT)`: brag's cuts leave `(select)` empty) crashed with `car` of nothing —
      47 of the corpus's texts; it is said at the `(` now. A column that says an option twice is
      said at the option's keyword (it was the token after it).
    - A change to the language is now made twice, in parse.rkt and in grammar.rkt (then
      `racket parser/antlr.rkt` and LANGUAGE.md's block); the tests fail until all agree.

- **Start at `features.rkt`** (2026-11-24; `raco sql-on-fhir features [<table>] [--json]` prints it).
  The owner: "It should be easier to see from the code all of the available features operations and
  things I can do in sql on fhir." It was not: the list was prose in two header comments and
  otherwise the clauses of `compile-select`, `rewrite-sof`, a `match` on the format and `input in
  "…"` calls. Now ONE table of 113 rows (116 since the grammar work) in twelve tables — a
  ViewDefinition's elements (`view`),
  what a path may call (`path`), each parameter the two operations take and answer (`sql-run`,
  `sql-run-answers`, `sql-export`, `sql-export-answers`), `refusals`, `warnings`, the command line
  (`run`), `racket`, `workspace`, `not-done`. A Feature is (area names state where suite what):
  state is `yes | partly | unused | refused | no | own`, `where` the file and definition to read,
  `suite` the shared suite's files. It has no dependency on the engine (cli.rkt requires it
  statically; its `usages` ARE the rows that are usage lines, `command-usages`).
  The table is an index and is held, both ways:
  - `tests/features-test.rkt` against the IG package (every element of the ViewDefinition's
    snapshot, every `in`/`out` parameter and part of the two OperationDefinitions, every code of
    OutputFormatCodes, each of the IG's StructureDefinitions by name: a row each, and no row the IG
    lacks — a regenerated newer IG fails here until a row says what is done with what is new),
    against the code (every `where` names a definition its file has; the element names view.rkt
    reads with `pstr`/`fld`/`flds`, the `value<Type>` keys of a constant, and the input names
    operations.rkt holds as strings are exactly the rows that say something is done), against
    `(require sql-on-fhir)`'s exports, and against the suite (every file is some row's);
  - each module's own tests against its rows, because the dispatch is now DATA there:
    view.rkt `sof-functions` (name -> SofRewrite: `resource-key`, `reference-key`; `rewrite-sof`
    looks a call up in it), operations.rkt `formats` (name, writer, export?), `unwritten-formats`
    and `refused-inputs` (name, OperationOutcome code, message; `refuse-unheld!` reads it),
    cli.rkt `handlers` (one to a usage line; `cmd-tck`, `cmd-features` are named now) and
    `fhir-versions`, definition.rkt's own constraints.
  Five planted mistakes (an element misspelt, a definition that is not there, an input marked
  unused that is read, a suite file that is not there, an export without a row) each fail it.
  `main.rkt` is new: `(require sql-on-fhir)` is the modules' exports in one require (not
  workspace.rkt's), its header the map of the package. No behaviour changed: the 144/144 and every
  earlier test are as they were; tests 295 -> 1,297 (most of the new ones are the list's checks, one
  per row and pointer). When adding a feature: its row first.
- **From the spec.** `target.rkt` is a fhir/codegen target over `spec/hl7.fhir.uv.sql-on-fhir.tgz`
  (whitelist ViewDefinition, delegating to the R6 tower, collection "sql-on-fhir"): `model/` is
  GENERATED — never edit it; `raco sql-on-fhir regen` writes it, `check` (and tests/tck-test.rkt)
  verifies it. That gives the typed ViewDefinition (strict `from-json` is the view validator),
  `#lang sql-on-fhir/model` (re-exported as `#lang sql-on-fhir`, lang/reader.rkt), the required-binding
  terminology, and the package's OperationDefinitions as data (`model/operations.rkt`).
- **view.rkt** — the evaluator: the typed view is COMPILED once (`compile-view`: a View of Sels,
  each an Iteration — #f | `each` | `repeat` —, Cols and Exprs; the data definition is at the top of
  the file) and the rows are a structural recursion over that (`sel-rows`, `item-rows`, `product`),
  constants as %externals, %rowIndex, getResourceKey/getReferenceKey as an AST rewrite, every path
  through the fhirpath engine. What is wrong with the view itself is an `exn:fail:view`, raised
  before any resource is read.
- **definition.rkt** — a view held to the IG's StructureDefinition (`read-view`: the strict parse,
  required elements, required bindings, the definition's own constraints as FHIRPath).
- **operations.rkt** — `$sql-run` / `$sql-export` as fhir/operation values on the generated
  definitions; data from `current-data-source`; `view-rows` for plain rows; the read log.
- **tests/** — harness.rkt runs one suite file (strict view parse = expectError, multiset row
  comparison, expectColumns order); run.rkt is `raco sql-on-fhir tck` with the floor; tck-test.rkt is
  what `raco test` runs. The suite is vendored verbatim (SOURCE.txt with the commit); `fetch` refreshes.
- **workspace.rkt** — the workspace support (fhir/lang/workspace): a ViewDefinition as JSON
  (`*.view.json`) is an artifact (url `<canonical>/ViewDefinition/<stem>` unless it has one), checked by
  the strict parse; `run` = its rows in column order; `explain` of a resource = the rows it alone
  produces, the rows without `where`, and each `where` clause alone. It also provides `guide`.
- **Docs for users and agents** (the family's pattern, see the main repo's CLAUDE.md): `guide.md` is
  the format for agents (cheat sheet, worked example, running it, common problems), provided by
  `workspace.rkt` as `guide` (fhir-mcp's `learn://sql-on-fhir`); `tests/guide-test.rkt` parses every
  ```view block strictly and checks the rows and problems the text states. `.claude/skills/sql-on-fhir`
  is the workflow without MCP (every command in it was run). `scribblings/sql-on-fhir.scrbl` is the
  manual; `tests/docs-test.rkt` renders it and fails on a broken reference to its own sections or
  bindings. Writing them fixed: `run` treated only `.rkt` files as modules (the manual's `.sof` file
  crashed reading JSON) — a file starting with `#lang` is one now, and a file that is not JSON is a
  one-line error; a view that fails on the data (a multi-valued column) escaped `$sql-run` as a raw
  exception (a stack trace at the CLI, a 500 over HTTP) — it is an OperationOutcome, `processing`.
  Then fixed (2026-11-09): a JSON view was not checked against its required bindings (`"status":
  "live"` ran; the `#lang` form refused it at compile time). The runtime schema carries no binding
  (only the form macros' field-specs do), so `operations.rkt`'s `typed-view` reads the required
  bindings from the IG's StructureDefinition snapshot in `spec/` (once, lazily) and checks each code
  against the generated terminology's expansion — all 144 suite views pass it.
- **Claude as the user** (2026-11-09; the main repo's CLAUDE.md): the workspace checks every column,
  forEach and where path against the view's resource (`path-problems`, FHIRPath's static pass after
  `rewrite-sof`; inside a forEach against the element it iterates; `repeat` left to run time) and
  reports an element the type lacks at its string in the file, with a suggestion. 0 of the 144 suite
  views are flagged; workspace.rkt's test pins two typos at their lines.
- **What the manual found** (2026-11-13; four defects a person met writing it, each with a test that
  fails without its fix — `tests/cli-test.rkt` runs `raco sql-on-fhir run` in a process of its own
  and compares stdout, stderr and the exit status):
  - **A required element left out is a view problem.** The strict parse (`from-json`) checks the
    elements that are THERE (names, shapes, list or scalar), never that a required one is: a view
    without `resource` reached `string->symbol` (`contract violation`, through `$sql-run` too), a
    column without `name` a stack trace. `required-problems` (since the pass below: definition.rkt's
    `definition-problems`) walks the view's JSON
    beside the IG's StructureDefinition snapshot (`definition-elements`, read from spec/ once and
    shared with the required bindings; a contentReference continues at the element it names — a
    nested select is a select —, a choice is there when a member is) and `typed-view` refuses with
    where it is missing and what it is (``select[0].column[2] has no `name` (the column's name in
    the table)``; `required-words`, else the definition's `short`). `eval-view` says a missing
    `resource` itself (the harness calls it directly: the suite's three such views expect an error).
  - **`status` is NOT held, on purpose** (`unheld-required`); since 2026-11-13 a view without it
    is told so (below). The definition says 1..1 and the
    `#lang` form requires it, but 33 of the 133 views the shared suite expects to RUN leave it out:
    requiring it in JSON would refuse views the standard's own suite runs. tck-test.rkt prints the
    count (when it reaches 0 the exception can go) and checks that `typed-view` refuses no view the
    suite runs (the harness parses views itself, so the 144/144 would not have shown it).
  - **`run --fhir-version 4.0.1|5.0.0|6.0.0`** (default 6.0.0, as before). The view model is built
    over R6 and a process holds one type per name, so cli.rkt no longer requires the engine
    statically: `cmd-run` loads the asked version's tower (`fhir/r4/schemas`, `fhir/r5/schemas`),
    pins it (`pin-registered-types!`, fhir/model/registry — what the fhir-mcp hub does), and only
    then loads `sql-on-fhir/operations` and a view written as a module (both bring the R6 model,
    which now adds ViewDefinition and replaces nothing). They are named by
    `define-runtime-module-path-index`, so a standalone build carries them (not built here).
    R4's `MedicationRequest.medicationCodeableConcept` reads; nothing in fhir/ changed.
  - **A path to an element the type lacks in the version read is said, at its place in the file.**
    workspace.rkt exports `path-problems`; the command line runs it on the view (JSON or module
    text) and prints each as `sql-on-fhir: warning: view.json:9:32: no element … (the data is read
    as FHIR R6; --fhir-version 4.0.1 reads it as R4)` on stderr — a view over no data, or a
    `forEach` over such an element (the engine tolerates it: repeat and forEach meet heterogeneous
    foci), printed an empty table and exit 0. When the run then fails on that very path, the
    positioned line is the error, said once. `path-problems` reports a bad `forEach` once: the
    columns inside it are no longer each blamed for it.
  - **A `#lang sql-on-fhir` file that does not compile** (or raises, or provides no view) is its
    message alone, exit 1 (`read-view`, `module-error-text`): `sql-on-fhir: bad.sof:3:2:
    ViewDefinition: unknown field ViewDefinition.selct` and the form's `at:`/`in:` lines, no
    `context...`. A position is kept only when it is in the user's file. The generated reader
    (`model/lang/reader.rkt`, from fhir's codegen) now reads forms as syntax (`read-syntax`; it used
    `read`, so a form error carried no position, or kit.rkt's own), so every form error has its line
    and column.
- **What was still silent, said** (2026-11-13; `tests/cli-test.rkt`, `tests/guide-test.rkt` and the
  modules' own tests; stdout and the exit status never change, `typed-view`/`$sql-run` accept what
  they accepted):
  - **No `status`** is a warning: `workspace.rkt`'s `status-problem` (a warning-severity diagnostic
    at the view's opening brace; `text-location` is the one line/column computation) among a
    workspace file's artifacts' problems, and `sql-on-fhir: warning: view.json:1:1: no `status`
    (the standard requires it: "draft", "active", "retired" or "unknown")` from `run` (JSON views;
    the `#lang` form cannot leave it out).
  - **Data the read left out, when the view reads it.** `operations.rkt` keeps a read log when one
    is set (`current-read-log`, `make-read-log`, `read-log-count`, `read-log-reads`): `typed-resource`
    counts every resource and keeps each whose lenient read dropped values (`lenient-drops`; a
    resource that does not read at all is 'unreadable). `unread.rkt` decides what concerns the view:
    `view-chains` turns every path (columns under their forEach, where clauses, the arguments of
    where/select/exists… under the element they test; `repeat`'s paths whole) into the elements it
    walks — a Chain of Steps `(name . variant)`, functions left out, `ofType(T)`/`as T` narrowing
    the last step to that choice member — and a drop is RELEVANT when its JSON path agrees with a
    chain step by step for as long as both go (`effectiveDateTime` for `effective.ofType(dateTime)`,
    not for `effective.ofType(Period).start`; `period.start` for `period.start` or `period`, not for
    `period.end`). `unread-notes` groups the relevant drops by element and kind — FHIRPath's static
    pass over the dropped path says whether the version read has the element (`no-element`: "which
    was not read: FHIR R6 has no such element", and, read as R6 only, "--fhir-version 4.0.1 reads the
    data as R4") or the value is not valid FHIR (`invalid`: the first value quoted, with the
    calendar's reason from `drops-message` or "a time needs a time zone") — one sentence each,
    counted over the resources, the first named. `workspace.rkt`'s `with-unread` runs a thunk under
    a log and returns the sentences: `raco sql-on-fhir run` prints them as warnings (not for an
    element a path warning already named: `unread-warnings`), a workspace run carries them as its
    summary's `unread`. Decided by measuring: over the eCQM patients read as R4, a view of
    Observation codes says nothing, one of `effective.ofType(dateTime)` says 12 of 47, one of
    Encounter `period.start` 65 of 86 (and nothing of `period.end`); over the shared suite's 133
    running views it says nothing.
  - Not done: `view-rows`/`$sql-run` return rows alone (a caller sets `current-read-log`); the
    value itself is never repaired.

- **Quality, performance and specification pass** (2026-11-13). Held to a dump of what the code
  gives over the shared suite's 144 views and the IG's ten examples (rows as evaluated, `view-rows`,
  `$sql-run` in four formats, path and status problems, chains, unread notes) and of the command
  line over five views on the 262 eCQM resources read as R4 and as R6: identical before and after
  but for the changes named here.
  - **The engine compiles a view once** (view.rkt). It parsed nothing twice (parse-fhirpath is
    memoised) but rewrote each path's AST for every cell, checked a `unionAll`'s branches at every
    focus, and — through `eval-fhirpath` — ran FHIRPath's static pass (`analyze`) for every cell of
    every resource: 25% of the engine's time. `compile-view` builds the View once; an Expr keeps
    the static pass's verdict per focus type (`static-problem`, a hasheq in the Expr) and
    `eval-expr` is `fp-eval` after it, so the answer per (path, type) is asked once and a tolerated
    "no element" (forEach, repeat over heterogeneous foci) costs nothing the second time.
    `product` is the one cartesian product (`product-rows` and `item-rows` each had it), `cell` the
    one rule for a column's value (`columns-row` and `null-row` each had it), `sel-names` the one
    reading of a select's columns (`view-columns` and `branch-columns`). Engine over the five eCQM
    views, x10: 130 -> 76 ms; `view-rows` over the 262 mixed resources: 12-16 -> 2-7 ms (below).
  - **Static refusals are static** (BEHAVIOUR): a path that is not FHIRPath, `unionAll` branches of
    different columns and a column name used twice (new: the definition says "The column names in
    the output must not have any duplicates") are `exn:fail:view`, whatever the data — over no data
    such a view printed an empty table. `$sql-run` answers them `invalid`, "not a valid
    ViewDefinition: …" (they were `processing`, or nothing); the workspace positions a path's
    syntax error at its string (`exn:fail:view-path`); the `#lang sql-on-fhir` reader
    (lang/reader.rkt, ours; the generated one is wrapped) parses every string of a `path`,
    `forEach`, `forEachOrNull` or `repeat` form when the file is read (`check-paths!`,
    `path-syntax-problem`), so `raco make` fails at the string.
  - **definition.rkt**: what operations.rkt held a view to, moved to a module of its own and
    completed. `children-by-parent` is the definition as a table of Childs (name, JSON key or
    choice prefix, where its own children are — a contentReference followed —, its constraints),
    built once: the walk split every path and scanned every element at every object (validation
    plus compile: 0.42 -> 0.26 ms a view). NEW (BEHAVIOUR): the definition's own constraints are
    held, read from the snapshot and evaluated as FHIRPath on the typed node (`own-constraints`,
    `broken?`: a plain false only): `sql-name` (the view's, a constant's, a column's name) and
    `sql-expressions` (at most one of forEach, forEachOrNull, repeat — the engine silently took
    repeat, else forEach). None of the suite's 133 running views breaks one (tck-test).
    R6's `resourceDefinition` beside `resourceType` (the marker of a resource that is not in the
    core specification) is accepted when it names the definition: ALL TEN example ViewDefinitions
    of the IG package were refused as published (`unknown field resourceDefinition`); tck-test
    now holds them.
  - **Operations by their definitions** (BEHAVIOUR; operations.rkt's tests): `group` is the
    resources of a Group's active members (it was ignored: every patient's rows came back); a
    `patient` or `group` that does not resolve is `invalid` (over inline `resource`s a patient
    filters by reference alone); `parameters` is `invalid` for a ViewDefinition, `source` and a
    Library subject `not-supported` (all three were ignored, a Library read as a broken view);
    `_since` compares instants (`changed-after?`: as text, 23:30-05:00 sorted before the next
    day's 00:00Z); `header: false` given in a Parameters resource is read (`header?`: see "found
    elsewhere"). `$sql-export`: `_format=fhir` is refused (it became NDJSON), `header` applies, a
    subject's `name` part names its output, two outputs of one name are refused, `_format` is
    echoed. A view reads the resources of its type only (`of-type`): inline resources of other
    types were each parsed, and counted in the read log ("1 of 262 Observation resources").
  - **`fhirVersion`** (BEHAVIOUR): a view that names the versions it is for, read as another, is a
    warning at `fhirVersion` (`version-problem`, workspace.rkt; the command line adds the option
    that reads it as one of them). It does not choose the version: the option and the workspace do.
  - unread.rkt's `view-chains` is a pure structural recursion (`ends` answers where the values
    sit AND what was read on the way; it `set!` an accumulator); tests/harness.rkt folds (two
    `set!`s) and owns `suite-files` (the directory filter was written three times); cli.rkt's
    `located` is the one `file:line:col: message` (two copies).
  - Decided, not done: a column's `type` is not checked or used to convert (the standard: an
    implementation "should report an error" on a mismatch, or a complex value with no type). The
    suite does not measure it — its 1,019 typed cells all agree with their types by JSON kind and
    none is complex — and it needs the item's FHIR type at the cell with FHIR's subtype rules, and
    a warning channel beside the rows. `status` stays a warning (33 of 133). `$sql-export` stays
    synchronous (no `location` to poll); SQLQuery/SQLView Libraries and Parquet are out of scope.
    The Shareable and Tabular profiles are not checked when a view claims them. The specification's
    narrative pages could not be read in this session (sql-on-fhir.org and build.fhir.org were not
    reachable): alignment is to the package's StructureDefinition, OperationDefinitions and
    examples, and to the suite.
  - Found elsewhere, not fixed here: fhirpath's `matches`/`replaceMatches` compile their pattern on
    every call (42% of the engine's time on a view with reference keys, after this pass) and
    `analyze`'s `resolve` computes `fhir-ancestors` twice per step; its lex error for `@@` quotes
    no text. fhir/operation's `parameters->inputs` takes a parameter's first TRUE value, so
    `valueBoolean: false` arrives as the parameter object. The generated strict parse knows no
    `resourceDefinition` (any R6 additional resource meets that).

- **The read log reads what the view read** (2026-11-15): resources are read leniently into LAZY
  nodes (fhir/model/node; the main repo's CLAUDE.md, "A lenient read is lazy"), so a view reads only
  the objects its paths reach. `typed-resource` notes each resource with its node, and
  `read-log-reads` asks the node, after the view ran, for what its read left out
  (`node-drops #:read-only? #t`); it computed every resource's drops up front by writing the node
  back as JSON (`lenient-drops`). The notes are the same: `unread.rkt` still keeps what a chain
  reads, and every chain's objects were read. All 295 tests unchanged.

- **A view's codes are its own model's** (2026-11-25). `definition.rkt` `binding-problems` asks
  `fhir/model/binding`'s `latest-binding-expansion`: the codes the tower loaded LAST registered,
  which is this model's (it is built over R6 and loaded after a process's own FHIR version). The
  foundation now pins a process's value-set codes with its types (a value set's url is the same in
  every version, and an R4 process had been told R6's codes for Observation.status); a
  ViewDefinition is no R4 resource, and its `fhirVersion` takes "4.0", which R4's copy of the
  value set does not hold — `tests/cli-test.rkt` (a view naming "4.0", run with
  `--fhir-version 4.0.1`) failed until the two were told apart.
  A lesson of order: this repository's docs workflow installs `fhir` from its `main`, so a change
  here that needs a new export of the foundation is pushed AFTER the foundation's. Pushed a
  minute before, the run for that commit failed at `latest-binding-expansion` not being there.

- **What a view did not read is not reported** (2026-11-26; the main repo's CLAUDE.md, "The
  Python client, second pass"). A lenient node reads a field when a path asks for it
  (fhir/model/node's Reader), so `read-log-reads` hears only of values dropped from the elements
  the view walked: a Patient with `birthDate: "1990-02-30"` is reported by a view with a
  `birthDate` column and not by one of `id` alone (operations.rkt's test says both). The notes a
  user sees are the same — `unread.rkt` already kept only what a chain reads. A view of two
  columns over 5,000 Observations: 64 -> 42 ms in the engine. No file here changed but that test.

- **A view RUN with a path to an element the type lacks is refused at the path** (2026-11-28;
  workspace.rkt `run`: `path-problems` asked first). `query("view", "SELECT id, gendr FROM
  Patient")` failed on the first resource with the engine's own words (`fhirpath: no element
  Patient.gendr`, no place), and over no data answered an empty table; it is `1:12: no element
  Patient.gendr (did you mean `gender`?)`, a positioned diagnostic, whatever the data. The command
  line keeps its warning (it may be reading the data as another FHIR version than the view's).


- **`--fhir-version` read as the family reads it** (2026-12-02): `cli.rkt`'s `fhir-versions` is
  each release's own version (R6's is `6.0.0-ballot4`), and `version-asked` reads a version as the
  foundation's `fhir/release` does, so `6.0.0`, `6.0.0-ballot4` and `R6` are one. It took `6.0.0`
  and refused `6.0.0-ballot4`, which `raco fhir-mcp init` took and `6.0.0` it refused.

- **An Expr holds its procedure** (2026-12-06; fhirpath's EXPERIMENTS.md). view.rkt's `expr` keeps
  `run`, fhirpath's `fhirpath-procedure` of its AST with no check (the Expr's own `verdicts` are the
  static pass per focus type, as before); `eval-expr` and `null-row` call it with the constants and
  `%rowIndex` as externals. It was `fp-eval` over a `make-env` made for every cell. A view of six
  columns, a `forEachOrNull` and a `where` over 1,946 Observations, reading included: 32 -> 24 µs a
  resource. 144/144, every test as it was (1,593).

- **The suite's judge, for any engine** (2026-12-06; fhir-examples' `compare/python`).
  `tests/harness.rkt` exports `judge-answer : test answer -> 'pass | message` (an answer is an
  error's message, or the rows with the columns in the engine's order): `run-test` is this engine
  asked and then judged by it, and another implementation is scored by the same function
  (fhir4ds: 144 of 144). A cell's number is compared by its value (`norm`: 5 and 5.0 are one JSON
  number, as the suite's own JavaScript runner compares them); it told an exact integer from a
  decimal, which failed fhir4ds on one test and no test of this engine. 144/144, 1,593 tests.

- **Views through the Core IR** (2026-12-10; the fhir repository's `docs/core-ir.md` phase 3;
  EXPERIMENTS.md). The owner: "continue optimizing the languages". Opt-in when built
  (`SQL_ON_FHIR_ENGINE=ir`, view.rkt `current-view-engine`); the default behind a tier since
  2026-12-12 (the last entry). Measured FIRST (EXPERIMENTS.md,
  "Where a view's time goes"): of a run in memory reading the lazy nodes is ~40%, FHIRPath ~45%
  (already ir-closure with its passes), the engine's own loops, products and per-path calls ~15%; a
  command over files is mostly reading JSON text; one function, getReferenceKey, was a third of
  FHIRPath's share (two regular expressions). So the route is built to be level, and to win where
  the measurement said.
  - **The IR** (fhir/ir/ast, check, address, print; IR version 4): `row-program` (Params Type
    Wheres Rows), Rows = `rows-columns` (`row-column` name Expr collection?), `rows-for`
    (`iter-each` Expr OrNull | `iter-repeat` (Expr …)), `rows-product`, `rows-union`, `rows-null`
    (the one row of a forEachOrNull over no item). The verifier holds every path in the program's
    frame, a row's column names unique, a union's branches and a null row of one shape.
  - **ir/lower.rkt**: view.rkt's plan (`(submod "view.rkt" plan)`: `compile-view` with every refusal
    the engine makes) lowered: every path is FHIRPath's own lowering (`fhirpath/ir` `lowered`) of
    the AST the engine runs (one per text: view.rkt `ast-of`), for the focus's type — the view's
    type for its own resources, where FHIRPath's static pass is asked at lowering (a refusal is
    `fp.fail` with its kind and message); the type ir/types infers for a forEach's items (a complex
    type, else none) and none for a repeat's, the static pass asked of each item's own type when it
    runs (`sof.checked`, ir/catalogue.rkt: an item may be of a type built on the one inferred, and
    contained resources are only `Resource`); a null row's paths for no type and unchecked, as the
    engine evaluates them. Lowering never raises.
  - **ir/run.rkt**: `sof-tree` (the reference: the Rows walked, paths by ir-tree) and `sof-closure`
    (staged: the Rows compiled to closures once, paths by ir-closure), registered with fhir/ir/backend,
    rows pushed to a sink. The semantics are the engine's rule for rule (its header lists them): an
    iteration's path reads "no element" as no items; a null row reads an error as none and several as
    the first; a path's root is its focus (%resource in a forEach is the item); every row-set of a
    product is computed before they are combined (the error rule: a later part's error is raised
    whatever an earlier part gave — streaming the product would reorder errors); a partial row
    carries its names, joined by `append` as the engine's (built at the end it was 12 times slower
    on a 610,890-row view the generator found).
  - **ir.rkt**: a view node's program compiled is kept with the node (ephemeron, per back end and
    passes, emptied when the type registry moves), verified once when made; a new node pays ~25 µs
    of lowering, verifying and staging (the engine compiles a view at every call too, ~10 µs).
  - **ir/passes.rkt, `refkey`** (the one row pass kept): getReferenceKey's rewrite writes
    `matches('^T/[^/]+$')` and `replaceMatches('^[^/]+/', '')`; each is replaced in place by
    `sof.reference-of?` / `sof.reference-id`, the same operand read as FHIRPath reads a string, the
    work done by string operations (tests/ir-native-test.rkt: equal to the regular expressions on
    every string of up to six of nine characters, 597,871). fhirpath's functions.rkt exports `str1`
    in its unchecked submodule for them.
  - **Held** (tests/ir-harness.rkt, through fhir/ir/harness; arms engine, engine with no FHIRPath
    pass, sof-tree, sof-closure, each with every pass): rows, column order, errors (kind and message)
    equal; the reads (what each node's lenient read left out of what was read: the read log's
    material) equal arm for arm, with the passes off and on. tests/ir-test.rkt (R6): the shared
    suite's 143 views, 10 written cases (contained resources, choices, %resource in a forEach, a null
    row of several items), the IG's 10 examples, LANGUAGE.md's 13, 400 views grown at random
    (tests/ir-generate.rkt, `smaller` for shrinking) over the suite's resources and US Core's with
    damaged copies (dates off the calendar, unknown elements) so the reads have something to say;
    the eCQM views as R6 through `$sql-run` in every format with their unread notes (12): the dump
    byte-identical. tests/ir-r4-test.rkt the same as R4. One-off: 29,999 generated views, 0 differ.
    ir/lower.rkt's own tests pin the shapes (what is checked statically, what at run time).
    tests/mutation.rkt (not run by raco test): 40 mutants, 38 killed, 2 shown equivalent.
  - **Measured** (tests/bench.rkt; EXPERIMENTS.md has the table; 25 rounds, arms
    alternated in one process, least CPU time outside collection, on a machine shared with other
    agents' builds): with the same view nodes the IR route with `refkey` is ~20% faster than the
    engine on views that call getReferenceKey (eCQM 41 -> 32 ms, wide 55 -> 44), ~10% without the
    pass, 19 -> 12 ms on the suite's small inputs; with each view read anew it is 5% and 19% faster
    on those, and slower on the suite (18 -> 43 ms: ~25-35 µs a new view for lowering, verifying
    and staging). FHIRPath's four passes change nothing measurable on either route.
  - Not built, with the reason in EXPERIMENTS.md: streaming a product's rows to the sink (the error
    rule), hoisting wheres or computing columns once per focus (both already so), skipping a forEach
    whose path the resource lacks (its navigation is one field look-up).

- **The route through the Core IR is the default, once a process has earned it** (2026-12-12; the
  owner: "Now make the views and maps IR routes the default"; EXPERIMENTS.md, "The default, behind
  a tier"). `current-view-engine` is `'tiered` unless `SQL_ON_FHIR_ENGINE` names `engine` (view.rkt's
  own, the reference the route is held to) or `ir` (the route from the first view).
  - **Measured first**: flipped outright, the route made short processes slower. Its modules with
    FHIRPath's IR are 37 files and 2 MB of compiled code, 60 to 100 ms of a process that has loaded
    none of it (`raco sql-on-fhir tck` 605 -> 792 ms; one view over 267 files 928 -> 1,051 ms), and
    a view's program made anew costs about 35 µs more than the engine's plan, where the route saves
    3 to 4 µs a resource.
  - **The rule** (view.rkt `eval-view`, `asked`, `current-view-compile-after`,
    `current-view-least-call`): the engine until the process's views have been asked of 1,000
    resources (`SQL_ON_FHIR_COMPILE_AFTER`); from then on the route for a call of 16 resources or
    more, the engine for a smaller one. A count of WORK, the same from run to run, and per process,
    as the validator's is: what the count pays for is loaded once a process. The second number is
    what a view's own program costs to make: `$sql-run` reads its view anew at every call, and a
    call of a two-column view over three inline resources is 120 µs by the engine, 140 by the
    route, 116 to 122 by the default. ir.rkt is named by a runtime module path and loaded
    in view.rkt's own namespace (it was a `dynamic-require` by name in the caller's namespace, which
    a standalone build did not carry).
  - **Held**: the harness's arm `tiered` (tests/ir-harness.rkt) runs `eval-view` on both sides of
    the switch — a budget nothing reaches, then none and a least call of none — and the two results must be one, compared
    with the engine's like every arm's; its reads are held as the +passes arms' are (the fuse pass
    lets a prepared `first()` stop early: on the IG's ShareablePatientDemographics the two sides
    read differently, as the +passes arms always have). `raco test -p sql-on-fhir` 1,895 under the
    default, `SQL_ON_FHIR_ENGINE=engine`, `=ir` and `SQL_ON_FHIR_COMPILE_AFTER=0`; the suite 144/144;
    fhir-mcp 1,545, fhir-api 488 and fhir-examples 5,209 under the default and with the budget 0.
    The standalone `sql-on-fhir` built and run with the sources hidden gives the same output on
    both sides of the switch.
  - **Measured** (one machine; the family of 2026-12-09 / the engine today / the default / the
    route at once): five views over the eCQM patients 2.45 / 2.06 / 1.21 / 1.14 ms; two wide ones
    over 2,860 resources 46.5 / 33.8 / 24.6 / 23.1 ms. Whole commands, CPU, the least of fifteen
    (default / engine / at once): `raco sql-on-fhir tck` 598 / 600 / 784 ms; `run` of a view over
    267 files 952 / 925 / 1,045 (run again: 903 by default, 886 by the engine, 907 with the switch
    never taken — noise); over 2,120 files 1,185 / 1,200 / 1,215. tests/bench.rkt (engine / at
    once / default): ecqm 37 / 26 / 27 ms, wide 51 / 41 / 40, the suite's small calls with each view
    read anew (`BENCH_NEW_VIEWS=1`) 23 / 46 / 25.
  - **What the default leaves on the table**: a view NODE its caller keeps and asks of two or three
    resources at a time is twice as fast by the route (the suite with the same nodes: 23 -> 11 ms)
    and stays the engine's. Taking it needs a count per node beside the two numbers; no caller of
    the family does that (`$sql-run` reads its view at every call, a workspace runs a view over all
    its data).
  - What a caller may see: the engine's paths are FHIRPath's own tier (walked at first), the
    route's are prepared at once, so a view's notes on unread values may name more for a process's
    first resources than later — the caveat fhirpath's tier already carries.

- **Queries, SQL views, and resources as tables** (2026-12-13). The owner: "The next thing I want to
  look at is extending my sql on fhir dsl. It has viewdefinitions but the spec also has sql query,
  sql view and other things. I want to extend the sof language more so data scientists don't even
  need to worry about creating view definitions resources." The IG (3.0.0-ballot) defines two
  profiles of Library — SQLQuery (SQL over tables, with parameters) and SQLView (SQL other queries
  select from) —, an annotated `.sql` file format, and `$sql-run`/`$sql-export` over them. All of
  it is here now, spec driven first (the fhir repository's CLAUDE.md, "The rule"):
  - **Generated** (`target.rkt` `target-sql-on-fhir-guide`, a `fhir/codegen/guide` target with
    `#:profiles? #t`; `raco sql-on-fhir regen` writes it, `check` and tck-test hold it):
    `guide/codes.rkt` (the IG's code sets — SQL content types and dialects, output formats,
    export statuses — and the core sets the code writes: issue types, publication status,
    related-artifact type, parameter use), `guide/extensions.rkt` (`ext:sql-text`),
    `guide/profiles.rkt` (`profile:SQLQuery`, `profile:SQLView`, and `fixed:` — the Library type
    and `depends-on` each profile fixes), `guide/operations.rkt`.
    `tests/spec-driven-test.rkt` holds library, query, annotations, sources, compile, decompile
    and operations to typing no published url or code (operations.rkt's issue codes and formats
    are `(code:… )` forms now).
  - **`library.rkt`** (pure): a Library as an Artifact (kind, name, other elements, Params, Deps,
    Contents) and back; a default that is there is not said, one left out is `'null`. The IG's
    five example Libraries read and written are themselves. **`annotations.rkt`**: the IG's
    `@key: value` comments, a `.sql` file to its SQLQuery (what builders SHALL and SHOULD do) and
    back. **`sql-text.rkt`**: SQL cut into comments, strings, `:name` parameters and the rest
    (no SQL parser: the database judges the SQL).
  - **`query.rkt`** runs an Artifact: the IG's dependency-matching algorithm (`resolved-graph`:
    `context` entries by url and pinned version, then the server; cycles refused), each table
    made once in an in-memory SQLite (a ViewDefinition's rows with column types from its `type`s;
    a SQLView's SQL asked over its own tables), `:name` bound never interpolated, the dialect
    chosen (sqlite, else the default), `_limit`. `operations.rkt`: `$sql-run`/`$sql-export` take
    Library subjects, with the IG's error table and SQL-to-FHIR types for `_format=fhir`;
    `held-artifact` finds a canonical among `current-held-artifacts`, then fhir/registry, then
    the data source; `query-rows`, `text-parameters`.
  - **Queries are SQL, in `.sql` files; compiled, not run** (the owner, the same day, of a first
    cut that added `CREATE QUERY` and `CREATE SQL VIEW` statements to the `.sof` language: "I
    don't know if create query is the right thing? I want to compile it, not run it. I want to
    help close the mental gap between writing a sql query in sql and in FHIR"). No database
    has `CREATE QUERY`, and neither does this package any more: the `.sof` language is views
    alone again (its grammar, parser, compiler and decompiler are what they were at 5afecf3), and
    a query is written as SQL is written. **`script.rkt`** (LANGUAGE.md section 11): a `.sql` file
    is a script of statements separated by `;` (outside comments and quotes); a statement that
    reads (SELECT, WITH, VALUES) is a SQLQuery, `CREATE VIEW <name> AS <query>` a SQLView (SQL's
    own word for a view of SQL; the IG's SQLView content is the bare query, as its example);
    each statement's comments hold the IG's annotations (`@name`, `@param: name type`,
    `@relatedDependency: url as label`, …), so a file of one query is exactly the IG's annotated
    SQL file (its content the file, its name the file's stem unless `@name`). A `:name` no
    annotation declares is an error at its place; the IG builder list's notes are warnings.
    `compile-sql` (resources with places, and warnings), `sql->resources`, `library->sql` (a
    query through `artifact->annotated-sql`, which now writes only the annotations the SQL does
    not already say — a kind it says none of before it, one it says after it, so the order of
    params and dependencies survives —; a view as `CREATE VIEW name AS`), `resources->sql`.
    The SQL is tokenized by the source language's lexer only to find the FHIRPath after an alias
    (`sql-tokens`: comments masked, a character the lexer takes for no token read as space).
    `raco sql-on-fhir compile x.sql [-o dir] [--with …]` writes the IG's resources and runs
    nothing; `run x.sql` runs (the file's first query, else first view; `--name`); `decompile`
    writes a ViewDefinition as `.sof` and a Library as SQL (mixing the two is refused).
  - **Tables found** (`script.rkt` `linked`, `finish`): a `@relatedDependency`; else a word of the
    SQL that names a view of the same file (that view is stamped `<base>/Library/<name>`;
    `#:canonical`, default `http://example.org`); else a table the caller knows (`#:tables`: the
    CLI gives the named views of `--with`, stamped `<base>/<Type>/<name>` when they state no
    url); else **a resource type** (`sources.rkt`): `fhir.Patient p` and
    `p.<FHIRPath>` (the alias and, with no space, names, calls, indexers). For each alias a
    ViewDefinition `<statement>_<alias>` is DERIVED (a column for each distinct path, named by
    the names the path walks) and the SQL rewritten to select `p."column"` from it. So a data
    scientist writes SQL and no ViewDefinition; what comes out is still only what the IG defines.
  - **The law** (tests/language-test.rkt, section 11): a Library written as SQL compiles to it
    again (a query but for its SQL text, which the IG defines as the file), and written again is
    the same text, over 400 Libraries grown at random; what an annotation cannot say (`url`, a
    dialect's SQL) is refused by name — so the IG's own example Libraries, which have urls, are
    not written as SQL (they are held by library.rkt's law as data).
  - **Run**: `--param name=value` (typed by the declaration; one not given is NULL, said on
    stderr and in a workspace run's notes: `parameters-not-given`), `--with <file|dir>` (more
    definitions: `.sof`, `.sql`, JSON, Bundles). An element a `<alias>.<path>` reads that the type
    lacks is said at its place before the run (the derived views through `path-problems`).
  - **Found on the way**: tests/grammar-corpus.rkt's `brag-outcome` guessed "the text ran out"
    by appending a copy of the last token and looking for a moved error; when the copy made the
    text a STATEMENT (`… ( )` plus `)`) it said the last token was refused. The other languages
    met this on 2026-12-07; fixed here the same way. An operation's inputs hash holds LISTS
    (`(hash "parameters" (list p))`): `query-rows` passed the resource bare and every parameter
    was silently unbound in the first workspace run.
  - **Not done**: a row per item of a repeating element inside a query (write a view with a
    nested SELECT and select from it); the derived views' `unread` notes and path warnings at
    run (a view's are said, a query's are not); SQL for other dialects is carried, not run or
    translated; pushing a query's WHERE down into the views (each table is made whole); the
    IG's Parquet output and `source`; **a workspace**: fhir-mcp's own `.sql` tables (SQL over the
    views, older than this) do not go through script.rkt, so `fhir.<Type>` is no table there yet —
    making them SQLViews compiled by script.rkt is the next step (the two readings of a bare
    `SELECT` in a `.sql` file differ: fhir-mcp's a table named by the file, script.rkt's a query).

- **A query on a FHIR server** (2026-12-13). The owner: "How can I more effectively connect the query
  to the fhir server and allow an agent to use sql on FHIR effectively?", then "It should align with
  the spec, I just want to make it easier to use". Nothing new is defined: the guide's `$sql-run`
  with its own inputs, called and served.
  - **`raco sql-on-fhir run <file> --server <base>`** (cli.rkt `run-on-server`): POST
    `<base>/$sql-run` of a Parameters holding the subject inline (`subjectResource`), every other
    definition the file and `--with` state that has a url as `context`, `--param` as `parameters`,
    `--format` as `_format`, each `--patient` as `patient`, `--limit` as `_limit`; the answer is
    printed as the server streams it, a non-2xx is `<base> answered <code>: <its issues' words>`,
    exit 1. No data may be given with `--server` (the server's is read). The input names are the
    generated OperationDefinition's (`input`, checked when the module loads); cli.rkt is now held by
    tests/spec-driven-test.rkt. `--patient` and `--limit` work locally too (`run-inputs`,
    `run-here`). tests/cli-test.rkt runs it against a stand-in server that keeps what it was sent.
  - **A parameter's value is held to its declared type** (operations.rkt `value-problem`: the FHIR
    primitive's own constructor, the calendar's reason): `born_before=soon` for a `date` was bound
    as text and compared with every date, locally and on a server; it is `invalid` now.
  - The server side is fhir-server's (the fhir repository's CLAUDE.md): `serve-ig … --operation
    '$sql-run' --operation '$sql-export'`.
  - Not done, named: a server reads each table's resources whole for every call (no rows kept with
    the store, no `patient` pushed into the store's index); `$sql-export` answers at once (no
    `location` to poll).
  - Then (the same day): the agent workspace's `.sql` files are compiled by `script.rkt` (the fhir
    repository's CLAUDE.md, "The agent workspace's `.sql` files are SQL on FHIR's"). For it:
    `operations.rkt` exports `library-parameter-values` (a Parameters held to a Library's declared
    types, as `$sql-run` holds them), and `compile-sql` refuses a query with no `@name` in a file of
    several statements (it wrote `name: null`; LANGUAGE.md 11.5 says so).

- **Value sets and concept maps as tables** (2027-01-01; a DRAFT of the standard). The owner asked what
  had changed upstream, then "Build it on a branch". The published guide is still 3.0.0-ballot; its
  working draft (3.1.0-draft, build.fhir.org/ig/HL7/sql-on-fhir, the build of 2026-11-24, not for
  publication) adds the page "Terminology in SQL": a SQLQuery's or SQLView's `relatedArtifact` may
  name a ValueSet or a ConceptMap, and the SQL joins to it.
  - **`terminology.rkt`** is the page, by hand: `terminology-relation` (a resource -> columns and
    rows), `find-terminology`. No package states the columns, so they are typed there; when the
    version is published, regenerate (`regen`) and read its definitions first. `spec/` stays at
    the published version: the draft's `context` target profiles are not in the generated definitions.
  - **Whole or refused**: an expansion with an `offset`, short of its `total`, or marked unclosed; a
    definition that selects by rule from a code system that is not here; `dependsOn`, `product`, a
    `valueSet` in place of a code, a group with no source. `exn:fail:relation`, which the operations
    answer `processing` (422); nothing found is `not-found` (404). query.rkt makes every such table
    before any SQL; an export makes each once for all its subjects (`current-job-relations`).
  - **Expanded by fhir-tx** (a dependency now, loaded when first needed), which marks neither abstract
    nor inactive members: `expanded` asks for the `notSelectable` property and for the active codes
    alone, and marks them. Found among `--with`/`context`, the registry, the data source, the
    packages of the FHIR version in force; a VCL url is a value set too.
  - **Decided**: R4's `equivalence` is refused, not translated (the codes do not map one to one, and no
    package here states the mapping). R4's core concept maps are therefore refused.
  - **Not done**: fhir-mcp's own SQL (its `.sql` files run in its SQLite, not through query.rkt); the
    record of what a membership was computed from (the page's SHOULD); the draft's other changes.
