#lang racket/base

;;; ir/lower.rkt — a view's plan (view.rkt's View) lowered to the Core IR: a row-program
;;; (fhir/ir/ast; docs/core-ir.md 3.3, phase 3).
;;;
;;;   View (type consts wheres selects)  ->  (row-program fhirpath-params type wheres
;;;                                                       (product (select …)))
;;;   a select item without an iteration ->  its body at the focus it is given:
;;;                                          (product ((columns …) | none, each nested select,
;;;                                                    (union (branch …)) | none))
;;;   forEach X          (for (each X #f) body)       forEachOrNull X   (for (each X (null-row …)) body)
;;;   repeat X …         (for (repeat (X …)) body)
;;;   a column           (row-column name X collection?)
;;; The null row of a forEachOrNull is what view.rkt's `null-row` evaluates: the item's own columns,
;;; its nested selects' null rows (whatever their iterations) and its first unionAll branch's, in that
;;; order — each path over no focus.
;;;
;;; Every path is FHIRPath's own lowering (fhirpath/ir.rkt `lowered`: lowered, through the passes
;;; named, verified) of the AST the engine evaluates (getResourceKey/getReferenceKey rewritten), for
;;; the type of the focus it meets, where it is known:
;;;   - the view's own resources (wheres, the top-level columns, a top-level forEach's path): every
;;;     focus is a node of exactly the view's type, so the static pass the engine asks before each
;;;     evaluation (`static-problem`) is asked now, once: a path it finds wrong is (fp.fail kind
;;;     message), raising when and as the engine raises; else the path lowered for that type;
;;;   - a forEach's items: the type ir/types infers for the path's items, when it is a complex FHIR
;;;     type (else not known), and the static pass asked of each item's own type when it runs
;;;     (sof.checked, ir/catalogue.rkt): an item may be of a type built on the one inferred;
;;;   - a repeat's paths and items, which meet foci of any type: lowered for no type, checked when
;;;     they run;
;;;   - a null row's paths: lowered for no type (the engine evaluates them over the empty
;;;     collection), with no static pass (the engine asks none there).
;;; A Place is (place Type Exact?): the focus's type (a Symbol, or #f: not known) and whether every
;;; focus there is a node of exactly that type.
;;; Lowering never raises: what the engine refuses of the view itself was refused by `compile-view`
;;; before, and what it refuses of the data raises when the program runs.

(require racket/match racket/list
         (except-in fhir/ir/ast expr?)
         (only-in fhir/ir/address address-program)
         (only-in fhir/model/registry type-schema-of primitive-name?)
         (only-in fhirpath/ir lowered)
         (only-in fhirpath/ir/lower fhirpath-params literal-type)
         (only-in fhirpath/ir/types program-types)
         (only-in fhirpath/error exn:fp? exn:fp-kind)
         (submod "../view.rkt" plan)
         (only-in "catalogue.rkt" static-problem))

(provide lower-view (struct-out place) static-fail)

(struct place (type exact?) #:transparent)

;; lower-view : View (listof Symbol) -> RowProgram   addressed; the FHIRPath passes named run on
;; every path
(define (lower-view v passes)
  (define top (place (view-type v) #t))
  (address-program
   (row-program fhirpath-params (view-type v)
                (for/list ([w (in-list (view-wheres v))]) (lower-path w top passes))
                (rows-product (for/list ([s (in-list (view-selects v))]) (lower-select s top passes))))))

;; lower-select : Sel Place (listof Symbol) -> Rows
(define (lower-select s pl passes)
  (match (sel-iteration s)
    [#f (lower-body s pl passes)]
    [(each x or-null?)
     (rows-for (iter-each (lower-path x pl passes)
                          (and or-null? (rows-null (null-columns s passes))))
               (lower-body s (item-place x pl) passes))]
    [(repeat xs)
     (define any-place (place #f #f))
     (rows-for (iter-repeat (for/list ([x (in-list xs)]) (lower-path x any-place passes)))
               (lower-body s any-place passes))]))

;; lower-body : Sel Place (listof Symbol) -> Rows   the item's rows at one focus: its columns, its
;; nested selects, its unionAll
(define (lower-body s pl passes)
  (rows-product
   (append (if (pair? (sel-columns s))
               (list (rows-columns (for/list ([c (in-list (sel-columns s))])
                                     (row-column (col-name c) (lower-path (col-expr c) pl passes) (col-collection? c)))))
               '())
           (for/list ([sub (in-list (sel-selects s))]) (lower-select sub pl passes))
           (if (pair? (sel-unions s))
               (list (rows-union (for/list ([b (in-list (sel-unions s))]) (lower-select b pl passes))))
               '()))))

;; null-columns : Sel (listof Symbol) -> (listof Column)   view.rkt's `null-row`: own columns, then the
;; nested selects', then the first unionAll branch's, each path lowered for no type
(define (null-columns s passes)
  (append (for/list ([c (in-list (sel-columns s))])
            (row-column (col-name c) (lowered-expr (expr-ast (col-expr c)) #f passes) (col-collection? c)))
          (append-map (lambda (sub) (null-columns sub passes)) (sel-selects s))
          (if (pair? (sel-unions s)) (null-columns (car (sel-unions s)) passes) '())))

;; lower-path : Expr Place (listof Symbol) -> IR Expr
(define (lower-path x pl passes)
  (match-define (place type exact?) pl)
  (define problem (and exact? (static-problem (expr-text x) type)))
  (cond
    [(and exact? (exn:fp? problem)) (static-fail problem)]
    [(and exact? (not problem)) (lowered-expr (expr-ast x) type passes)]
    [else (ir-lazy-call 'sof.checked
                        (list (ir-lit (expr-text x) (literal-type (expr-text x)) #f)
                              (lowered-expr (expr-ast x) type passes))
                        #f)]))

;; static-fail : exn:fp -> IR Expr   what the static pass raised, raised when the path runs (fp.fail:
;; its kind and its message, without the "fhirpath: " fp.fail puts back)
(define (static-fail e)
  (define msg (regexp-replace #rx"^fhirpath: " (exn-message e) ""))
  (ir-call 'fp.fail (list (ir-lit (exn:fp-kind e) (literal-type (exn:fp-kind e)) #f) (ir-lit msg (literal-type msg) #f)) #f))

;; lowered-expr : AST Symbol|#f (listof Symbol) -> IR Expr   FHIRPath's lowering, through the passes
(define (lowered-expr ast type passes) (expr-program-expr (lowered ast type passes)))

;; item-place : Expr Place -> Place   where a forEach's body stands: the type of the path's items
;; when it is a complex FHIR type (not exact: an item may be of a type built on it); remembered per
;; AST and type (the lowering it reads is FHIRPath's, kept per AST and type too)
(define item-types (make-weak-hasheq))
(define (item-place x pl)
  (define type (place-type pl))
  (define known (hash-ref! item-types (expr-ast x) make-hasheq))
  (place (hash-ref! known type
                    (lambda ()
                      (define p (lowered (expr-ast x) type '()))
                      (define t ((program-types p type) (expr-program-expr p)))
                      (and t (type-schema-of t) (not (primitive-name? t)) t)))
         #f))

(module+ test
  (require rackunit (only-in sql-on-fhir/model/types)
           (only-in fhir/serialize/from-json from-json) (only-in fhir/result/result ok-value)
           (only-in fhir/ir/print ir->sexp))
  (define (view . selects)
    (compile-view (ok-value (from-json (hasheq 'resourceType "ViewDefinition" 'status "active" 'resource "Patient"
                                               'where (list (hasheq 'path "active.exists()")) 'select selects)))))
  (define (column n p) (hasheq 'name n 'path p))
  (define p (lower-view (view (hasheq 'column (list (column "g" "gender") (column "x" "nosuch")))
                              (hasheq 'forEachOrNull "name" 'column (list (column "f" "family")))
                              (hasheq 'forEach "name.given" 'column (list (column "s" "extension.url"))))
                        '()))
  (define (checked? x) (and (ir-lazy-call? x) (eq? (ir-lazy-call-op x) 'sof.checked)))
  (define (failing? x) (and (ir-call? x) (eq? (ir-call-op x) 'fp.fail)))
  (match-define (row-program _ 'Patient (list w) (rows-product (list (rows-product (list (rows-columns (list g x))))
                                                                     (rows-for (iter-each names (rows-null (list null-f))) (rows-product (list (rows-columns (list f)))))
                                                                     (rows-for (iter-each givens #f) (rows-product (list (rows-columns (list s)))))))) p)
  ;; the view's own resources are of exactly its type: their paths are lowered for it, the static pass
  ;; asked now — a path it refuses is fp.fail, the others are not checked again when they run
  (check-false (checked? w))
  (check-false (checked? (row-column-expr g)))
  (check-false (checked? names))
  (check-true (failing? (row-column-expr x)))
  (check-equal? (ir->sexp (row-column-expr x)) '(call fp.fail (lit 'semantic) (lit "no element Patient.nosuch" (system String))))
  ;; a forEach's items: checked when they run, lowered for the type inferred when it is complex
  (check-true (checked? (row-column-expr f)))
  (check-match (ir->sexp (row-column-expr f)) `(lazy-call sof.checked (lit "family" ,_) (nav (var $focus 0 0) (field family HumanName))))
  ;; ... and for no type when they are primitives (no FHIR node: as the engine reads them)
  (check-match (ir->sexp (row-column-expr s)) `(lazy-call sof.checked (lit "extension.url" ,_) (nav (nav (var $focus 0 0) (dyn extension)) (dyn url))))
  ;; the null row's paths: lowered for no type, not checked (the engine asks no static pass there)
  (check-false (checked? (row-column-expr null-f)))
  (check-match (ir->sexp (row-column-expr null-f)) `(nav (var $focus 0 0) (dyn family))))
