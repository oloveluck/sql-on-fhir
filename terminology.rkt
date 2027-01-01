#lang racket/base

;;; terminology.rkt — a ValueSet or a ConceptMap as a table a query's SQL joins to.
;;;
;;; This is the SQL on FHIR guide's page "Terminology in SQL", which is in the guide's DRAFT
;;; (3.1.0-draft, the build of 2026-11-24) and in no published version: the package in spec/ is
;;; 3.0.0-ballot and says nothing of it, so the columns and rules below are read from the page.
;;;
;;;   a ValueSet    one row to a member: system version code display inactive
;;;   a ConceptMap  one row to a mapping, and one to an element that says it has none (`noMap`):
;;;                 source_system source_version source_code source_display
;;;                 target_system target_version target_code target_display relationship
;;;
;;; The page's rule for both: content that cannot be told whole is a failure before any SQL runs,
;;; never a shorter table. What fails is an `exn:fail:relation` saying why.
;;;
;;; A value set that carries an expansion is that expansion. One that has only a definition is
;;; expanded by the family's terminology service (fhir-tx), loaded when first needed; what it
;;; imports and the code systems it names are found among `supporting`, then where the service
;;; finds them (the data source, the registry, the packages).
;;;
;;; Data definitions.
;;; A Relation is (relation columns rows): columns (listof (cons name SQL-type)), rows
;;;   (listof (listof Cell)), a Cell a string | #t | 'null, in the columns' order.

(require racket/contract racket/list racket/string racket/lazy-require
         (only-in fhir/canonical canonical-url canonical-version)
         (only-in fhir/kernel/extension-definition extension-definition-url)
         (only-in fhir/core/r4/extensions ext:valueset-unclosed ext:valueset-toocostly))
(lazy-require [fhir/terminology/operations (current-terminology-resolver)]
              [fhir/terminology/service (expand/json rule-systems-without-content
                                         exn:fail:terminology?)])

(struct relation (columns rows) #:transparent)
(struct exn:fail:relation exn:fail () #:transparent)
(define (undetermined fmt . args)
  (raise (exn:fail:relation (apply format fmt args) (current-continuation-marks))))

(provide (struct-out relation) (struct-out exn:fail:relation)
         (contract-out
          ;; terminology-types : the two resource types that are read as such a table
          [terminology-types (listof string?)]
          ;; terminology? : any -> boolean   a ValueSet's or a ConceptMap's JSON
          [terminology? (-> any/c boolean?)]
          ;; terminology-relation : ValueSet | ConceptMap [supporting] -> Relation
          ;;   supporting : the definitions the caller holds beside the service's own sources
          [terminology-relation (->* (terminology?) ((listof hash?)) relation?)]
          ;; find-terminology : url version|#f [supporting] -> resource | #f
          ;;   a definition by its canonical, among `supporting` and where the service looks
          [find-terminology (->* (string? (or/c string? #f)) ((listof hash?)) (or/c hash? #f))]))

(define terminology-types '("ValueSet" "ConceptMap"))
(define (terminology? r) (and (hash? r) (member (hash-ref r 'resourceType #f) terminology-types) #t))

;; ---- the JSON, read ---------------------------------------------------------------------------------
(define (items h key) (let ([v (hash-ref h key '())]) (if (list? v) (filter hash? v) '())))
;; text : hash key -> string | 'null
(define (text h key) (let ([v (hash-ref h key #f)]) (if (string? v) v 'null)))
(define (stated? h key) (not (memq (hash-ref h key 'null) '(null ()))))
;; named : resource -> string   its canonical, as a message says it
(define (named r)
  (define url (hash-ref r 'url #f))
  (cond [(not (string? url)) (format "the ~a with no url" (hash-ref r 'resourceType))]
        [(string? (hash-ref r 'version #f)) (format "~a|~a" url (hash-ref r 'version))]
        [else url]))
;; first-of-each : rows (row -> key) -> rows   the first row of each key, in order
(define (first-of-each rows key) (remove-duplicates rows #:key key))

;; ---- a value set --------------------------------------------------------------------------------------
(define value-set-columns
  '(("system" . "TEXT") ("version" . "TEXT") ("code" . "TEXT") ("display" . "TEXT") ("inactive" . "BOOLEAN")))

;; entries : expansion -> (listof contains-entry)   at any depth, in order
(define (entries h)
  (append-map (lambda (e) (cons e (entries e))) (items h 'contains)))

;; carries? : element ExtensionDefinition -> boolean   the (boolean) extension is there and not false
(define (carries? h definition)
  (for/or ([e (in-list (items h 'extension))])
    (and (equal? (hash-ref e 'url #f) (extension-definition-url definition))
         (not (eq? (hash-ref e 'valueBoolean #t) #f)))))

;; expansion-relation : ValueSet -> Relation   the members its expansion lists
(define (expansion-relation vs)
  (define x (hash-ref vs 'expansion))
  (define all (entries x))
  (define total (hash-ref x 'total #f))
  (define (incomplete why) (undetermined "the members of the value set ~a cannot be told: its expansion ~a" (named vs) why))
  (when (hash-has-key? x 'offset) (incomplete "is one page of it (it has an `offset`)"))
  (when (and (number? total) (> total (length all)))
    (incomplete (format "lists ~a of its ~a entries" (length all) total)))
  (when (or (carries? x ext:valueset-unclosed) (carries? x ext:valueset-toocostly))
    (incomplete "is marked as not holding every code"))
  (relation
   value-set-columns
   (first-of-each
    (for/list ([e (in-list all)]
               ;; an abstract entry is there for navigation, and so is one with no code
               #:unless (eq? (hash-ref e 'abstract #f) #t)
               #:when (stated? e 'code))
      (unless (stated? e 'system) (incomplete (format "has the code `~a` with no system" (hash-ref e 'code))))
      (list (text e 'system) (text e 'version) (text e 'code) (text e 'display)
            (let ([v (hash-ref e 'inactive 'null)]) (if (boolean? v) v 'null))))
    (lambda (row) (take row 3)))))

;; same-url : string -> (resource -> boolean)
(define ((same-url url) r) (equal? (hash-ref r 'url #f) url))
;; resolver-over : supporting -> (url [version] -> resource | #f)
(define (resolver-over supporting)
  (current-terminology-resolver
   (filter (lambda (r) (member (hash-ref r 'resourceType #f) (cons "CodeSystem" terminology-types))) supporting)))
(define (find-terminology url version [supporting '()])
  (define found ((resolver-over supporting) url version))
  (and (hash? found) found))

;; the concept property by which a code system says a code is abstract (FHIR's own property code)
(define not-selectable "notSelectable")

;; expanded : ValueSet supporting -> ValueSet   with the expansion the service makes of its
;; definition: every member, each abstract or inactive one marked (the service's expansion does not
;; say either of a member: what it says when asked for the property, and for active codes only, does)
(define (expanded vs supporting)
  (unless (hash? (hash-ref vs 'compose #f))
    (undetermined "the members of the value set ~a cannot be told: it has neither an expansion nor a definition (compose)" (named vs)))
  (define url (if (string? (hash-ref vs 'url #f)) (hash-ref vs 'url) "urn:sql-on-fhir:value-set"))
  (define version (let ([v (hash-ref vs 'version #f)]) (and (string? v) v)))
  (define resolver (resolver-over (cons (hash-set vs 'url url) (filter (lambda (r) (not ((same-url url) r))) supporting))))
  (define (expansion params)
    (hash-ref (with-handlers ([(lambda (e) (exn:fail:terminology? e))
                               (lambda (e) (undetermined "the members of the value set ~a cannot be told: ~a" (named vs) (exn-message e)))])
                (parameterize ([(strict-parameter) #t]) (expand/json resolver url version params)))
              'expansion))
  (define whole (expansion (hash "property" (list not-selectable))))
  (when (carries? whole ext:valueset-unclosed)
    (define missing (rule-systems-without-content resolver url version))
    (undetermined "the members of the value set ~a cannot be told: ~a" (named vs)
                  (if (null? missing)
                      "a value set it takes codes from is not here"
                      (format "it selects codes by rule from ~a, whose codes are not here (give the value set with its expansion)"
                              (string-join missing ", ")))))
  (define (key e) (list (text e 'system) (text e 'version) (text e 'code)))
  (define active (for/hash ([e (in-list (entries (expansion (hash "activeOnly" #t))))]) (values (key e) #t)))
  (define (abstract? e)
    (for/or ([p (in-list (items e 'property))])
      (and (equal? (hash-ref p 'code #f) not-selectable) (eq? (hash-ref p 'valueBoolean #f) #t))))
  (hash-set vs 'expansion
            (hash-set whole 'contains
                      (for/list ([e (in-list (entries whole))])
                        (let* ([e (if (abstract? e) (hash-set e 'abstract #t) e)])
                          (if (hash-ref active (key e) #f) e (hash-set e 'inactive #t)))))))
;; the service's parameter that makes it refuse what it cannot answer (a lazy require gives
;; procedures alone), asked of this module's own instance of the service whatever namespace is current
(define (strict-parameter)
  (parameterize ([current-namespace (variable-reference->empty-namespace (#%variable-reference))])
    (dynamic-require 'fhir/terminology/service 'current-terminology-strict?)))

;; ---- a concept map -----------------------------------------------------------------------------------
(define concept-map-columns
  (map (lambda (n) (cons n "TEXT"))
       '("source_system" "source_version" "source_code" "source_display"
         "target_system" "target_version" "target_code" "target_display" "relationship")))

;; canonical-cells : hash key -> (list system version)   a group's `source` or `target`, split
(define (canonical-cells g key)
  (define c (hash-ref g key #f))
  (if (string? c) (list (canonical-url c) (or (canonical-version c) 'null)) (list 'null 'null)))

;; concept-map-relation : ConceptMap -> Relation   its groups' mappings. `group.unmapped` makes no
;; row (the page: the table carries the map's explicit mappings only)
(define (concept-map-relation cm)
  (define (no-row fmt . args)
    (undetermined "the mappings of the concept map ~a cannot be told as rows: ~a" (named cm) (apply format fmt args)))
  (relation
   concept-map-columns
   (first-of-each
    (for*/list ([g (in-list (items cm 'group))]
                [source (in-value (if (stated? g 'source) (canonical-cells g 'source) (no-row "a group names no source system")))]
                [target (in-value (canonical-cells g 'target))]
                [e (in-list (items g 'element))]
                [row (in-list (element-rows e source target no-row))])
      row)
    ;; (two rows that differ in a display alone are one mapping)
    (lambda (r) (list (list-ref r 0) (list-ref r 1) (list-ref r 2) (list-ref r 4) (list-ref r 5) (list-ref r 6) (list-ref r 8))))))

;; element-rows : element source-cells target-cells refuse -> rows
(define (element-rows e source target no-row)
  (when (stated? e 'valueSet) (no-row "an element maps the value set ~a, not a code" (hash-ref e 'valueSet)))
  (unless (stated? e 'code) (no-row "an element names no code"))
  (define code (hash-ref e 'code))
  (define from (append source (list code (text e 'display))))
  (append
   (if (eq? (hash-ref e 'noMap #f) #t) (list (append from target '(null null null))) '())
   (for/list ([t (in-list (items e 'target))])
     (define (no-target what) (no-row "a target of `~a` ~a" code what))
     (cond [(stated? t 'valueSet) (no-target (format "is the value set ~a, not a code" (hash-ref t 'valueSet)))]
           [(stated? t 'dependsOn) (no-target "holds only under a condition (`dependsOn`)")]
           [(stated? t 'product) (no-target "has further outputs (`product`)")]
           [(not (stated? t 'code)) (no-target "names no code")]
           [(not (stated? t 'relationship))
            (no-target (if (stated? t 'equivalence)
                           "states `equivalence`, as maps did before FHIR R5, where the table needs R5's `relationship`"
                           "states no relationship"))])
     (append from target (list (text t 'code) (text t 'display) (text t 'relationship))))))

;; ---- either --------------------------------------------------------------------------------------------
(define (terminology-relation r [supporting '()])
  (cond [(equal? (hash-ref r 'resourceType) "ConceptMap") (concept-map-relation r)]
        [(hash? (hash-ref r 'expansion #f)) (expansion-relation r)]
        [else (expansion-relation (expanded r supporting))]))

(module+ test
  (require rackunit json)
  (define (rows r [supporting '()]) (relation-rows (terminology-relation r supporting)))
  (define (said thunk) (with-handlers ([exn:fail:relation? exn-message]) (thunk) "no failure"))
  (define (value-set expansion) (hasheq 'resourceType "ValueSet" 'url "http://x/ValueSet/v" 'version "2026" 'expansion expansion))
  (define (entry code . more) (apply hasheq 'system "http://s" 'code code more))
  (define (concept-map . groups) (hasheq 'resourceType "ConceptMap" 'url "http://x/ConceptMap/m" 'group groups))

  (test-case "the draft's own value set: nested members, its abstract heading left out"
    (define vs
      (string->jsexpr #<<JSON
{"resourceType":"ValueSet","url":"http://example.org/ValueSet/cardiovascular-disease","version":"2026","status":"active",
 "expansion":{"timestamp":"2026-09-16T00:00:00Z","total":3,"contains":[{"abstract":true,"display":"Ischaemic heart disease","contains":[
  {"system":"http://snomed.info/sct","version":"http://snomed.info/sct/900000000000207008/version/20260201","code":"22298006","display":"Myocardial infarction"},
  {"system":"http://hl7.org/fhir/sid/icd-10","version":"2019","code":"I21","display":"Acute myocardial infarction"}]}]}}
JSON
                      ))
    (check-equal? (map car (relation-columns (terminology-relation vs))) '("system" "version" "code" "display" "inactive"))
    (check-equal? (rows vs)
                  '(("http://snomed.info/sct" "http://snomed.info/sct/900000000000207008/version/20260201" "22298006" "Myocardial infarction" null)
                    ("http://hl7.org/fhir/sid/icd-10" "2019" "I21" "Acute myocardial infarction" null))))

  (test-case "the draft's own concept map: a version split from its system, a code with no mapping kept"
    (define cm
      (string->jsexpr #<<JSON
{"resourceType":"ConceptMap","url":"http://example.org/ConceptMap/sct-to-icd10","version":"2026","status":"active",
 "group":[{"source":"http://snomed.info/sct","target":"http://hl7.org/fhir/sid/icd-10|2019","element":[
  {"code":"22298006","display":"Myocardial infarction","target":[{"code":"I21","display":"Acute myocardial infarction","relationship":"equivalent"}]},
  {"code":"73211009","display":"Diabetes mellitus","target":[{"code":"E14","display":"Unspecified diabetes mellitus","relationship":"source-is-broader-than-target"}]},
  {"code":"102499006","display":"Fit and well","noMap":true}]}]}
JSON
                      ))
    (check-equal? (rows cm)
                  '(("http://snomed.info/sct" null "22298006" "Myocardial infarction" "http://hl7.org/fhir/sid/icd-10" "2019" "I21" "Acute myocardial infarction" "equivalent")
                    ("http://snomed.info/sct" null "73211009" "Diabetes mellitus" "http://hl7.org/fhir/sid/icd-10" "2019" "E14" "Unspecified diabetes mellitus" "source-is-broader-than-target")
                    ("http://snomed.info/sct" null "102499006" "Fit and well" "http://hl7.org/fhir/sid/icd-10" "2019" null null null))))

  (test-case "a member is one row: a code under two headings once, under two versions twice"
    (check-equal? (rows (value-set (hasheq 'contains (list (entry "a" 'display "A" 'contains (list (entry "b"))) (entry "b" 'display "B")
                                                           (entry "b" 'version "2") (entry "c" 'inactive #t)))))
                  '(("http://s" null "a" "A" null) ("http://s" null "b" null null) ("http://s" "2" "b" null null) ("http://s" null "c" null #t)))
    (check-equal? (rows (value-set (hasheq 'contains '()))) '()))

  (test-case "an expansion that is not whole is refused, not shortened"
    (check-regexp-match #rx"http://x/ValueSet/v[|]2026 cannot be told: its expansion is one page" (said (lambda () (rows (value-set (hasheq 'offset 0 'contains (list (entry "a"))))))))
    (check-regexp-match #rx"lists 1 of its 9 entries" (said (lambda () (rows (value-set (hasheq 'total 9 'contains (list (entry "a"))))))))
    (check-regexp-match #rx"not holding every code"
                        (said (lambda () (rows (value-set (hasheq 'extension (list (hasheq 'url (extension-definition-url ext:valueset-unclosed) 'valueBoolean #t))
                                                                  'contains (list (entry "a"))))))))
    (check-regexp-match #rx"`z` with no system" (said (lambda () (rows (value-set (hasheq 'contains (list (hasheq 'code "z")))))))))

  (test-case "a mapping no row can hold is refused"
    (define (of target) (said (lambda () (rows (concept-map (hasheq 'source "http://s" 'element (list (hasheq 'code "a" 'target (list target)))))))))
    (define plain (hasheq 'code "b" 'relationship "equivalent"))
    (check-equal? (of plain) "no failure")
    (check-regexp-match #rx"dependsOn" (of (hash-set plain 'dependsOn (list (hasheq 'attribute "x")))))
    (check-regexp-match #rx"product" (of (hash-set plain 'product (list (hasheq 'attribute "x")))))
    (check-regexp-match #rx"value set http://v" (of (hasheq 'valueSet "http://v" 'relationship "equivalent")))
    (check-regexp-match #rx"before FHIR R5" (of (hasheq 'code "b" 'equivalence "equal")))
    (check-regexp-match #rx"no source system" (said (lambda () (rows (concept-map (hasheq 'element (list (hasheq 'code "a" 'noMap #t))))))))
    (check-regexp-match #rx"maps the value set" (said (lambda () (rows (concept-map (hasheq 'source "http://s" 'element (list (hasheq 'valueSet "http://v")))))))))

  (test-case "one mapping is one row; group.unmapped makes none"
    (define e (hasheq 'code "a" 'target (list (hasheq 'code "b" 'relationship "equivalent") (hasheq 'code "b" 'display "B" 'relationship "equivalent")
                                              (hasheq 'code "b" 'relationship "related-to"))))
    (check-equal? (map last (rows (concept-map (hasheq 'source "http://s" 'element (list e e) 'unmapped (hasheq 'mode "fixed" 'code "z"))))) '("equivalent" "related-to")))

  (test-case "a definition is expanded: imports and code systems found among what the caller holds"
    (define cs
      (hasheq 'resourceType "CodeSystem" 'url "http://t" 'version "1" 'status "active" 'content "complete"
              'concept (list (hasheq 'code "top" 'display "Top" 'property (list (hasheq 'code "notSelectable" 'valueBoolean #t))
                                     'concept (list (hasheq 'code "one" 'display "One")
                                                    (hasheq 'code "old" 'display "Old" 'property (list (hasheq 'code "inactive" 'valueBoolean #t))))))))
    (define by-rule
      (hasheq 'resourceType "ValueSet" 'url "http://x/ValueSet/rule" 'status "active"
              'compose (hasheq 'include (list (hasheq 'system "http://t" 'filter (list (hasheq 'property "concept" 'op "is-a" 'value "top")))))))
    (define importing
      (hasheq 'resourceType "ValueSet" 'url "http://x/ValueSet/importing" 'status "active"
              'compose (hasheq 'include (list (hasheq 'valueSet (list "http://x/ValueSet/rule"))))))
    (define members '(("http://t" "1" "one" "One" null) ("http://t" "1" "old" "Old" #t)))
    (check-equal? (rows by-rule (list cs)) members)
    (check-equal? (rows importing (list cs by-rule)) members)
    ;; what it needs is not here: refused, naming it
    (check-regexp-match #rx"selects codes by rule from http://t, whose codes are not here" (said (lambda () (rows by-rule))))
    (check-regexp-match #rx"http://x/ValueSet/rule" (said (lambda () (rows importing))))
    (check-regexp-match #rx"neither an expansion nor a definition" (said (lambda () (rows (hasheq 'resourceType "ValueSet" 'url "http://x/ValueSet/e")))))))
