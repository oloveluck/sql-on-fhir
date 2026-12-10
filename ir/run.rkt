#lang racket/base

;;; ir/run.rkt — a view's row-program run (docs/core-ir.md phase 3): two back ends registered with
;;; fhir/ir/backend,
;;;   sof-tree     the reference: the Rows walked at every run, each path by FHIRPath's ir-tree
;;;   sof-closure  the same recursion staged: the Rows compiled once to closures, each path by
;;;                FHIRPath's ir-closure (its closure per IR node)
;;; both reading data through FHIRPath's Input protocol and its catalogue (sql-on-fhir's sof.checked
;;; among it: ir/catalogue.rkt).
;;;
;;; An Input is (cons Resources Externals): the resources (FHIR nodes) and the view's constants, by
;;; name (String -> a one-item collection), as view.rkt's `constants-env` makes them. A run pushes
;;; each row to the sink, in order: a Row is view.rkt's, an ordered (listof (cons Symbol jsexpr)).
;;;
;;; THE SEMANTICS, which are view.rkt's engine's, rule for rule:
;;;   A resource of the program's type whose every where holds gives the program's Rows at it, row
;;;   index 0. A where holds when its value is [true]; empty fails it; anything else is the error
;;;   "where path must resolve to a boolean". The wheres are tested in order, up to the first that
;;;   fails.
;;;   Every path is evaluated with its focus a one-item collection, the environment's root that
;;;   collection, the constants and %rowIndex (the index) as externals, a scope of its own.
;;;   (columns c …)   one row; each column in order, its cell: a collection column every item,
;;;                   else null for none, the item for one, and for several the error "column X:
;;;                   path yields N items without collection=true"
;;;   (for (each X or-null) body)   X's items (TOLERANT: an error whose message says "no element" is
;;;                   no items): the body's rows at each item in order, the index its position;
;;;                   none: or-null's rows (index 0), or no row
;;;   (for (repeat Xs) body)        every item the paths reach (each TOLERANT, index 0), depth first,
;;;                   each before what is reached from it; the body's rows at each, the index its
;;;                   position in that order
;;;   (product parts) each part's rows computed in order, every one of them, THEN combined: the
;;;                   error a later part raises is raised whatever an earlier one gave (the engine
;;;                   computes every row-set before the product)
;;;   (union bs)      each branch's rows, in order
;;;   (null-row c …)  one row: each column over the EMPTY collection, index 0; an error is no
;;;                   items; a column that is no collection takes the first of several
;;; A Partial is part of a row, its cells in column order with their names: (listof (cons Symbol
;;; jsexpr)), made where the cells are; the product joins partials (`append` copies the earlier ones
;;; and shares the last, as the engine's does: a row is never built twice).

(require racket/match racket/list
         fhir/ir/ast fhir/ir/backend
         (only-in fhir/ir/check verify)
         (only-in fhir/ir/schema-check fhir-step-problem)
         (only-in fhir/model/node fhir-type)
         (submod fhirpath/environment unchecked)
         (only-in fhirpath/value item->system)
         (only-in fhirpath/ir/tree tree-eval)
         (only-in fhirpath/ir/closure closure-compile)
         (only-in (submod "../view.rkt" plan) item->jsexpr)
         "catalogue.rkt")

(provide tree-rows-run closure-rows-compile sof-supports? row-problems)

;; ---- what both back ends share ------------------------------------------------------------------
;; row-problems : Program [#:backend Symbol] -> (listof Problem)   the verifier, as a row-program of
;; this language asks it (with a back end: every operation implemented for it)
(define (row-problems p #:backend [b #f])
  (verify p #:addressed? #t #:dialect sof-dialect #:step-check fhir-step-problem #:backend b))

;; sof-supports? : Symbol -> Program -> Boolean   a row-program that verifies, every operation
;; implemented for the FHIRPath back end its paths run on
(define ((sof-supports? fhirpath-backend) p)
  (and (row-program? p)
       (null? (verify p #:addressed? #t #:dialect sof-dialect #:step-check fhir-step-problem #:backend fhirpath-backend))))

;; run-env : Coll Externals -> Env   a path's environment: its root the focus, a scope of its own
(define (run-env focus ext) (env focus 0 '() (box (hash)) ext focus))

;; ext-table : Externals -> (Natural -> Externals)   the constants with %rowIndex, one table per index
(define (ext-table consts)
  (define by-index (make-hasheqv))
  (lambda (i) (or (hash-ref by-index i #f)
                  (let ([e (hash-set consts "rowIndex" (list i))]) (hash-set! by-index i e) e))))

;; where-holds? : Coll -> Boolean
(define (where-holds? coll)
  (define v (map item->system coll))
  (cond [(null? v) #f]
        [(and (null? (cdr v)) (boolean? (car v))) (car v)]
        [else (error 'eval-view "where path must resolve to a boolean, got ~a" v)]))

;; cell : Column Coll -> jsexpr
(define (cell c items)
  (cond [(row-column-collection? c) (map item->jsexpr items)]
        [(null? items) 'null]
        [(null? (cdr items)) (item->jsexpr (car items))]
        [else (error 'eval-view "column ~a: path yields ~a items without collection=true" (row-column-name c) (length items))]))

;; null-cell : Column (-> Coll) -> jsexpr   a column of the row over no focus
(define (null-cell c thunk)
  (define items (with-handlers ([exn:fail? (lambda (_) '())]) (thunk)))
  (cell c (if (or (row-column-collection? c) (null? items)) items (list (car items)))))

;; tolerant : (-> Coll) -> Coll   an iteration's path: "no element" is no items
(define (tolerant thunk)
  (with-handlers ([(lambda (e) (and (exn:fail? e) (regexp-match? #px"no element" (exn-message e)))) (lambda (_) '())])
    (thunk)))

;; reached : (Item -> (listof Coll)) Item -> (listof Item)   a repeat's items: from the focus, what
;; each path reaches, depth first, each item before what is reached from it
(define (reached children-by-path focus)
  (let walk ([node focus])
    (append* (for*/list ([coll (in-list (children-by-path node))] [child (in-list coll)])
               (cons child (walk child))))))

;; product : (listof (listof Partial)) -> (listof Partial)   view.rkt's: the first set varying slowest
(define (product sets)
  (for/fold ([rows (list '())]) ([set (in-list sets)])
    (for*/list ([base (in-list rows)] [add (in-list set)]) (append base add))))


;; ---- sof-tree: the reference --------------------------------------------------------------------
;; tree-rows-run : RowProgram Input Sink -> Void
(define (tree-rows-run p input sink)
  (match-define (row-program _ type wheres rows) p)
  (define ext (ext-table (cdr input)))
  (define (at x focus idx) (let ([fc (list focus)]) (tree-eval x fc (run-env fc (ext idx)))))
  ;; rows-at : Rows Item Natural -> (listof Partial)
  (define (rows-at r focus idx)
    (match r
      [(rows-columns cs) (list (for/list ([c (in-list cs)]) (cons (row-column-name c) (cell c (at (row-column-expr c) focus idx)))))]
      [(rows-null cs) (list (for/list ([c (in-list cs)])
                              (cons (row-column-name c) (null-cell c (lambda () (tree-eval (row-column-expr c) '() (run-env '() (ext 0))))))))]
      [(rows-for (iter-each x or-null) body)
       (define items (tolerant (lambda () (at x focus idx))))
       (cond [(pair? items) (append* (for/list ([f (in-list items)] [i (in-naturals)]) (rows-at body f i)))]
             [or-null (rows-at or-null #f 0)]
             [else '()])]
      [(rows-for (iter-repeat xs) body)
       (define foci (reached (lambda (node) (for/list ([x (in-list xs)]) (tolerant (lambda () (at x node 0))))) focus))
       (append* (for/list ([f (in-list foci)] [i (in-naturals)]) (rows-at body f i)))]
      [(rows-product parts) (product (for/list ([part (in-list parts)]) (rows-at part focus idx)))]
      [(rows-union bs) (append* (for/list ([b (in-list bs)]) (rows-at b focus idx)))]))
  (for ([r (in-list (car input))]
        #:when (eq? (fhir-type r) type)
        #:when (for/and ([w (in-list wheres)]) (where-holds? (at w r 0))))
    (for ([row (in-list (rows-at rows r 0))]) (sink row))))

;; ---- sof-closure: staged ------------------------------------------------------------------------
;; A Staged is (Item Natural Ext -> (listof Partial)), Ext the run's (Natural -> Externals).
;; closure-rows-compile : RowProgram -> (Input Sink -> Void)
(define (closure-rows-compile p)
  (match-define (row-program _ type wheres rows) p)
  (define staged (stage rows))
  (define cws (map closure-compile wheres))
  (lambda (input sink)
    (define ext (ext-table (cdr input)))
    (define e0 (ext 0))
    (for ([r (in-list (car input))]
          #:when (eq? (fhir-type r) type)
          #:when (let ([fc (list r)]) (for/and ([w (in-list cws)]) (where-holds? (w fc (run-env fc e0))))))
      (for ([row (in-list (staged r 0 ext))]) (sink row)))))

;; stage : Rows -> Staged
(define (stage r)
  (match r
    [(rows-columns cs)
     (define cols (for/list ([c (in-list cs)]) (cons c (closure-compile (row-column-expr c)))))
     (lambda (focus idx ext)
       (define fc (list focus))
       (define e (ext idx))
       (list (for/list ([c (in-list cols)]) (cons (row-column-name (car c)) (cell (car c) ((cdr c) fc (run-env fc e)))))))]
    [(rows-null cs)
     (define cols (for/list ([c (in-list cs)]) (cons c (closure-compile (row-column-expr c)))))
     (lambda (focus idx ext)
       (define e (ext 0))
       (list (for/list ([c (in-list cols)]) (cons (row-column-name (car c)) (null-cell (car c) (lambda () ((cdr c) '() (run-env '() e))))))))]
    [(rows-for (iter-each x or-null) body)
     (define cx (closure-compile x))
     (define sb (stage body))
     (define sn (and or-null (stage or-null)))
     (lambda (focus idx ext)
       (define items (tolerant (lambda () (let ([fc (list focus)]) (cx fc (run-env fc (ext idx)))))))
       (cond [(pair? items) (append* (for/list ([f (in-list items)] [i (in-naturals)]) (sb f i ext)))]
             [sn (sn #f 0 ext)]
             [else '()]))]
    [(rows-for (iter-repeat xs) body)
     (define cxs (map closure-compile xs))
     (define sb (stage body))
     (lambda (focus idx ext)
       (define e0 (ext 0))
       (define foci (reached (lambda (node) (let ([fc (list node)])
                                              (for/list ([cx (in-list cxs)]) (tolerant (lambda () (cx fc (run-env fc e0)))))))
                             focus))
       (append* (for/list ([f (in-list foci)] [i (in-naturals)]) (sb f i ext))))]
    [(rows-product parts)
     (match (map stage parts)
       ['() (lambda (focus idx ext) (list '()))]
       [(list s) s]
       [ss (lambda (focus idx ext) (product (for/list ([s (in-list ss)]) (s focus idx ext))))])]
    [(rows-union bs)
     (define ss (map stage bs))
     (lambda (focus idx ext) (append* (for/list ([s (in-list ss)]) (s focus idx ext))))]))

;; ---- the back ends ------------------------------------------------------------------------------
;; collecting : Run -> (Input -> (listof Row))   the run's rows, in order
(define ((collecting run) input)
  (define acc '())
  (run input (lambda (row) (set! acc (cons row acc))))
  (reverse acc))

(register-backend! (backend 'sof-tree (sof-supports? 'ir-tree)
                            (lambda (p) (let ([run (lambda (input sink) (tree-rows-run p input sink))])
                                          (make-compiled run #:direct (collecting run))))))
(register-backend! (backend 'sof-closure (sof-supports? 'ir-closure)
                            (lambda (p) (let ([run (closure-rows-compile p)])
                                          (make-compiled run #:direct (collecting run))))))
