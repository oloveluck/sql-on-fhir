#lang racket/base

;;; bench.rkt — what running a view costs, engine against the Core IR's route (EXPERIMENTS.md).
;;;
;;; Read as FHIR R4 (the types loaded and pinned before the view model, as cli.rkt does), three
;;; workloads, each `eval-view` over nodes read anew for every pass (a node remembers what was read
;;; of it, and reading it is part of what a view costs):
;;;   ecqm    five views (patients, observations, encounters, conditions, procedures with a
;;;           unionAll) over the eCQM test data of the cql package (262 resources), ten times a pass
;;;   wide    two wide views (Observations: columns, a forEachOrNull, a unionAll of a forEach;
;;;           Patients: three forEachOrNull) over US Core's examples twenty times (4,600 resources)
;;;   suite   every view of the shared suite over its own resources (small inputs: what a view costs
;;;           to compile shows here), five times a pass
;;; BENCH_ONLY=ecqm,wide runs some of them.
;;; An Arm is (list Name Engine IrArm FhirpathPasses RowPasses): BENCH_ARMS names them (default
;;; engine,ir,ir/none). Every arm of a round is run in turn, rounds alternate the arms, and each
;;; workload reports the least and the median CPU time outside collection of a pass, by arm. A pass's
;;; rows are counted into a checksum that every pass of every arm must give, so an arm that is fast
;;; and wrong fails the run.
;;; BENCH_NEW_VIEWS=1 reads every view anew for each pass (below).
;;   racket tests/bench.rkt [rounds]   (default 25)

(require racket/list racket/string json
         (only-in fhir/r4/schemas)
         (only-in fhir/model/registry pin-registered-types!)
         (only-in fhir/package read-package)
         (only-in fhir/spec-package spec-package-path)
         (only-in fhir/serialize/fast-json fast-read-json)
         (only-in fhir/serialize/from-json from-json)
         (only-in fhir/result/result ok? ok-value))
(pin-registered-types!)
(define eval-view (dynamic-require 'sql-on-fhir/view 'eval-view))
(define current-view-engine (dynamic-require 'sql-on-fhir/view 'current-view-engine))
(define current-ir-arm (dynamic-require 'sql-on-fhir/ir 'current-ir-arm))
(define current-row-passes (dynamic-require 'sql-on-fhir/ir/passes 'current-row-passes))
(define row-pass-order (dynamic-require 'sql-on-fhir/ir/passes 'row-pass-order))
(define pass-names (dynamic-require '(submod fhir/ir/passes unchecked) 'pass-names))
(define current-ir-passes (dynamic-require 'fhirpath/ir/optimize 'current-ir-passes))
(define fp-pass-order (dynamic-require 'fhirpath/ir/optimize 'pass-order))
(define suite-files (dynamic-require 'sql-on-fhir/tests/harness 'suite-files))
(require (prefix-in ir: "ir-views.rkt"))

(define rounds (let ([a (current-command-line-arguments)]) (if (> (vector-length a) 0) (string->number (vector-ref a 0)) 25)))
(define only (let ([v (getenv "BENCH_ONLY")]) (and v (string-split v ","))))

;; ---- arms ---------------------------------------------------------------------------------------
(define all-fp (map car fp-pass-order))
(define (all-rows) (pass-names row-pass-order))
;; arm-named : String -> Arm   engine | tiered (the default of a program: the engine for a process's
;; first thousand resources, then the IR) | engine/none | ir | ir/none | tree | or the general form
;; `<engine|ir|tree>:<FHIRPath passes>:<row passes>`, passes joined by `+`, `-` for none
;; (ir:types:- is the IR with FHIRPath's `types` alone, ir:-:refkey with the row pass alone)
(define (arm-named n)
  (define (names t all) (cond [(equal? t "-") '()] [(equal? t "all") all] [else (map string->symbol (string-split t "+"))]))
  (cond [(equal? n "engine") (list n 'engine 'sof-closure all-fp (all-rows))]
        [(equal? n "tiered") (list n 'tiered 'sof-closure all-fp (all-rows))]
        [(equal? n "engine/none") (list n 'engine 'sof-closure '() '())]
        [(equal? n "ir") (list n 'ir 'sof-closure all-fp (all-rows))]
        [(equal? n "ir/none") (list n 'ir 'sof-closure '() '())]
        [(equal? n "tree") (list n 'ir 'sof-tree all-fp (all-rows))]
        [(regexp-match #rx"^(engine|ir|tree):([^:]*):([^:]*)$" n)
         => (lambda (m) (list n (if (equal? (cadr m) "engine") 'engine 'ir) (if (equal? (cadr m) "tree") 'sof-tree 'sof-closure)
                              (names (caddr m) all-fp) (names (cadddr m) (all-rows))))]
        [else (error 'bench "no arm ~a" n)]))
(define arms (map arm-named (string-split (or (getenv "BENCH_ARMS") "engine,ir,ir/none") ",")))
(define (with-arm arm thunk)
  (parameterize ([current-view-engine (list-ref arm 1)] [current-ir-arm (list-ref arm 2)]
                 [current-ir-passes (list-ref arm 3)] [current-row-passes (list-ref arm 4)])
    (thunk)))

;; ---- material -----------------------------------------------------------------------------------
(define (typed js) (let ([r (from-json js #:lenient? #t)]) (and (ok? r) (ok-value r))))
(define (strict js) (ok-value (from-json js)))
(define of-type ir:of-type)

(define ecqm-views (map strict ir:ecqm-views))
(define wide-views (map strict ir:wide-views))
(define ecqm-json ir:ecqm-json)
(define big-json (append* (for/list ([i 20]) ir:us-core-json)))
(define suite-jobs
  (for*/list ([f (in-list (suite-files))]
              [s (in-value (call-with-input-file f read-json))]
              [t (in-list (hash-ref s 'tests '()))]
              [r (in-value (from-json (hash-set (hash-ref t 'view) 'resourceType "ViewDefinition")))]
              #:when (ok? r))
    (cons (ok-value r) (hash-ref s 'resources '()))))

(define (fhir-type-of v) (string->symbol ((dynamic-require 'fhir/model/leaf 'pv) ((dynamic-require 'fhir/model/node 'fhir-ref) v 'resource))))
;; A Workload is (list name jobs repeat): jobs (listof (cons view-node resources-JSON))
(define workloads
  (filter (lambda (w) (or (not only) (member (car w) only)))
          (list (list "ecqm" (for/list ([v ecqm-views]) (cons v (of-type ecqm-json (symbol->string (fhir-type-of v))))) 10)
                (list "wide" (for/list ([v wide-views]) (cons v (of-type big-json (symbol->string (fhir-type-of v))))) 1)
                (list "suite" suite-jobs 5))))

(define (~r s) (string-append s (make-string (max 0 (- 14 (string-length s))) #\space)))
;; fresh-views? : BENCH_NEW_VIEWS=1 reads each view anew for every pass too, as `view-rows` does (the
;; IR's route keeps a view node's program with the node: with the same node it is not compiled again)
(define fresh-views? (equal? (getenv "BENCH_NEW_VIEWS") "1"))
(define node->jsexpr (dynamic-require 'fhir/serialize/to-json 'node->jsexpr))
(define (again v) (if fresh-views? (strict (node->jsexpr v)) v))
;; pass : Workload -> (values Natural ms)   one pass over fresh nodes: its checksum, its CPU time
(define (pass w)
  (define jobs (for*/list ([_ (in-range (caddr w))] [j (in-list (cadr w))]) (cons (again (car j)) (filter-map typed (cdr j)))))
  (collect-garbage 'minor)
  (define c0 (current-process-milliseconds)) (define g0 (current-gc-milliseconds))
  (define sum (for/sum ([j (in-list jobs)]) (with-handlers ([exn:fail? (lambda (_) 1000003)]) (length (eval-view (car j) (cdr j))))))
  (values sum (- (current-process-milliseconds) c0 (- (current-gc-milliseconds) g0))))

(for ([w (in-list workloads)])
  (define times (make-hash))
  (define sums (make-hash))
  (for ([arm (in-list arms)]) (with-arm arm (lambda () (pass w))))      ; warm: compile, lower, load
  (for* ([r (in-range rounds)] [arm (in-list (if (even? r) arms (reverse arms)))])
    (define-values (sum ms) (with-arm arm (lambda () (pass w))))
    (hash-update! times (car arm) (lambda (l) (cons ms l)) '())
    (hash-set! sums (cons (car arm) sum) #t))
  (define checksums (remove-duplicates (map cdr (hash-keys sums))))
  (unless (= (length checksums) 1) (error 'bench "~a: the arms disagree: ~a" (car w) (hash-keys sums)))
  (printf "~a (checksum ~a):\n" (car w) (car checksums))
  (for ([arm (in-list arms)])
    (define ts (sort (hash-ref times (car arm)) <))
    (printf "  ~a  least ~a ms  median ~a ms\n" (~r (car arm)) (car ts) (list-ref ts (quotient (length ts) 2)))))
