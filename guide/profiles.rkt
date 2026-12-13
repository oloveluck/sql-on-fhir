#lang racket/base
;;; GENERATED — DO NOT EDIT (verified by raco sql-on-fhir check).
;; hl7.fhir.uv.sql-on-fhir#3.0.0-ballot.
;; The canonical of each profile of a resource the guide defines (`profile:<id>`), and each of its
;; profiles of Parameters as data (`params:<id>`): the parameters it names, each with its
;; cardinality, the types its value takes and its parts. And what a profile fixes itself
;; (`fixed:<id>`: a value by the id of the element it fixes or gives as a pattern).
(require fhir/kernel/parameters-profile)
(provide
         profile:SQLQuery
         profile:SQLView
         profile:ShareableViewDefinition
         profile:TabularViewDefinition
         fixed:SQLQuery
         fixed:SQLView)
(define profile:SQLQuery "http://hl7.org/fhir/uv/sql-on-fhir/StructureDefinition/SQLQuery")
(define profile:SQLView "http://hl7.org/fhir/uv/sql-on-fhir/StructureDefinition/SQLView")
(define profile:ShareableViewDefinition "http://hl7.org/fhir/uv/sql-on-fhir/StructureDefinition/ShareableViewDefinition")
(define profile:TabularViewDefinition "http://hl7.org/fhir/uv/sql-on-fhir/StructureDefinition/TabularViewDefinition")
(define fixed:SQLQuery
  (hash
   "Library.relatedArtifact.type" "depends-on"
   "Library.type" (hasheq 'coding (list (hasheq 'code "sql-query" 'system "http://hl7.org/fhir/uv/sql-on-fhir/CodeSystem/LibraryTypesCodes")))))
(define fixed:SQLView
  (hash
   "Library.relatedArtifact.type" "depends-on"
   "Library.type" (hasheq 'coding (list (hasheq 'code "sql-view" 'system "http://hl7.org/fhir/uv/sql-on-fhir/CodeSystem/LibraryTypesCodes")))))
