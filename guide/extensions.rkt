#lang racket/base
;;; GENERATED — DO NOT EDIT (verified by raco sql-on-fhir check).
;; hl7.fhir.uv.sql-on-fhir#3.0.0-ballot (and hl7.fhir.r6.core#6.0.0-ballot4 for the extensions of theirs that the guide's profiles of Library use).
;; An `extension-definition` for each extension the guide defines or its profiles use: its
;; name, url, the types its value takes, its parts (name types min max), where it may stand,
;; and the package it was read from (#f: a dependency that was not read; only the url is known).
(require fhir/kernel/extension-definition)
(provide extension-definitions
         ext:sql-text)
(define ext:sql-text
  (extension-definition "sql-text"
                        "http://hl7.org/fhir/uv/sql-on-fhir/StructureDefinition/sql-text"
                        '("string")
                        (list)
                        '("Attachment")
                        "hl7.fhir.uv.sql-on-fhir"))
(define extension-definitions
  (list
   ext:sql-text))
