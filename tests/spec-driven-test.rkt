#lang racket/base

;;; tests/spec-driven-test.rkt — the family's first rule (the fhir repository's CLAUDE.md, "The
;;; rule: everything is spec driven"), held for the modules here that implement what the SQL on
;;; FHIR guide states of its Libraries and operations: they name published urls and codes through
;;; the generated modules (guide/, `raco sql-on-fhir regen`) and type none as text. The check is
;;; the foundation's (fhir/kernel/spec-driven: it reads each module's source); each exception is
;;; named with its reason.

(module+ test
  (require rackunit racket/list
           fhir/kernel/spec-driven fhir/kernel/code-set
           (prefix-in guide: sql-on-fhir/guide/codes))

  (define issue-makers '(operation-error))
  ;; the sets of type names and of FHIR versions are left out: a type's name is checked by the type
  ;; registry, and a version is read by fhir/release
  (define sets (filter (lambda (s) (not (member (code-set-name s) '("resource-types" "FHIR-version")))) guide:code-sets))
  (define (held file allowed)
    (test-case file
      (check-equal? (literal-problems (collection-file-path file "sql-on-fhir") #:code-sets sets
                                      #:issue-types guide:codes:issue-type #:allowed allowed #:issue-makers issue-makers)
                    '())))

  (held "library.rkt" '())
  (held "query.rkt" '())
  (held "terminology.rkt" '())
  (held "annotations.rkt" '())
  (define value-prefix '("value" . "the stem of a value[x] element's JSON key (valueString …), or a column's name: no issue code"))
  (held "sources.rkt" (list value-prefix '("fhir" . "the word that names FHIR's resources as a schema of tables in a query's SQL: no output format")))
  (held "compile.rkt" (list value-prefix))
  (held "script.rkt" (list))
  (held "decompile.rkt" '())
  (held "operations.rkt" (list value-prefix))
  (held "cli.rkt" '()))
