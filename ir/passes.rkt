#lang racket/base

;;; ir/passes.rkt — passes over a view's row-program (fhir/ir/passes' discipline: each core -> core,
;;; changing what the program answers in no way, its output verified), run after FHIRPath's own
;;; passes have run on every path (ir/lower.rkt). Each is kept only when it was measured to pay
;;; (EXPERIMENTS.md).
;;;
;;;   refkey   the regular expressions view.rkt's rewrite of getReferenceKey writes (`matches` of
;;;            '^Type/[^/]+$', `replaceMatches` of '^[^/]+/' by '') as the string operations they
;;;            are (sof.reference-of?, sof.reference-id: ir/catalogue.rkt), each in the place of the
;;;            call it replaces, its operand as it was: a peephole rewrite of one call at a time, in
;;;            every path of the program. Over the eCQM views it was a fifth of a view's time.
;;; SQL_ON_FHIR_IR_PASSES selects them ("all", "none", names); unset: every one.

(require racket/match
         (except-in fhir/ir/ast expr?)
         (only-in fhir/ir/address address-program map-rows-exprs)
         (submod fhir/ir/passes unchecked))

(provide row-pass-order current-row-passes optimize-rows refkey-program refkey-expr)

;; ---- refkey -------------------------------------------------------------------------------------
;; refkey-program : RowProgram -> RowProgram
(define (refkey-program p)
  (match p
    [(row-program params type wheres rows)
     (address-program (row-program params type (map refkey-expr wheres) (map-rows-exprs refkey-expr rows)))]
    [_ p]))

;; literal : Expr -> Literal | #f   a literal, or one in a scope of its own (an eager argument, before
;; FHIRPath's `scopes` pass runs)
(define (literal x)
  (match x
    [(ir-lit v _ _) v]
    [(ir-let '() (ir-lit v _ _) _) v]
    [_ #f]))

;; reference-type : Literal -> String | #f   the Type of '^Type/[^/]+$', a name of letters, digits and
;; underscores (no other regular-expression operator)
(define (reference-type v)
  (and (string? v) (let ([m (regexp-match #px"^\\^([A-Za-z0-9_]+)/\\[\\^/\\]\\+\\$$" v)]) (and m (cadr m)))))

;; refkey-expr : Expr -> Expr   bottom up; remembered per node (the paths FHIRPath lowers are kept per
;; AST, so a view compiled again meets the same nodes, and the closures compiled from what this answers
;; — kept per node too — are found again)
(define refkeyed (make-weak-hasheq))
(define (refkey-expr x)
  (or (hash-ref refkeyed x #f)
      (let ([y (refkey-expr* x)]) (hash-set! refkeyed x y) y)))
(define (refkey-expr* x)
  (define y (map-children x (lambda (c _role) (refkey-expr c))))
  (match y
    [(ir-call 'fp.matches (list r (app literal (app reference-type (? string? t)))) loc)
     (ir-call 'sof.reference-of? (list r (ir-lit t (ty-system 'String) #f)) loc)]
    [(ir-call 'fp.replaceMatches (list r (app literal "^[^/]+/") (app literal "")) loc)
     (ir-call 'sof.reference-id (list r) loc)]
    [_ y]))

;; ---- the pipeline -------------------------------------------------------------------------------
;; row-pass-order : (listof Pass)
(define row-pass-order (list (pass 'refkey refkey-program)))

;; current-row-passes : (parameter (listof Symbol))   the names of the row passes in force
(define current-row-passes
  (make-parameter (pass-names (select-passes row-pass-order (getenv "SQL_ON_FHIR_IR_PASSES")))))

;; optimize-rows : RowProgram (listof Symbol) #:verify -> RowProgram
(define (optimize-rows p names #:verify verify)
  (run-passes (filter (lambda (ps) (memq (pass-name ps) names)) row-pass-order) p #:verify verify))

(module+ test
  (require rackunit (only-in fhir/ir/print ir->sexp))
  (define (v n) (ir-var n #f #f))
  (define (lit s) (ir-lit s (ty-system 'String) #f))
  (define matches (ir-call 'fp.matches (list (v '$focus) (ir-let '() (lit "^Patient/[^/]+$") #f)) #f))
  (define replace (ir-call 'fp.replaceMatches (list (v '$focus) (lit "^[^/]+/") (lit "")) #f))
  (check-equal? (ir->sexp (refkey-expr matches)) '(call sof.reference-of? (var $focus) (lit "Patient" (system String))))
  (check-equal? (ir->sexp (refkey-expr replace)) '(call sof.reference-id (var $focus)))
  ;; any other pattern is left as it is: a type that is no plain name, another replacement
  (for ([x (list (ir-call 'fp.matches (list (v '$focus) (lit "^Pat.ent/[^/]+$")) #f)
                 (ir-call 'fp.matches (list (v '$focus) (lit "^Patient/[^/]+")) #f)
                 (ir-call 'fp.replaceMatches (list (v '$focus) (lit "^[^/]+/") (lit "x")) #f)
                 (ir-call 'fp.replaceMatches (list (v '$focus) (lit "^[^/]+/") (lit "") (lit "i")) #f)
                 (ir-call 'fp.matches (list (v '$focus) (v '$this)) #f))])
    (check-equal? (refkey-expr x) x))
  ;; inside other forms too, bottom up
  (check-equal? (ir->sexp (refkey-expr (ir-each 'filter (v '$focus) '$this (ir-call 'fp.is-true (list matches) #f) #f)))
                '(each filter (var $focus) $this (call fp.is-true (call sof.reference-of? (var $focus) (lit "Patient" (system String)))))))
