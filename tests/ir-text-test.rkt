#lang racket/base

;;; ir-text-test.rkt — the IR's text (fhir/ir/print's complete mode, fhir/ir/read) is lossless on every
;;; row-program a view lowers to. THE LAW, for each program p and its text t = (ir->text p):
;;;   (text->ir t) is p (equal?), and (ir->text (text->ir t)) is t.
;;; Over the shared suite's views, the IG's example views, LANGUAGE.md's and views grown at random
;;; (tests/ir-generate.rkt, a fixed seed), each lowered without passes and with every FHIRPath and row
;;; pass (sql-on-fhir/ir `view-program`). A view the engine refuses makes no program.
;;; And a program's text, as a `#lang fhir/ir sof` module, is built and run: its rows are the view's.

(require rackunit racket/list racket/file racket/runtime-path racket/string racket/system json
         (only-in fhir/package read-package)
         (only-in fhir/ir/print ir->text)
         (only-in fhir/ir/read text->ir)
         (only-in (submod fhir/ir/passes unchecked) pass-names)
         (only-in sql-on-fhir/model/types)
         (only-in sql-on-fhir/view exn:fail:view?)
         (only-in sql-on-fhir/ir view-program)
         (only-in fhirpath/ir/optimize pass-order)
         (only-in "../ir/passes.rkt" row-pass-order)
         (only-in "harness.rkt" suite-files)
         (only-in "ir-harness.rkt" typed-view)
         (only-in "ir-generate.rkt" random-view view-types))

(define-runtime-path document "../LANGUAGE.md")
(define-runtime-path ig-package "../spec/hl7.fhir.uv.sql-on-fhir.tgz")

(define suite-views
  (for*/list ([f (in-list (suite-files))] [t (in-list (hash-ref (call-with-input-file f read-json) 'tests '()))]) (hash-ref t 'view)))
(define ig-views
  (let-values ([(_m _r exs) (read-package ig-package)])
    (for/list ([e (in-list exs)] #:when (equal? (hash-ref (cdr e) 'resourceType #f) "ViewDefinition")) (cdr e))))
(define document-views
  (for*/list ([b (in-list (regexp-match* #px"```json\n(.*?)\n```" (file->string document) #:match-select cadr))]
              [j (in-value (with-handlers ([exn:fail? (lambda (_) #f)]) (string->jsexpr b)))]
              #:when (and (hash? j) (equal? (hash-ref j 'resourceType #f) "ViewDefinition")))
    j))
(define generated-views
  (parameterize ([current-pseudo-random-generator (make-pseudo-random-generator)])
    (random-seed 20261211)
    (for/list ([i (in-range 400)]) (random-view (list-ref view-types (random (length view-types)))))))

(define fhirpath-passes (map car pass-order))
(define row-passes (pass-names row-pass-order))

;; programs-of : view JSON -> (listof Program)   without passes and with every one; none when the view
;; is refused
(define (programs-of j)
  (define node (typed-view j))
  (if node
      (with-handlers ([exn:fail:view? (lambda (_) '())])
        (list (view-program node #:passes '() #:row-passes '())
              (view-program node #:passes fhirpath-passes #:row-passes row-passes)))
      '()))

(define (law-problem p)
  (define t (ir->text p))
  (define q (with-handlers ([exn:fail? (lambda (e) (exn-message e))]) (text->ir t)))
  (cond [(string? q) (format "the text does not read: ~a" q)]
        [(not (equal? q p)) "read back, another program"]
        [(not (equal? (ir->text q) t)) "printed again, another text"]
        [else #f]))

(for ([group (in-list (list (cons "suite" suite-views) (cons "IG" ig-views) (cons "LANGUAGE.md" document-views)
                            (cons "generated" generated-views)))])
  (define programs (append-map programs-of (cdr group)))
  (define bad (for*/list ([p (in-list programs)] [why (in-value (law-problem p))] #:when why) why))
  (define escaped (count (lambda (p) (string-contains? (ir->text p) "#:datum")) programs))
  (printf "  ir text, ~a views: ~a views, ~a programs, ~a break the law, ~a escaped\n"
          (car group) (length (cdr group)) (length programs) (length bad) escaped)
  (check-equal? bad '() (car group))
  (check-equal? escaped 0 (car group))
  (check-true (pair? programs) (car group)))

;; a program's text as a module of the language `fhir/ir sof`, built and run
(define dir (make-temporary-directory))
(define view (hasheq 'resourceType "ViewDefinition" 'status "active" 'resource "Patient"
                     'select (list (hasheq 'column (list (hasheq 'name "id" 'path "id") (hasheq 'name "g" 'path "gender")))
                                   (hasheq 'forEach "name" 'column (list (hasheq 'name "family" 'path "family"))))))
(define file (build-path dir "view.ir"))
(display-to-file (string-append "#lang fhir/ir sof\n" (ir->text (car (programs-of view)))) file)
(define data (build-path dir "patients.json"))
(void (call-with-output-file data #:exists 'truncate (lambda (o) (write-json (hasheq 'resourceType "Bundle" 'type "collection"
                       'entry (list (hasheq 'resource (hasheq 'resourceType "Patient" 'id "a" 'gender "female"
                                                              'name (list (hasheq 'family "Chalmers") (hasheq 'family "Windsor")))))) o))))
(define racket (find-executable-path "racket"))
(define (run . args)
  (define out (open-output-string))
  (define err (open-output-string))
  (define ok (parameterize ([current-output-port out] [current-error-port err]) (apply system* racket args)))
  (values ok (get-output-string out) (get-output-string err)))
(for ([backend (in-list '("sof-closure" "sof-tree"))])
  (define-values (ok out err) (run (path->string file) "--backend" backend (path->string data)))
  (check-true ok err)
  (check-equal? (string->jsexpr out)
                (list (hasheq 'id "a" 'g "female" 'family "Chalmers") (hasheq 'id "a" 'g "female" 'family "Windsor"))
                backend))
(delete-directory/files dir)
