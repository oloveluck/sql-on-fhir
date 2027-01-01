#lang info

;; sql-on-fhir — SQL on FHIR: ViewDefinitions as a generated #lang, the view engine, and
;; the IG's operations ($sql-run, $sql-export) as fhir/operation values.
;;
;; The model and the operations' definitions are GENERATED from the IG package (spec/, pulled from the
;; FHIR package registry, published from HL7's FHIR/sql-on-fhir-v2) by the fhir package's codegen;
;; the conformance suite is the shared test suite from FHIR/sql-on-fhir.js (tests/vendor).

(define collection "sql-on-fhir")
(define version "0.1")
(define pkg-desc "SQL on FHIR: ViewDefinitions run over FHIR data as tables, the model generated from the IG package, and the IG's $sql-run / $sql-export operations; the sql-on-fhir command-line tool and #lang sql-on-fhir")
(define pkg-authors '(oloveluck))
(define license 'MIT)
;; db-lib: a SQLQuery or SQLView is run in SQLite (query.rkt; loaded when one is first run)
;; fhir-tx: a value set a query reads as a table is expanded by it (terminology.rkt; loaded when needed)
(define deps '("base" "fhir" "fhirpath" "fhir-tx" "brag-lib" "db-lib"))
;; fhir-spec: regenerating the model reads the R6 core package (the model delegates to the R6 tower)
(define build-deps '("rackunit-lib" "fhir-spec" "scribble-lib" "racket-doc"))
(define scribblings '(("scribblings/sql-on-fhir.scrbl" ())))
(define raco-commands
  '(("sql-on-fhir" (submod sql-on-fhir/cli main) "run views (source text or ViewDefinitions) over FHIR data; compile and decompile them; list what the package does; the shared test suite; regenerate the model from the IG package" #f)))
(define test-omit-paths '("tests/vendor" "spec" "scribblings" "tests/bench.rkt" "tests/mutation.rkt"))
