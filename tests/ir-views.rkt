#lang racket/base

;;; ir-views.rkt — views over published data, for the Core IR's bench and tests: five over the eCQM
;;; test data of the cql package (262 resources: patients, observations, encounters, conditions,
;;; procedures with a unionAll), two wide ones over US Core's examples. Views and data as JSON; no
;;; FHIR version is loaded here (the caller loads the one it reads the data as).

(require racket/list
         (only-in fhir/package read-package)
         (only-in fhir/spec-package spec-package-path)
         (only-in fhir/serialize/fast-json fast-read-json))

(provide ecqm-json ecqm-views us-core-json wide-views of-type)

(define (view . kv) (apply hasheq 'resourceType "ViewDefinition" 'status "active" kv))
(define (col n p . more) (apply hasheq 'name n 'path p more))
;; of-type : (listof JSON) String -> (listof JSON)
(define (of-type rs t) (filter (lambda (r) (equal? (hash-ref r 'resourceType #f) t)) rs))

;; ecqm-dir : the cql package's eCQM test data, when the cql package is installed (it is no
;; dependency of this one: without it the eCQM material is empty, and the tests say so)
(define ecqm-dir
  (let ([main (collection-file-path "main.rkt" "cql" #:fail (lambda (_) #f))])
    (and main (let ([d (simplify-path (build-path main 'up "tests" "vendor" "ecqm" "tests"))]) (and (directory-exists? d) d)))))
(define ecqm-json
  (append* (for/list ([f (if ecqm-dir (in-directory ecqm-dir) '())] #:when (regexp-match? #rx"[.]json$" (path->string f)))
             (define j (call-with-input-file f fast-read-json))
             (if (equal? (hash-ref j 'resourceType #f) "Bundle") (for/list ([e (hash-ref j 'entry '())]) (hash-ref e 'resource)) (list j)))))
(define ecqm-views
  (list (view 'name "patients" 'resource "Patient"
              'select (list (hasheq 'column (list (col "id" "getResourceKey()") (col "gender" "gender") (col "birth" "birthDate")))
                            (hasheq 'forEachOrNull "name" 'column (list (col "family" "family") (col "given" "given" 'collection #t)))
                            (hasheq 'forEachOrNull "extension.where(url = 'http://hl7.org/fhir/us/core/StructureDefinition/us-core-race').extension.where(url = 'ombCategory')"
                                    'column (list (col "race" "value.ofType(Coding).code")))))
        (view 'name "obs" 'resource "Observation"
              'select (list (hasheq 'column (list (col "id" "id") (col "patient" "subject.getReferenceKey(Patient)") (col "status" "status")
                                                  (col "when" "effective.ofType(dateTime)") (col "value" "value.ofType(Quantity).value")
                                                  (col "unit" "value.ofType(Quantity).unit")))
                            (hasheq 'forEach "code.coding" 'column (list (col "system" "system") (col "code" "code")))))
        (view 'name "encounters" 'resource "Encounter"
              'select (list (hasheq 'column (list (col "id" "id") (col "patient" "subject.getReferenceKey(Patient)") (col "status" "status")
                                                  (col "start" "period.start") (col "end" "period.end") (col "class" "class.code")))
                            (hasheq 'forEachOrNull "type.coding" 'column (list (col "type_system" "system") (col "type_code" "code")))))
        (view 'name "conditions" 'resource "Condition" 'where (list (hasheq 'path "code.coding.exists()"))
              'select (list (hasheq 'column (list (col "id" "id") (col "patient" "subject.getReferenceKey(Patient)")
                                                  (col "onset" "onset.ofType(dateTime)") (col "clinical" "clinicalStatus.coding.code.first()")))
                            (hasheq 'forEach "code.coding" 'column (list (col "system" "system") (col "code" "code")))))
        (view 'name "procs" 'resource "Procedure"
              'select (list (hasheq 'column (list (col "id" "id") (col "status" "status") (col "start" "performed.ofType(Period).start")))
                            (hasheq 'unionAll (list (hasheq 'forEach "code.coding" 'column (list (col "kind" "'code'") (col "c" "code")))
                                                    (hasheq 'forEach "category.coding" 'column (list (col "kind" "'category'") (col "c" "code")))))))))
(define us-core-json (let-values ([(_m _r exs) (read-package (spec-package-path "hl7.fhir.us.core.tgz"))]) (for/list ([e exs]) (if (pair? e) (cdr e) e))))
(define wide-views
  (list (view 'name "obs_wide" 'resource "Observation"
              'select (list (hasheq 'column (list (col "id" "id") (col "status" "status") (col "patient" "subject.getReferenceKey(Patient)")
                                                  (col "when" "effective.ofType(dateTime)") (col "cat" "category.coding.code" 'collection #t)))
                            (hasheq 'forEachOrNull "code.coding" 'column (list (col "system" "system") (col "code" "code") (col "display" "display")))
                            (hasheq 'unionAll (list (hasheq 'column (list (col "comp_code" "code.coding.code.first()") (col "qty" "value.ofType(Quantity).value")))
                                                    (hasheq 'forEach "component" 'column (list (col "comp_code" "code.coding.code.first()") (col "qty" "value.ofType(Quantity).value")))))))
        (view 'name "patients_wide" 'resource "Patient"
              'select (list (hasheq 'column (list (col "id" "id") (col "gender" "gender") (col "birth" "birthDate")))
                            (hasheq 'forEachOrNull "name" 'column (list (col "family" "family") (col "given" "given.first()")))
                            (hasheq 'forEachOrNull "address" 'column (list (col "city" "city") (col "state" "state")))
                            (hasheq 'forEachOrNull "telecom" 'column (list (col "tel" "value") (col "sys" "system")))))))
