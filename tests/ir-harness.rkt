#lang racket/base

;;; ir-harness.rkt — views through the Core IR (ir.rkt) held to the engine (view.rkt), case by case.
;;;
;;; A Case is (vcase Label View Resources): a ViewDefinition and resources, both as JSON. Every arm
;;; reads the view strictly (a view the model refuses is no case) and the resources leniently into
;;; FRESH nodes (a node remembers what was read of it), runs it, and answers an Outcome:
;;;   (list Result Reads)
;;;   Result : (list 'rows Rows) | (list 'error Kind Message)   the rows (view.rkt's: ordered
;;;            alists), or what was raised: Kind 'view (exn:fail:view), a FHIRPath error's kind, or
;;;            'fail; Message its message
;;;   Reads  : (listof Drops)   per resource, what its lenient read left out of what was read of it
;;;            (fhir/serialize/lenient `node-drops #:read-only? #t`): the read log's material
;;; An Arm is one of
;;;   engine            view.rkt's engine, with the FHIRPath passes in force (fhirpath's default: all)
;;;   engine/none       the engine, its paths through no FHIRPath pass
;;;   sof-tree          the row-program on the reference back end, no pass of either kind
;;;   sof-closure       the row-program staged, no pass
;;;   sof-tree+passes sof-closure+passes   every FHIRPath pass on every path, every row pass
;;;   tiered            `eval-view` as a program has it by default, on both sides of its switch: with
;;;                     a budget nothing reaches (the engine's side) and with none, for a call of any
;;;                     size (the row-program's),
;;;                     every pass in force; the two RESULTS must be one (the reads of the row-
;;;                     program's side are held as the +passes arms' are)
;;; The RESULTS of every arm must be the engine's. The READS: sof-tree and sof-closure must read what
;;; engine/none reads, the +passes arms what engine reads (`read-differences` counts the cases that
;;; do not, by arm).
;;; Every case's program is verified (ir/run.rkt `row-problems`), without passes and with all of
;;; them: a problem is a Difference of the arm 'verify.

(require racket/list racket/match racket/string json
         (only-in fhir/serialize/from-json from-json)
         (only-in fhir/result/result ok? ok-value)
         (only-in fhir/serialize/lenient node-drops)
         (only-in fhir/ir/harness differential ir-case report report-differences report-cases report-text
                  difference difference-label difference-arm difference-reference difference-got shrink)
         (only-in fhirpath/error exn:fp? exn:fp-kind)
         (only-in fhirpath/ir/optimize current-ir-passes pass-order)
         (only-in sql-on-fhir/view eval-view current-view-engine current-view-compile-after current-view-least-call
                  exn:fail:view?)
         (only-in sql-on-fhir/ir current-ir-arm view-program)
         (only-in sql-on-fhir/ir/run row-problems)
         (only-in sql-on-fhir/ir/passes current-row-passes row-pass-order)
         (only-in sql-on-fhir/operations $sql-run)
         (only-in sql-on-fhir/workspace with-unread)
         (only-in fhir/operation exn:fail:operation?)
         (only-in (submod fhir/ir/passes unchecked) pass-names))

(provide (struct-out vcase) all-arms run-arm compare-arms read-differences arm-passes typed-view
         result-of operations-dump quick-cases)

(struct vcase (label view resources) #:transparent)

;; all-arms : (listof Arm)   the reference first
(define all-arms '(engine sof-tree sof-closure sof-tree+passes sof-closure+passes engine/none tiered))
(define all-fhirpath-passes (map car pass-order))
(define (all-row-passes) (pass-names row-pass-order))

;; typed-view : view JSON -> node | #f   strictly, as the suite's harness reads it
(define (typed-view js)
  (define r (from-json (hash-set (hash-remove js 'resourceDefinition) 'resourceType "ViewDefinition")))
  (and (ok? r) (ok-value r)))
;; fresh : (listof JSON) -> (listof node)   read leniently, every time anew
(define (fresh rs) (for*/list ([j (in-list rs)] [r (in-value (from-json j #:lenient? #t))] #:when (ok? r)) (ok-value r)))

;; arm-passes : Arm -> (values (listof Symbol) (listof Symbol))   the FHIRPath and row passes it runs
(define (arm-passes arm)
  (case arm
    [(engine sof-tree+passes sof-closure+passes tiered) (values all-fhirpath-passes (all-row-passes))]
    [else (values '() '())]))

;; result-of : (-> Rows) -> Result
(define (result-of thunk)
  (with-handlers ([exn:fail? (lambda (e) (list 'error (cond [(exn:fail:view? e) 'view] [(exn:fp? e) (exn:fp-kind e)] [else 'fail])
                                               (exn-message e)))])
    (list 'rows (thunk))))

;; engine-of : Arm -> 'engine | 'ir     back-end-of : Arm -> 'sof-tree | 'sof-closure
(define (engine-of arm) (if (memq arm '(engine engine/none)) 'engine 'ir))
(define (back-end-of arm) (if (memq arm '(sof-tree sof-tree+passes)) 'sof-tree 'sof-closure))

;; run-arm : Arm view-node (listof JSON) -> Outcome   (the tiered arm: both sides of its switch)
(define (run-arm arm view resources)
  (cond [(eq? arm 'tiered)
         (define engine-side (parameterize ([current-view-compile-after (expt 10 15)]) (run-once arm 'tiered view resources)))
         (define ir-side (parameterize ([current-view-compile-after 0] [current-view-least-call 0]) (run-once arm 'tiered view resources)))
         (if (equal? (car engine-side) (car ir-side))
             ir-side
             (list (list 'the-tier-disagrees-with-itself (car engine-side) (car ir-side)) '()))]
        [else (run-once arm (engine-of arm) view resources)]))
;; run-once : Arm Engine view-node (listof JSON) -> Outcome
(define (run-once arm engine view resources)
  (define nodes (fresh resources))
  (define-values (fp rows) (arm-passes arm))
  (define result
    (parameterize ([current-ir-passes fp] [current-row-passes rows]
                   [current-view-engine engine]
                   [current-ir-arm (back-end-of arm)])
      (result-of (lambda () (eval-view view nodes)))))
  (list result (for/list ([n (in-list nodes)]) (node-drops n #:read-only? #t))))

;; verified : view-node -> (listof Problem)   its programs, without passes and with every one
(define (verified view)
  (with-handlers ([exn:fail:view? (lambda (_) '())]           ; refused before any program is made
                  [exn:fail? (lambda (e) (list (exn-message e)))])
    (append (row-problems (view-program view #:passes '() #:row-passes '()))
            (row-problems (view-program view #:passes all-fhirpath-passes #:row-passes (all-row-passes))))))

;; compare-arms : (listof Case) [(listof Arm)] -> (values Report Report Summary)   the results of
;; every arm held to the engine's, every program verified; the reads (as `read-differences` counts
;; them); and what the engine answered, as a Summary: (hash 'rows Natural 'rowless Natural Kind Natural …)
(define (compare-arms cases [arms all-arms])
  (define views (for/hasheq ([c (in-list cases)]) (values c (typed-view (vcase-view c)))))
  (define kept (filter (lambda (c) (hash-ref views c)) cases))
  (define outcomes (make-hasheq))                    ; arm -> (hasheq case -> Outcome): by identity
  (define (run arm c _input)
    (hash-ref! (hash-ref! outcomes arm make-hasheq) c (lambda () (run-arm arm (hash-ref views c) (vcase-resources c)))))
  (define results
    (differential (for/list ([c (in-list kept)]) (ir-case c c #f)) arms
                  #:run run #:same? (lambda (a b) (equal? (car a) (car b)))
                  #:verify (lambda (c) (verified (hash-ref views c)))))
  (define summary
    (for/fold ([h (hasheq)]) ([c (in-list kept)])
      (define o (run (car arms) c #f))
      (define h* (if (ormap pair? (cadr o)) (hash-update h 'with-reads add1 0) h))
      (match (car o)
        [(list 'rows '()) (hash-update h* 'rowless add1 0)]
        [(list 'rows _) (hash-update h* 'rows add1 0)]
        [(list 'error kind _) (hash-update h* kind add1 0)])))
  (values results (read-differences kept arms run) summary))

;; read-differences : (listof Case) (listof Arm) run -> Report   the cases whose reads differ from
;; the engine's of the same passes (the arms without passes: engine/none; with: engine)
(define (read-differences cases arms run)
  (define diffs
    (for*/list ([c (in-list cases)] [arm (in-list arms)] #:unless (memq arm '(engine engine/none))
                [ref-arm (in-value (if (memq arm '(sof-tree sof-closure)) 'engine/none 'engine))]
                #:when (memq ref-arm arms)
                [ref (in-value (cadr (run ref-arm c #f)))] [got (in-value (cadr (run arm c #f)))]
                #:unless (equal? ref got))
      (difference c arm ref got)))
  (report (length cases) arms diffs))

;; ---- the operations, whole ----------------------------------------------------------------------
;; operations-dump : Arm (listof view JSON) (listof JSON) String -> (listof String)
;; every view by $sql-run in every format over the resources (inline), as the arm runs it: each
;; result as its JSON text (or the operation's error), then the unread notes a run of it gave
;; (workspace.rkt `with-unread`: the read log through unread.rkt) — what `raco sql-on-fhir run` prints
(define (operations-dump arm views resources version-name)
  (define-values (fp rows) (arm-passes arm))
  (parameterize ([current-ir-passes fp] [current-row-passes rows]
                 [current-view-engine (engine-of arm)]
                 [current-ir-arm (back-end-of arm)])
    (for*/list ([v (in-list views)] [fmt (in-list '("ndjson" "json" "csv" "fhir"))])
      (define-values (result notes)
        (with-unread v version-name
          (lambda () (with-handlers ([exn:fail:operation? (lambda (e) (format "error: ~a" (exn-message e)))])
                       (jsexpr->string ($sql-run v #:_format fmt #:resource resources))))))
      (format "~a ~a: ~a\n~a" (hash-ref v 'name "?") fmt result (string-join notes "\n")))))

;; quick-cases : (listof Case) Seconds -> (values (listof Case) Natural)   the cases the engine runs
;; within the limit, and how many it did not: a view grown at random may multiply rows past any use
;; (a repeat of children() under a product of forEach), and such a case would take every arm as long
(define (quick-cases cases limit)
  (define-values (quick slow)
    (partition (lambda (c)
                 (define v (typed-view (vcase-view c)))
                 (or (not v)
                     (let ([t (thread (lambda () (run-arm 'engine v (vcase-resources c))))])
                       (or (sync/timeout limit t) (begin (kill-thread t) #f)))))
               cases))
  (values quick (length slow)))
