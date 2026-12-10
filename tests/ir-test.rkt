#lang racket/base

;;; ir-test.rkt — views through the Core IR held to the engine (tests/ir-harness.rkt), in this
;;; package's own process (the view model's FHIR, R6): the shared suite's views over their resources,
;;; the IG's example views, the document's (LANGUAGE.md) examples, and views grown at random
;;; (tests/ir-generate.rkt) over the suite's resources and US Core's examples, every difference shrunk.
;;; IR_GENERATED sets how many views are grown (default 400; a one-off run asks 20,000), IR_SEED the
;;; seed. Every arm must answer the engine's results; the arms without passes must read what the
;;; engine reads without passes; what the arms with passes read otherwise is counted and printed.

(require rackunit racket/list racket/string racket/file racket/runtime-path json
         (only-in fhir/package read-package)
         (only-in fhir/spec-package spec-package-path)
         (only-in fhir/ir/harness report-differences report-text report-ok? report-cases shrink
                  difference-label difference-arm)
         (only-in sql-on-fhir/model/types)
         "harness.rkt" "ir-harness.rkt" "ir-generate.rkt")

(define-runtime-path document "../LANGUAGE.md")
(define-runtime-path ig-package "../spec/hl7.fhir.uv.sql-on-fhir.tgz")

;; ---- the material --------------------------------------------------------------------------------
(define suite (for/list ([f (in-list (suite-files))]) (call-with-input-file f read-json)))
(define suite-resources (remove-duplicates (append-map (lambda (s) (hash-ref s 'resources '())) suite)))
(define us-core (let-values ([(_m _r exs) (read-package (spec-package-path "hl7.fhir.us.core.tgz"))])
                  (for/list ([e (in-list exs)]) (if (pair? e) (cdr e) e))))
;; damaged : JSON -> JSON   a resource whose lenient read leaves things out — every date a day its
;; month lacks, an element no type has in every object — so the reads have something to say
(define (damaged j)
  (cond [(hash? j) (for/fold ([h (hash-set j 'unknownElement "x")]) ([(k v) (in-hash j)]) (hash-set h k (damaged v)))]
        [(list? j) (map damaged j)]
        [(and (string? j) (regexp-match? #px"^[0-9]{4}-[0-9]{2}-[0-9]{2}" j)) (string-append (substring j 0 8) "30" (substring j 10))]
        [else j]))
(define pool (let ([clean (append suite-resources us-core)])
               (append clean (for/list ([r (in-list clean)] [i (in-naturals)] #:when (even? i))
                               (hash-set (damaged r) 'resourceType (hash-ref r 'resourceType))))))
(define (of-type type) (filter (lambda (r) (equal? (hash-ref r 'resourceType #f) (format "~a" type))) pool))
;; with-others : type -> resources   the type's, and a few of other types (the engine reads only its own)
(define (with-others type) (append (of-type type) (take (filter (lambda (r) (not (equal? (hash-ref r 'resourceType #f) (format "~a" type)))) pool) 3)))

(define suite-cases
  (for*/list ([s (in-list suite)] [t (in-list (hash-ref s 'tests '()))])
    (vcase (format "suite: ~a" (hash-ref t 'title "?")) (hash-ref t 'view) (hash-ref s 'resources '()))))
(define ig-cases
  (let-values ([(_m _r exs) (read-package ig-package)])
    (for/list ([e (in-list exs)] #:when (equal? (hash-ref (cdr e) 'resourceType #f) "ViewDefinition"))
      (vcase (format "IG example: ~a" (car e)) (cdr e) (with-others (string->symbol (hash-ref (cdr e) 'resource "Patient")))))))
(define document-cases
  (let* ([text (file->string document)]
         [blocks (regexp-match* #px"```json\n(.*?)\n```" text #:match-select cadr)])
    (for*/list ([b (in-list blocks)] [j (in-value (with-handlers ([exn:fail? (lambda (_) #f)]) (string->jsexpr b)))]
                #:when (and (hash? j) (equal? (hash-ref j 'resourceType #f) "ViewDefinition")))
      (vcase "LANGUAGE.md example" j (with-others (string->symbol (hash-ref j 'resource "Patient")))))))

(define generated-count (string->number (or (getenv "IR_GENERATED") "400")))
(define seed (string->number (or (getenv "IR_SEED") "20261210")))
(define generated-cases
  (parameterize ([current-pseudo-random-generator (make-pseudo-random-generator)])
    (random-seed seed)
    (for/list ([i (in-range generated-count)])
      (define type (list-ref view-types (random (length view-types))))
      (vcase (format "generated ~a" i) (random-view type) (with-others type)))))

;; written-cases : what generation reaches too seldom — a forEach whose items are of a type the
;; lowering can only bound (contained resources: Resource; a choice's members), checked against each
;; item's own type when it runs, as the engine checks them
(define with-contained
  (hasheq 'resourceType "Patient" 'id "p"
          'contained (list (hasheq 'resourceType "Organization" 'id "o" 'name "Acme")
                           (hasheq 'resourceType "Observation" 'id "x" 'status "final" 'code (hasheq 'text "t")))
          'extension (list (hasheq 'url "u" 'valueQuantity (hasheq 'value 1)) (hasheq 'url "v" 'valueAge (hasheq 'value 2 'unit "a")))))
(define (written name . selects)
  (vcase (format "written: ~a" name) (hasheq 'resourceType "ViewDefinition" 'status "active" 'resource "Patient" 'select selects)
         (list with-contained)))
(define written-cases
  (list (written "contained, an element one of them has" (hasheq 'forEach "contained" 'column (list (hasheq 'name "n" 'path "name"))))
        (written "contained, an element neither has" (hasheq 'forEach "contained" 'column (list (hasheq 'name "n" 'path "status"))))
        (written "contained, id" (hasheq 'forEach "contained" 'column (list (hasheq 'name "i" 'path "id"))))
        (written "contained, ofType" (hasheq 'forEach "contained.ofType(Organization)" 'column (list (hasheq 'name "n" 'path "name"))))
        (written "a choice's members" (hasheq 'forEach "extension.value" 'column (list (hasheq 'name "v" 'path "value") (hasheq 'name "u" 'path "unit"))))
        (written "a choice narrowed" (hasheq 'forEach "extension.value.ofType(Quantity)" 'column (list (hasheq 'name "v" 'path "value") (hasheq 'name "u" 'path "unit"))))
        (written "a null row's column of several items: the first" (hasheq 'forEachOrNull "link" 'column (list (hasheq 'name "c" 'path "'x' | 'y'"))))
        (written "%resource and %context in a forEach: the item" (hasheq 'forEach "contained" 'column (list (hasheq 'name "r" 'path "%resource.id") (hasheq 'name "c" 'path "%context.id") (hasheq 'name "t" 'path "%rootResource.id"))))
        (written "a choice's member named in a forEach (FHIRPath's lenient reading)" (hasheq 'forEach "extension" 'column (list (hasheq 'name "q" 'path "valueQuantity.value"))))
        (written "a repeat over contained" (hasheq 'repeat (list "contained") 'column (list (hasheq 'name "i" 'path "id"))))))

;; ---- the law -------------------------------------------------------------------------------------
;; check-group : String (listof Case) -> Void
(define (check-group name cases)
  (define-values (results reads summary) (compare-arms cases))
  (printf "~a: ~a cases ~a, ~a result differences; reads otherwise: ~a\n" name (report-cases results) summary
          (length (report-differences results))
          (let ([by-arm (group-by difference-arm (report-differences reads))])
            (for/list ([g (in-list by-arm)]) (cons (difference-arm (car g)) (length g)))))
  (unless (report-ok? results)
    ;; shrink the first difference of a generated view before saying it
    (define d (car (report-differences results)))
    (define c (difference-label d))
    (define small
      (shrink (vcase-view c) smaller
              (lambda (v) (let-values ([(r _ _s) (compare-arms (list (vcase (vcase-label c) v (vcase-resources c))) (list 'engine (difference-arm d)))])
                            (not (report-ok? r))))))
    (printf "shrunk: ~a\n" (jsexpr->string small)))
  (check-true (report-ok? results) (report-text results #:show 3))
  (check-equal? (for/list ([d (in-list (report-differences reads))] #:when (memq (difference-arm d) '(sof-tree sof-closure))) (vcase-label (difference-label d)))
                '() "the arms without passes read what the engine reads without passes"))

(check-group "the shared suite" suite-cases)
(check-group "written" written-cases)
(check-group "the IG's example views" ig-cases)
(check-group "LANGUAGE.md's examples" document-cases)
(let-values ([(quick slow) (quick-cases generated-cases 5)])
  (printf "views grown at random: ~a the engine did not run within 5 s, left out\n" slow)
  (check-group "views grown at random" quick))

;; ---- the eCQM views over the cql package's test data, read as R6 (R4 data: elements R6 does not
;; have are left out, so the read log has much to say) -------------------------------------------
(require (prefix-in views: "ir-views.rkt"))
(when (null? views:ecqm-json) (printf "the cql package is not installed: the eCQM views run over no data\n"))
(check-group "the eCQM views, as R6"
             (for/list ([v (in-list views:ecqm-views)]) (vcase (hash-ref v 'name) v (views:of-type views:ecqm-json (hash-ref v 'resource)))))
(define (dump arm) (operations-dump arm views:ecqm-views views:ecqm-json "R6"))
(define engine/none (dump 'engine/none))
(check-equal? (dump 'sof-closure) engine/none "the passes off: the IR's dump is the engine's")
(check-equal? (dump 'sof-tree) engine/none)
(define engine-dump (dump 'engine))
(define with-passes (dump 'sof-closure+passes))
(define differing (for/list ([a (in-list engine-dump)] [b (in-list with-passes)] #:unless (equal? a b)) (cons a b)))
(printf "the dump, as R6: ~a entries, ~a characters, ~a unread notes; with the passes on, ~a entries differ\n"
        (length engine-dump) (string-length (string-join engine-dump))
        (for/sum ([e (in-list engine-dump)]) (length (cdr (string-split e "\n"))))
        (length differing))
(for ([d (in-list differing)]) (printf "  engine: ~a\n  ir:     ~a\n" (car d) (cdr d)))
(check-equal? (length differing) 0)
