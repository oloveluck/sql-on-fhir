#lang racket/base

;;; ir/dialect.rkt — a view's row-program as a dialect of the IR's text: `#lang fhir/ir sof`
;;; (fhir/ir/lang/dialect; docs/core-ir.md 3.6).
;;;
;;; A row-program is held to what ir.rkt holds a lowered view to: the view's dialect (FHIRPath's,
;;; with sof.checked's text), every operation implemented for FHIRPath's ir-closure, every step to
;;; the type it names. It runs over resources (a Bundle's entries, a list, or one resource) on
;;; sof-closure (the default) or sof-tree, with no constants; its answer is its rows, each a JSON
;;; object of its cells. The FHIR release is the unit's, R6 (the view model's) when it names none;
;;; another release's types are loaded and pinned before the engine, as `raco sql-on-fhir run
;;; --fhir-version` does, so the engine is loaded only when a program is verified or run.

(require racket/list
         (only-in fhir/ir/check verify)
         (only-in fhir/ir/schema-check fhir-step-problem)
         (only-in (submod fhir/ir/address unchecked) address-program)
         (only-in fhir/ir/lang/dialect ir-dialect)
         (only-in fhir/model/registry pin-registered-types!)
         (only-in fhir/release release-named release-in-force release-name load-release-types!)
         (only-in fhir/serialize/from-json from-json)
         (only-in fhir/result/result ok? ok-value))

(provide dialect)

;; prepare! : Symbol|#f -> Void   the release's types (pinned when they are not R6's), then the engine
(define (prepare! r)
  (define now (release-in-force))
  (define want (release-named (symbol->string (or r 'R6)) #:who 'fhir/ir))
  (cond [(and now (not (equal? (release-name now) (release-name want))))
         (raise-user-error 'fhir/ir "the program is for FHIR ~a, and this process reads FHIR ~a (one release to a process)"
                           (release-name want) (release-name now))]
        [now (void)]
        [(equal? (release-name want) "R6") (load-release-types! want)]
        [else (load-release-types! want) (pin-registered-types!)])
  (dynamic-require 'sql-on-fhir/ir #f))

;; problems : Program -> (listof Problem)
(define (problems p)
  (verify p #:dialect (dynamic-require 'sql-on-fhir/ir/catalogue 'sof-dialect) #:backend 'ir-closure
          #:step-check fhir-step-problem))

;; resources-of : JSON -> (listof JSON)
(define (resources-of j)
  (cond [(list? j) j]
        [(and (hash? j) (equal? (hash-ref j 'resourceType #f) "Bundle"))
         (filter values (for/list ([e (in-list (hash-ref j 'entry '()))]) (hash-ref e 'resource #f)))]
        [else (list j)]))

;; run : Program Symbol JSON -> JSON   the rows, each a JSON object
(define (run p backend json)
  (define nodes (for*/list ([j (in-list (resources-of json))] [r (in-value (from-json j #:lenient? #t))] #:when (ok? r)) (ok-value r)))
  (define rows ((dynamic-require 'sql-on-fhir/ir 'run-program) p backend nodes (hash)))
  (for/list ([row (in-list rows)]) (for/hasheq ([c (in-list row)]) (values (car c) (cdr c)))))

(define dialect
  (ir-dialect 'sof '(row-program) 'R6 prepare! problems address-program '(sof-closure sof-tree) run))
