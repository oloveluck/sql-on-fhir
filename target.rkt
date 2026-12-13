#lang racket/base

;;; target.rkt — the IG package as a codegen target (fhir/codegen): the SQL on FHIR IG's ViewDefinition
;;; becomes a generated tower in this package's own collection, `sql-on-fhir/model` — schema, authoring
;;; form, `#lang sql-on-fhir/model`, required-binding terminology, and the package's
;;; OperationDefinitions as data (`model/operations.rkt`). It delegates every core type to the R6
;;; tower (the IG is FHIR 6). `raco sql-on-fhir regen` writes it, `raco sql-on-fhir check` verifies
;;; the committed files match a fresh generation.
;;;
;;; The same package is a GUIDE target too (fhir/codegen/guide): what it states beside the
;;; ViewDefinition type — its profiles of Library (SQLQuery, SQLView: the values each fixes), its
;;; `sql-text` extension, its code sets (the SQL content types with their dialects, the output
;;; formats, an export's statuses) and the core code sets the code here writes codes of — is
;;; generated into `guide/`, and the hand-written code names those through the generated modules
;;; (the family's first rule: nothing a package states is typed by hand).

(require racket/runtime-path
         (only-in fhir/codegen/target gen-target target-r6)
         (only-in fhir/codegen/guide guide-target)
         (only-in fhir/spec-package spec-package-path))

(provide target-sql-on-fhir target-sql-on-fhir-guide ig-package)

(define-runtime-path ig-package "spec/hl7.fhir.uv.sql-on-fhir.tgz")   ; version: spec/SOURCE.txt

(define target-sql-on-fhir
  (gen-target 'sql-on-fhir ig-package "hl7.fhir.uv.sql-on-fhir" "model"
              "https://build.fhir.org/ig/FHIR/sql-on-fhir-v2/"
              '(ViewDefinition) target-r6 '() #t #f "sql-on-fhir"))

;; what the IG states beside its one resource type
(define target-sql-on-fhir-guide
  (guide-target 'sql-on-fhir-guide (lambda () ig-package) "hl7.fhir.uv.sql-on-fhir"
                (list (cons (lambda () (spec-package-path "hl7.fhir.r6.core.tgz")) "hl7.fhir.r6.core"))
                '("guide") "sql-on-fhir" '("Library") '()
                "raco sql-on-fhir check"
                #:profiles? #t
                ;; the codes a query Library and an answer are written with
                #:codes '("http://hl7.org/fhir/ValueSet/publication-status"
                          "http://hl7.org/fhir/ValueSet/related-artifact-type"
                          "http://hl7.org/fhir/ValueSet/operation-parameter-use"
                          "http://hl7.org/fhir/ValueSet/issue-type"
                          "http://hl7.org/fhir/ValueSet/issue-severity")))
