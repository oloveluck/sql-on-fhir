#lang racket/base

;;; ir-r4-test.rkt — views through the Core IR held to the engine with the data read as FHIR R4 (the
;;; types loaded and pinned before the view model, as cli.rkt does; so everything of the package is
;;; loaded here by name, after them): the eCQM views over the cql package's test data and views grown
;;; at random over US Core's examples (tests/ir-harness.rkt, every arm); and the eCQM views by
;;; $sql-run in every format with the unread notes of each run, a dump that must be byte-identical
;;; between the engine and the IR's route, the passes off on both sides, and on (any note that
;;; differs then is counted and printed). IR_GENERATED sets how many views are grown (default 300).

(require rackunit racket/list racket/string
         (only-in fhir/r4/schemas)
         (only-in fhir/model/registry pin-registered-types!))
(pin-registered-types!)

(define (from-harness name) (dynamic-require 'sql-on-fhir/tests/ir-harness name))
(define compare-arms (from-harness 'compare-arms))
(define operations-dump (from-harness 'operations-dump))
(define vcase (from-harness 'vcase))
(define vcase-label (from-harness 'vcase-label))
(define (from-views name) (dynamic-require 'sql-on-fhir/tests/ir-views name))
(define ecqm-json (from-views 'ecqm-json))
(define ecqm-views (from-views 'ecqm-views))
(define us-core-json (from-views 'us-core-json))
(define of-type (from-views 'of-type))
(define random-view (dynamic-require 'sql-on-fhir/tests/ir-generate 'random-view))
(define view-types (dynamic-require 'sql-on-fhir/tests/ir-generate 'view-types))
(define-values (report-ok? report-text report-differences report-cases difference-arm difference-label)
  (apply values (for/list ([n '(report-ok? report-text report-differences report-cases difference-arm difference-label)])
                  (dynamic-require 'fhir/ir/harness n))))

;; check-group : String (listof Case) -> Void
(define (check-group name cases)
  (define-values (results reads summary) (compare-arms cases))
  (printf "~a: ~a cases ~a, ~a result differences; reads otherwise: ~a\n" name (report-cases results) summary
          (length (report-differences results))
          (for/list ([g (in-list (group-by difference-arm (report-differences reads)))]) (cons (difference-arm (car g)) (length g))))
  (check-true (report-ok? results) (report-text results #:show 3))
  (check-equal? (for/list ([d (in-list (report-differences reads))] #:when (memq (difference-arm d) '(sof-tree sof-closure)))
                  (vcase-label (difference-label d)))
                '()))

(define pool (append ecqm-json us-core-json))
(when (null? ecqm-json) (printf "the cql package is not installed: the eCQM views run over no data\n"))
(check-group "the eCQM views, as R4"
             (for/list ([v (in-list ecqm-views)]) (vcase (hash-ref v 'name) v (of-type ecqm-json (hash-ref v 'resource)))))
(define generated-count (string->number (or (getenv "IR_GENERATED") "300")))
(define quick-cases (from-harness 'quick-cases))
(define-values (generated slow)
  (quick-cases (parameterize ([current-pseudo-random-generator (make-pseudo-random-generator)])
                 (random-seed (string->number (or (getenv "IR_SEED") "20261211")))
                 (for/list ([i (in-range generated-count)])
                   (define type (list-ref view-types (random (length view-types))))
                   (vcase (format "generated ~a" i) (random-view type) (of-type pool (symbol->string type)))))
               5))
(printf "views grown at random, as R4: ~a the engine did not run within 5 s, left out\n" slow)
(check-group "views grown at random over US Core and the eCQM data, as R4" generated)

;; the dump: $sql-run in every format, and the unread notes
(define (dump arm) (operations-dump arm ecqm-views ecqm-json "R4"))
(define engine/none (dump 'engine/none))
(check-equal? (dump 'sof-closure) engine/none "the passes off: the IR's dump is the engine's")
(check-equal? (dump 'sof-tree) engine/none)
(define engine (dump 'engine))
(define with-passes (dump 'sof-closure+passes))
(define differing (for/list ([a (in-list engine)] [b (in-list with-passes)] #:unless (equal? a b)) (cons a b)))
(printf "the dump, as R4: ~a entries, ~a characters; with the passes on, ~a entries differ\n"
        (length engine) (string-length (string-join engine)) (length differing))
(for ([d (in-list differing)]) (printf "  engine: ~a\n  ir:     ~a\n" (car d) (cdr d)))
(check-equal? (length differing) 0)
