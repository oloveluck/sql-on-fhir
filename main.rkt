#lang racket/base

;;; main.rkt — `(require sql-on-fhir)`: the package from a Racket program, in one require.
;;;
;;; Where things are (features.rkt lists all of it, row by row, with the definition to read):
;;;
;;;   features.rkt     what the package does, as one table       raco sql-on-fhir features
;;;   LANGUAGE.md      the source text: a SQL dialect with FHIRPath that compiles to ViewDefinitions;
;;;                    and SQL files, which compile to the IG's queries and SQL views
;;;   parser/, compile.rkt, decompile.rkt, sof.rkt
;;;                    its tokens and grammar; text -> ViewDefinition; back; checked
;;;   script.rkt       a .sql file -> SQLQuery and SQLView Libraries (and the ViewDefinitions a
;;;                    `fhir.<Type>` table stands for); back
;;;   library.rkt, annotations.rkt, query.rkt
;;;                    the IG's Libraries of SQL as data; its annotated SQL; running one
;;;   view.rkt         the engine: a view over resources -> rows
;;;   definition.rkt   a view held to the IG's definition of one
;;;   operations.rkt   $sql-run and $sql-export; the output formats; `view-rows`
;;;   unread.rkt       what a view read that the data's read left out
;;;   workspace.rkt    what an agent's workspace gets (artifacts, run, explain, the guide)
;;;   cli.rkt          raco sql-on-fhir
;;;   lang/reader.rkt  #lang sql-on-fhir
;;;   target.rkt       the IG package (spec/) as the source model/ is GENERATED from
;;;
;;; This module loads the view model, which is built over FHIR R6. To read data as R4 or R5, load
;;; that version's types first and keep them, and only then load this module — what cli.rkt's
;;; `load-tower!` does:
;;;   (require fhir/r4/schemas (only-in fhir/model/registry pin-registered-types!))
;;;   (pin-registered-types!)
;;;   (define view-rows (dynamic-require 'sql-on-fhir 'view-rows))

(require "features.rkt" "view.rkt" "definition.rkt" "operations.rkt" "unread.rkt"
         "compile.rkt" "decompile.rkt" "sof.rkt" "library.rkt" "annotations.rkt" "script.rkt")

(provide
 ;; the IG's operations, and a view's rows
 $sql-run $sql-export view-rows
 ;; the output formats
 rows->csv rows->ndjson rows->json
 ;; what the lenient read of the data left out of what a view read
 current-read-log make-read-log read-log? read-log-count read-log-reads
 view-chains unread-notes
 ;; the source text (LANGUAGE.md): to the resources it states, checked, and back
 sof->views compile-sof (struct-out compiled) read-sof source-text?
 view->sof views->sof (struct-out exn:fail:unwritable)
 ;; SQL files: to the IG's queries and SQL views (with the views `fhir.<Type>` stands for), and back
 compile-sql sql->resources (struct-out scripted) library->sql resources->sql default-canonical
 ;; the IG's Libraries of SQL as data; the IG's annotated .sql files; what a caller holds for a query's tables
 sql-library? library-kind library->artifact artifact->library run-subject
 (struct-out artifact) (struct-out param) (struct-out dep) (struct-out content) (struct-out exn:fail:artifact)
 annotated-sql->artifact artifact->annotated-sql
 current-held-artifacts
 ;; a view held to its definition
 read-view definition-url
 ;; the engine
 eval-view view-columns (struct-out exn:fail:view) path-syntax-problem rewrite-sof
 ;; what the package does, as data
 features features-of tables states command-usages features->text features->jsexpr
 (struct-out feature) (struct-out table))
