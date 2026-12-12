#lang racket/base

;;; ir.rkt — a view through the Core IR (fhir/ir; docs/core-ir.md phase 3): its plan (view.rkt's
;;; `compile-view`, with every refusal the engine makes of a view) lowered to a row-program
;;; (ir/lower.rkt), verified, and run by a back end (ir/run.rkt), its rows pushed to a sink.
;;;
;;; view.rkt's `eval-view` comes here once a process's views have been asked of a thousand resources
;;; (`current-view-engine` 'tiered, the default), or from the first view (SQL_ON_FHIR_ENGINE=ir).
;;; Which back end, and which passes:
;;;   current-ir-arm   'sof-closure (default) | 'sof-tree     SQL_ON_FHIR_IR=tree|closure
;;;   the FHIRPath passes on every path: fhirpath's `current-ir-passes` (FHIRPATH_IR_PASSES)
;;;   the row-program's own passes: `current-row-passes` (ir/passes.rkt; SQL_ON_FHIR_IR_PASSES)
;;; A view node's program, compiled, is kept with the node (by identity) for as long as the type
;;; registry is what it was; a new node is compiled, lowered, verified and staged anew (the paths'
;;; lowerings and closures are kept by FHIRPath per AST and per IR node, so that is the plan's own
;;; cost).

(require racket/contract
         (except-in fhir/ir/ast expr?) fhir/ir/backend
         (only-in fhir/model/node fhir?)
         (only-in fhir/model/registry type-registry-generation)
         (only-in fhirpath/ir/optimize current-ir-passes)
         (submod "view.rkt" plan)
         "ir/lower.rkt" "ir/run.rkt"
         (only-in "ir/passes.rkt" current-row-passes optimize-rows))

(provide (contract-out
          [ir-eval-view   (-> fhir? (listof fhir?) (listof list?))]
          [view-program   (->* (fhir?) (#:passes (listof symbol?) #:row-passes (listof symbol?)) row-program?)]
          [run-program    (-> row-program? (or/c 'sof-tree 'sof-closure) (listof fhir?) hash? (listof list?))]
          [current-ir-arm (parameter/c (or/c 'sof-tree 'sof-closure))]))

;; current-ir-arm : the back end a view runs on through the IR
(define current-ir-arm
  (make-parameter (if (equal? (getenv "SQL_ON_FHIR_IR") "tree") 'sof-tree 'sof-closure)))

;; view-program : ViewDefinition node [#:passes] [#:row-passes] -> RowProgram   compiled (the engine's
;; refusals raised as it raises them), lowered, through the passes, verified
(define (view-program node #:passes [passes (current-ir-passes)] #:row-passes [row-passes (current-row-passes)])
  (define v (compile-view node))
  (verified! (lower-view v passes))
  (define p (program-of v passes row-passes #:verify row-problems))
  (verified! p)
  p)

;; program-of : View (listof Symbol) (listof Symbol) -> RowProgram   each row pass's output checked
;; when it is compiled (`compiled-for` verifies the program the last pass made; a test asks
;; `view-program`, which verifies the lowering and each pass's output)
(define (program-of v passes row-passes #:verify [verify (lambda (_) '())])
  (optimize-rows (lower-view v passes) row-passes #:verify verify))

;; verified! : RowProgram -> Void   a program that does not verify is a fault of the lowering or of a
;; pass, never of the view: refused, naming the problems
(define (verified! p)
  (define problems (row-problems p))
  (unless (null? problems)
    (error 'sql-on-fhir "the Core IR made a row-program that does not verify: ~s" problems)))

;; A Made is (made View Compiled): a view node's plan and its program compiled.
;; made : (ephemeron hasheq node -> (hash (list arm passes row-passes) -> Made)), for the registry
;; generation it was made in: a node run again is not lowered again
(struct made (view compiled))
(define made-table (make-ephemeron-hasheq))
(define made-generation -1)

;; made-of : node -> Made   compiled (refusals raised), lowered, every pass's output verified, the
;; program verified, compiled by the back end in force
(define (made-of node)
  (define now (type-registry-generation))
  (unless (eqv? now made-generation) (hash-clear! made-table) (set! made-generation now))
  (define key (list (current-ir-arm) (current-ir-passes) (current-row-passes)))
  (define known (hash-ref made-table node #hash()))
  (or (hash-ref known key #f)
      (let* ([v (compile-view node)]
             [p (program-of v (current-ir-passes) (current-row-passes))])
        (define c (compiled-for p (current-ir-arm)))
        (define m (made v c))
        (hash-set! made-table node (hash-set known key m))
        m)))

;; compiled-for : RowProgram Symbol -> Compiled   the program verified once — everything the verifier
;; asks, the back end's operations among it (what its `supports?` asks) — then compiled by it
(define (compiled-for p arm)
  (define problems (row-problems p #:backend (if (eq? arm 'sof-tree) 'ir-tree 'ir-closure)))
  (unless (null? problems)
    (error 'sql-on-fhir "the Core IR made a row-program that does not verify: ~s" problems))
  ((backend-compile (backend-named arm)) p))

;; run-program : RowProgram Symbol (listof node) Externals -> (listof Row)
(define (run-program p arm resources consts)
  ((compiled-direct (compiled-for p arm)) (cons resources consts)))

;; ir-eval-view : ViewDefinition node (listof node) -> (listof Row)   what view.rkt's engine answers
(define (ir-eval-view node resources)
  (define m (made-of node))
  ((compiled-direct (made-compiled m)) (cons resources (view-consts (made-view m)))))

(module+ test
  (require rackunit (only-in sql-on-fhir/model/types) (only-in fhir/serialize/from-json from-json) (only-in fhir/result/result ok-value))
  (define node (ok-value (from-json (hasheq 'resourceType "ViewDefinition" 'status "active" 'resource "Patient"
                                            'select (list (hasheq 'column (list (hasheq 'name "id" 'path "id"))))))))
  ;; a node's program is kept per back end and passes: each arm runs its own
  (define (compiled-under arm passes) (parameterize ([current-ir-arm arm] [current-ir-passes passes]) (made-compiled (made-of node))))
  (check-eq? (compiled-under 'sof-tree '()) (compiled-under 'sof-tree '()))
  (check-not-eq? (compiled-under 'sof-tree '()) (compiled-under 'sof-closure '()))
  (check-not-eq? (compiled-under 'sof-closure '()) (compiled-under 'sof-closure '(types)))
  (check-equal? (ir-eval-view node '()) '()))
