#lang racket/base

;;; ir/catalogue.rkt — what SQL on FHIR adds to the Core IR's catalogue (fhir/ir/catalogue), and the
;;; dialect its row-programs are verified with (docs/core-ir.md phase 3).
;;;
;;; One operation, which the engine (view.rkt) does around every path it evaluates:
;;;   (lazy-call sof.checked (lit Text) X)   FHIRPath's static pass of the path written Text (its
;;;                     getResourceKey/getReferenceKey calls rewritten, as view.rkt's `compile-path`
;;;                     does), asked of the type of the focus when it RUNS, the focus being one FHIR
;;;                     node — the engine's `static-problem`, which raises what it finds wrong (an
;;;                     element the type lacks); else X, evaluated at the same focus. It stands where
;;;                     the lowering cannot know the focus's type (a forEach's items, a repeat's): where
;;;                     it can (the view's own resources) the lowering asks the pass itself
;;;                     (`static-problem`) and writes what it finds as fp.fail.
;;; Its implementation follows FHIRPath's protocol for a lazy operation (fhirpath/ir/catalogue):
;;; ((listof Operand) Coll Env Evaluator) -> Coll; it is registered for ir-tree, the reference, which
;;; every FHIRPath back end falls back to (fhir/ir/backend `operation-for`).
;;;
;;; And two that the row pass `refkey` (ir/passes.rkt) writes in place of the regular expressions
;;; view.rkt's rewrite of getReferenceKey puts in a path — each the FHIRPath call it replaces, its
;;; operand read as FHIRPath reads a string (one string or none; several, or one that is no string,
;;; the same errors), the expression's work done by string operations:
;;;   (call sof.reference-of? R (lit Type))   R.matches('^Type/[^/]+$'): the string begins with Type
;;;                     and a slash, and what follows is not empty and holds no slash (Type a name of
;;;                     letters, digits and underscores, so the pattern holds no other operator)
;;;   (call sof.reference-id R)               R.replaceMatches('^[^/]+/', ''): the string after its
;;;                     first slash, when that slash is not its first character; else the string
;;; Both eager (FHIRPath's protocol: (Env Coll …) -> Coll), registered for ir-tree. tests/ir-native-test.rkt
;;; holds each to the regular expression it replaces over every string of up to six characters of an
;;; alphabet with a slash, a line break, a return, `$`, `^` and a letter that is not ASCII.
;;; sof-dialect is FHIRPath's (its truth operation, its literal operands) with sof.checked's text.

(require racket/match
         fhir/ir/catalogue
         (only-in fhir/ir/check dialect dialect-truth dialect-literals)
         (only-in fhir/model/node fhir? fhir-type)
         (only-in fhir/model/registry type-registry-generation)
         (only-in fhirpath/ir/catalogue fhirpath-dialect)
         (only-in fhirpath/parser/parse parse-fhirpath)
         (only-in fhirpath/analyze analyze)
         (only-in (submod fhirpath/functions unchecked) str1)
         (only-in (submod "../view.rkt" plan) ast-of))

(provide sof-dialect static-problem path-ast reference-of? reference-id)

;; sof-dialect : FHIRPath's dialect, sof.checked's first operand a literal string
(define sof-dialect
  (dialect 'sql-on-fhir (dialect-truth fhirpath-dialect)
           (list* '(sof.checked (0 . string)) '(sof.reference-of? (1 . string)) (dialect-literals fhirpath-dialect))))

;; path-ast : String -> AST   the path as the engine evaluates it (view.rkt's `ast-of`: parsed, the
;; IG's functions rewritten, one AST per text)
(define (path-ast text) (ast-of text))

;; verdicts : (hash String -> (hasheq Symbol -> exn | #f)), for the registry generation it was made
;; in; by-string : the same table by the string object (a program's literal: the same each run)
(define verdicts (make-hash))
(define by-string (make-weak-hasheq))
(define verdicts-generation -1)

;; static-problem : String Symbol -> exn | #f   what FHIRPath's static pass (lenient) finds wrong
;; with the path over a focus of this type, as the exception the engine raises; asked once per text
;; and type
(define (static-problem text type)
  (define now (type-registry-generation))
  (unless (eqv? now verdicts-generation)
    (hash-clear! verdicts) (hash-clear! by-string) (set! verdicts-generation now))
  (define per-type
    (or (hash-ref by-string text #f)
        (let ([t (hash-ref! verdicts text make-hasheq)]) (hash-set! by-string text t) t)))
  (hash-ref per-type type
            (lambda ()
              (define v (with-handlers ([exn:fail? values])
                          (analyze (path-ast text) type #:strict? #f)
                          #f))
              (hash-set! per-type type v)
              v)))

(register-op-entry!
 (make-op-entry 'sof.checked #:min 2 #:max 2 #:lazy? #t #:effects '(may-raise) #:owner 'sql-on-fhir
                #:spec "https://sql-on-fhir.org/ig/latest/StructureDefinition-ViewDefinition.html"
                #:traits (traits 'none 'unstated '("the static pass finds the path wrong for the focus's type") #f #f)))

;; checked : the implementation (the lazy protocol)
(define (checked operands focus env ev)
  (define text (car (ev (car operands) focus env)))
  (match focus
    [(list (? fhir? node)) (cond [(static-problem text (fhir-type node)) => raise])]
    [_ (void)])
  (ev (cadr operands) focus env))
(register-implementation! 'ir-tree 'sof.checked checked)

;; reference-of? : String String -> Boolean   the string matches ^Type/[^/]+$
(define (reference-of? s type)
  (define n (string-length type))
  (and (> (string-length s) (add1 n))
       (string=? (substring s 0 n) type)
       (char=? (string-ref s n) #\/)
       (not (for/or ([c (in-string s (add1 n))]) (char=? c #\/)))))
;; reference-id : String -> String   the string with ^[^/]+/ replaced by nothing
(define (reference-id s)
  (define i (for/first ([c (in-string s)] [k (in-naturals)] #:when (char=? c #\/)) k))
  (if (and i (> i 0)) (substring s (add1 i)) s))

(define string-causes '("several items where one is expected" "an item that is no string"))
(register-op-entry!
 (make-op-entry 'sof.reference-of? #:min 2 #:max 2 #:effects '(may-raise) #:owner 'sql-on-fhir
                #:spec "https://sql-on-fhir.org/ig/latest/StructureDefinition-ViewDefinition.html#getreferencekey-function"
                #:traits (traits 'none 'unstated string-causes #f #f)))
(register-implementation! 'ir-tree 'sof.reference-of?
                          (lambda (e r t) (let ([x (str1 r)]) (if x (list (reference-of? x (car t))) '()))))
(register-op-entry!
 (make-op-entry 'sof.reference-id #:min 1 #:max 1 #:effects '(may-raise) #:owner 'sql-on-fhir
                #:spec "https://sql-on-fhir.org/ig/latest/StructureDefinition-ViewDefinition.html#getreferencekey-function"
                #:traits (traits 'none 'unstated string-causes #f #f)))
(register-implementation! 'ir-tree 'sof.reference-id
                          (lambda (e r) (let ([x (str1 r)]) (if x (list (reference-id x)) '()))))

(module+ test
  (require rackunit (only-in fhir/r4/schemas) (only-in fhir/model/node fhir)
           (only-in fhirpath/environment make-env))
  (define pat (fhir 'Patient (hasheq 'gender "male")))
  (define (ev x focus env) (x focus env))
  (define (run text) (checked (list (lambda (f e) (list text)) (lambda (f e) '(ok))) (list pat) (make-env (list pat)) ev))
  (check-equal? (run "gender") '(ok))
  (check-exn #rx"no element Patient.gendr" (lambda () (run "gendr")))
  ;; asked once per text and type: the same exception
  (check-eq? (static-problem "gendr" 'Patient) (static-problem "gendr" 'Patient))
  ;; no FHIR node at the focus: nothing is asked
  (check-equal? (checked (list (lambda (f e) (list "gendr")) (lambda (f e) '(ok))) '("x") (make-env '("x")) ev) '(ok)))
