#lang racket/base

;;; mutation.rkt — mutation analysis of the Core IR route for views (ir/lower.rkt, ir/run.rkt,
;;; ir/passes.rkt, ir/catalogue.rkt, ir.rkt): a test suite is as good as the faults it tells apart
;;; (DeMillo, Lipton & Sayward 1978); fhirpath's tests/mutation.rkt is the model. NOT run by
;;; `raco test` (info.rkt omits it).
;;;
;;;   racket tests/mutation.rkt [--only name,…] [--keep] [--check]
;;;
;;; The package is copied into SQL_ON_FHIR_MUTATION_DIR (else the system's temporary directory), its
;;; compiled files deleted and compiled once; the copy shadows the installed sql-on-fhir through
;;; PLTCOLLECTS. Each mutant — one textual change, which must match its file exactly once — is applied
;;; alone, the IR's tests run in the copy (the ir/ modules' own, tests/ir-native-test.rkt,
;;; tests/ir-test.rkt, tests/ir-r4-test.rkt), and the file put back. KILLED: a test fails (or the
;;; copy no longer compiles: stillborn, counted apart); SURVIVED: every test passes — then killed by a
;;; new test, or shown equivalent (EQUIVALENT says why).

(require racket/list racket/string racket/file racket/path racket/system racket/port racket/cmdline)

;; A Mutant is (mutant Name File Old New Why)
(struct mutant (name file old new why) #:transparent)

(define mutants
  (list
   ;; ---- ir/lower.rkt -----------------------------------------------------------------------------
   (mutant 'lower-or-null "ir/lower.rkt" "(and or-null? (rows-null (null-columns s passes)))" "(and (not or-null?) (rows-null (null-columns s passes)))"
           "forEach and forEachOrNull exchanged")
   (mutant 'lower-repeat-place "ir/lower.rkt" "               (lower-body s any-place passes))]" "               (lower-body s pl passes))]"
           "a repeat's items given the focus's type, exactly")
   (mutant 'lower-item-exact "ir/lower.rkt" "                      (and t (type-schema-of t) (not (primitive-name? t)) t)))\n         #f))"
           "                      (and t (type-schema-of t) (not (primitive-name? t)) t)))\n         #t))" "a forEach's items said to be exactly the inferred type")
   (mutant 'lower-item-primitive "ir/lower.rkt" "(and t (type-schema-of t) (not (primitive-name? t)) t)" "t"
           "a forEach's items typed even when primitive")
   (mutant 'lower-union-order "ir/lower.rkt" "(list (rows-union (for/list ([b (in-list (sel-unions s))]) (lower-select b pl passes))))"
           "(list (rows-union (reverse (for/list ([b (in-list (sel-unions s))]) (lower-select b pl passes)))))" "unionAll branches reversed")
   (mutant 'lower-parts-order "ir/lower.rkt" "  (rows-product\n   (append (if (pair? (sel-columns s))"
           "  (rows-product\n   ((lambda parts (apply append (reverse parts))) (if (pair? (sel-columns s))"
           "a select's parts in the other order (its union first, its columns last)")
   (mutant 'lower-null-unions "ir/lower.rkt" "(if (pair? (sel-unions s)) (null-columns (car (sel-unions s)) passes) '())"
           "(if (pair? (sel-unions s)) (append-map (lambda (b) (null-columns b passes)) (sel-unions s)) '())" "the null row takes every unionAll branch")
   (mutant 'lower-null-typed "ir/lower.rkt" "(row-column (col-name c) (lowered-expr (expr-ast (col-expr c)) #f passes) (col-collection? c)))"
           "(row-column (col-name c) (lower-path (col-expr c) (place #f #f) passes) (col-collection? c)))" "the null row's paths checked statically")
   (mutant 'lower-no-static "ir/lower.rkt" "[(and exact? (exn:fp? problem)) (static-fail problem)]" "[(and exact? (exn:fp? problem) #f) (static-fail problem)]"
           "the static pass's refusal not written: an exact path with a problem checked when it runs")
   (mutant 'lower-no-check "ir/lower.rkt" "    [else (ir-lazy-call 'sof.checked" "    [(not exact?) (lowered-expr (expr-ast x) type passes)]\n    [else (ir-lazy-call 'sof.checked"
           "a path whose focus is not known exactly not checked when it runs")
   (mutant 'lower-collection "ir/lower.rkt" "(row-column (col-name c) (lower-path (col-expr c) pl passes) (col-collection? c))"
           "(row-column (col-name c) (lower-path (col-expr c) pl passes) (not (col-collection? c)))" "collection inverted")
   (mutant 'lower-where-inexact "ir/lower.rkt" "(for/list ([w (in-list (view-wheres v))]) (lower-path w top passes))"
           "(for/list ([w (in-list (view-wheres v))]) (lower-path w (place #f #f) passes))" "a where lowered for no type")
   (mutant 'lower-fail-prefix "ir/lower.rkt" "(define msg (regexp-replace #rx\"^fhirpath: \" (exn-message e) \"\"))" "(define msg (exn-message e))"
           "the static refusal keeps its prefix (raised twice over)")
   (mutant 'lower-fail-kind "ir/lower.rkt" "(ir-call 'fp.fail (list (ir-lit (exn:fp-kind e)" "(ir-call 'fp.fail (list (ir-lit 'execution"
           "the static refusal raised as an execution error")
   ;; ---- ir/run.rkt -------------------------------------------------------------------------------
   (mutant 'run-where-empty "ir/run.rkt" "  (cond [(null? v) #f]\n        [(and (null? (cdr v)) (boolean? (car v))) (car v)]"
           "  (cond [(null? v) #t]\n        [(and (null? (cdr v)) (boolean? (car v))) (car v)]" "an empty where holds")
   (mutant 'run-cell-null "ir/run.rkt" "        [(null? items) 'null]" "        [(null? items) '()]" "an empty cell is a list")
   (mutant 'run-cell-several "ir/run.rkt" "        [(null? (cdr items)) (item->jsexpr (car items))]"
           "        [(null? (cdr items)) (item->jsexpr (car items))]\n        [(null? (cddr items)) (item->jsexpr (car items))]" "two items in a cell: the first")
   (mutant 'run-null-first "ir/run.rkt" "(cell c (if (or (row-column-collection? c) (null? items)) items (list (car items)))))"
           "(cell c items))" "the null row's cell of several items is an error")
   (mutant 'run-null-raise "ir/run.rkt" "  (define items (with-handlers ([exn:fail? (lambda (_) '())]) (thunk)))" "  (define items (thunk))"
           "the null row's path raises")
   (mutant 'run-tolerant-all "ir/run.rkt" "(and (exn:fail? e) (regexp-match? #px\"no element\" (exn-message e)))" "(exn:fail? e)"
           "an iteration's path: every error is no items")
   (mutant 'run-tolerant-none "ir/run.rkt" "(and (exn:fail? e) (regexp-match? #px\"no element\" (exn-message e)))" "#f"
           "an iteration's path: no error is no items")
   (mutant 'run-repeat-order "ir/run.rkt" "               (cons child (walk child))))))" "               (append (walk child) (list child))))))"
           "a repeat's item after what is reached from it")
   (mutant 'run-ext-index "ir/run.rkt" "(let ([e (hash-set consts \"rowIndex\" (list i))])" "(let ([e (hash-set consts \"rowIndex\" (list 0))])"
           "%rowIndex always 0")
   (mutant 'run-type-filter "ir/run.rkt" "          #:when (eq? (fhir-type r) type)\n          #:when (let ([fc (list r)])"
           "          #:when (let ([fc (list r)])" "the closure back end reads resources of every type")
   (mutant 'run-product-empty "ir/run.rkt" "       ['() (lambda (focus idx ext) (list '()))]" "       ['() (lambda (focus idx ext) '())]"
           "a product of no parts has no row (sof-closure)")
   (mutant 'run-union-reverse "ir/run.rkt" "     (lambda (focus idx ext) (append* (for/list ([s (in-list ss)]) (s focus idx ext))))]))"
           "     (lambda (focus idx ext) (append* (for/list ([s (in-list (reverse ss))]) (s focus idx ext))))]))" "union branches reversed (sof-closure)")
   (mutant 'run-each-index "ir/run.rkt" "       (cond [(pair? items) (append* (for/list ([f (in-list items)] [i (in-naturals)]) (sb f i ext)))]"
           "       (cond [(pair? items) (append* (for/list ([f (in-list items)] [i (in-naturals)]) (sb f idx ext)))]" "a forEach's items keep the outer index (sof-closure)")
   (mutant 'run-null-index "ir/run.rkt" "     (lambda (focus idx ext)\n       (define e (ext 0))" "     (lambda (focus idx ext)\n       (define e (ext idx))"
           "the null row read at the outer index (sof-closure)")
   (mutant 'tree-ornull "ir/run.rkt" "             [or-null (rows-at or-null #f 0)]" "             [or-null '()]" "forEachOrNull gives no row (sof-tree)")
   (mutant 'tree-product-order "ir/run.rkt" "      [(rows-product parts) (product (for/list ([part (in-list parts)]) (rows-at part focus idx)))]"
           "      [(rows-product parts) (product (reverse (for/list ([part (in-list (reverse parts))]) (rows-at part focus idx))))]"
           "the parts of a product computed last first (sof-tree: an error raised in another order)")
   (mutant 'run-env-root "ir/run.rkt" "(define (run-env focus ext) (env focus 0 '() (box (hash)) ext focus))"
           "(define (run-env focus ext) (env focus 0 '() (box (hash)) ext '()))" "a path's root (%resource) is nothing")
   (mutant 'run-names "ir/run.rkt" "(cons (row-column-name (car c)) (cell (car c) ((cdr c) fc (run-env fc e)))))))]"
           "(cons (row-column-name (car (car cols))) (cell (car c) ((cdr c) fc (run-env fc e)))))))]" "every cell named as the first column (sof-closure)")
   ;; ---- ir/passes.rkt ----------------------------------------------------------------------------
   (mutant 'refkey-any-type "ir/passes.rkt" "#px\"^\\\\^([A-Za-z0-9_]+)/" "#px\"^\\\\^([^/]+)/"
           "refkey takes a type that is no plain name")
   (mutant 'refkey-replacement "ir/passes.rkt" "(app literal \"^[^/]+/\") (app literal \"\")) loc)" "(app literal \"^[^/]+/\") _) loc)"
           "refkey takes any replacement")
   ;; ---- ir/catalogue.rkt -------------------------------------------------------------------------
   (mutant 'native-of-empty "ir/catalogue.rkt" "(and (> (string-length s) (add1 n))" "(and (>= (string-length s) (add1 n))"
           "reference-of? takes Type/ with nothing after it")
   (mutant 'native-id-leading "ir/catalogue.rkt" "(if (and i (> i 0)) (substring s (add1 i)) s))" "(if i (substring s (add1 i)) s))"
           "reference-id cuts a leading slash")
   (mutant 'checked-never "ir/catalogue.rkt" "    [(list (? fhir? node)) (cond [(static-problem text (fhir-type node)) => raise])]"
           "    [(list (? fhir? node)) (void)]" "sof.checked checks nothing")
   (mutant 'checked-strict "ir/catalogue.rkt" "(analyze (path-ast text) type #:strict? #f)" "(analyze (path-ast text) type #:strict? #t)"
           "the static pass strict")
   (mutant 'checked-after "ir/catalogue.rkt" "  (match focus\n    [(list (? fhir? node))" "  (ev (cadr operands) focus env)\n  (match focus\n    [(list (? fhir? node))"
           "sof.checked evaluates the path before it checks it")
   ;; ---- ir.rkt -----------------------------------------------------------------------------------
   (mutant 'made-key "ir.rkt" "(define key (list (current-ir-arm) (current-ir-passes) (current-row-passes)))" "(define key '())"
           "a view node's program kept whatever the arm and passes")))

;; EQUIVALENT : Name -> String   mutants shown to change nothing observable, and why
(define equivalent
  (hash 'lower-item-primitive
        (string-append "ir/types gives a primitive's items no type (name.given: #f), so the guard it removes never "
                       "sees one; and were it to, FHIRPath's lowering for a primitive type is the program it lowers "
                       "for none (checked over seven paths, every pass on: the registry holds no schema of a "
                       "primitive to resolve a step against)")
        'run-null-index
        (string-append "a null row is reached only as a forEachOrNull's rows when its path has no item, and run.rkt "
                       "stages it called with the index 0 there (`(sn #f 0 ext)`): the index it is handed is 0 "
                       "whichever it reads")))

(define test-files '("ir/catalogue.rkt" "ir/passes.rkt" "ir/lower.rkt" "ir.rkt" "tests/ir-native-test.rkt" "tests/ir-test.rkt" "tests/ir-r4-test.rkt"))
(define make-files (append test-files '("ir/run.rkt" "view.rkt")))

;; run : Path (listof String) -> (values Boolean String)
(define (run dir args)
  (define out (open-output-string))
  (define ok?
    (parameterize ([current-directory (build-path dir "sql-on-fhir")]
                   [current-output-port out] [current-error-port out]
                   [current-environment-variables (environment-variables-copy (current-environment-variables))])
      (putenv "PLTCOLLECTS" (string-append (path->string dir) ":"))
      (apply system* (find-executable-path "raco") args)))
  (values ok? (get-output-string out)))

;; failing-files : String -> (listof String)   the test files raco test's output says failed
(define (failing-files log)
  (define-values (_ failed)
    (for/fold ([file #f] [failed '()]) ([line (in-list (string-split log "\n"))])
      (define header (regexp-match #rx"^raco test: (?:\\(submod )?\\(file \"([^\"]+)\"\\)" line))
      (cond [header (values (cadr header) failed)]
            [(and file (or (regexp-match? #rx"^(FAILURE|ERROR)" line) (regexp-match? #rx" [1-9][0-9]* result differences" line)
                           (regexp-match? #rx"^[^ ].*(error|violation|does not verify)" line)))
             (values file (if (member file failed) failed (cons file failed)))]
            [else (values file failed)])))
  (reverse failed))

;; apply-mutant! : Path Mutant -> String   the file's text before
(define (apply-mutant! dir m)
  (define file (build-path dir "sql-on-fhir" (mutant-file m)))
  (define text (file->string file))
  (define n (length (regexp-match-positions* (regexp-quote (mutant-old m)) text)))
  (unless (= n 1) (error 'mutation "~a: the text to change occurs ~a times in ~a" (mutant-name m) n (mutant-file m)))
  (call-with-output-file file #:exists 'truncate
    (lambda (o) (write-string (string-replace text (mutant-old m) (mutant-new m) #:all? #f) o)))
  text)

(module+ main
  (define only #f) (define keep? #f) (define check? #f)
  (command-line #:once-each
                [("--only") names "mutants to run (comma-separated)" (set! only (map string->symbol (string-split names ",")))]
                [("--keep") "keep the copy" (set! keep? #t)]
                [("--check") "only say whether each mutant's text occurs once in its file" (set! check? #t)])
  (when check?
    (for ([m (in-list mutants)])
      (define text (file->string (collection-file-path (mutant-file m) "sql-on-fhir")))
      (define n (length (regexp-match-positions* (regexp-quote (mutant-old m)) text)))
      (unless (= n 1) (printf "  ~a: ~a occurrences in ~a\n" (mutant-name m) n (mutant-file m))))
    (printf "mutation: ~a mutants checked\n" (length mutants))
    (exit 0))
  (define base (or (getenv "SQL_ON_FHIR_MUTATION_DIR") (find-system-path 'temp-dir)))
  (define dir (make-temporary-file "sof-mutation-~a" 'directory base))
  (define-values (src _n _d) (split-path (collection-file-path "view.rkt" "sql-on-fhir")))
  (copy-directory/files src (build-path dir "sql-on-fhir"))
  (for ([p (in-list (for/list ([p (in-directory (build-path dir "sql-on-fhir"))]
                               #:when (and (directory-exists? p) (member (path->string (file-name-from-path p)) '("compiled" ".git"))))
                      p))]
        #:when (directory-exists? p))
    (delete-directory/files p))
  (printf "mutation: the package copied to ~a; compiling it\n" dir) (flush-output)
  (define-values (built? log) (run dir (cons "make" make-files)))
  (unless built? (display log) (error 'mutation "the unmutated copy does not compile"))
  (define-values (clean? clean-log) (run dir (cons "test" test-files)))
  (unless clean? (display clean-log) (error 'mutation "the unmutated copy fails its tests"))
  (define chosen (if only (filter (lambda (m) (memq (mutant-name m) only)) mutants) mutants))
  (define results
    (for/list ([m (in-list chosen)])
      (define before (apply-mutant! dir m))
      (define t0 (current-inexact-milliseconds))
      (define-values (compiled? clog) (run dir (cons "make" make-files)))
      (define-values (passed? tlog) (if compiled? (run dir (cons "test" test-files)) (values #f "")))
      (call-with-output-file (build-path dir "sql-on-fhir" (mutant-file m)) #:exists 'truncate (lambda (o) (write-string before o)))
      (define verdict (cond [(not compiled?) 'stillborn] [passed? 'survived] [else 'killed]))
      (define by (if (eq? verdict 'killed) (failing-files tlog) '()))
      (printf "  ~a ~a (~a s)~a\n" verdict (mutant-name m) (round (/ (- (current-inexact-milliseconds) t0) 1000))
              (if (pair? by) (format " — by ~a" (string-join by ", ")) ""))
      (flush-output)
      (list m verdict by)))
  (define (count-of v) (count (lambda (r) (eq? (cadr r) v)) results))
  (define survivors (for/list ([r (in-list results)] #:when (eq? (cadr r) 'survived)) (car r)))
  (define shown (filter (lambda (m) (hash-ref equivalent (mutant-name m) #f)) survivors))
  (printf "mutation: ~a mutants: ~a killed, ~a survived (~a shown equivalent), ~a stillborn; score ~a% (killed of the non-equivalent)\n"
          (length results) (count-of 'killed) (count-of 'survived) (length shown) (count-of 'stillborn)
          (let ([d (- (length results) (count-of 'stillborn) (length shown))])
            (if (zero? d) 100 (round (* 100 (/ (count-of 'killed) d))))))
  (for ([m (in-list survivors)])
    (printf "  survived ~a: ~a~a\n" (mutant-name m) (mutant-why m)
            (let ([w (hash-ref equivalent (mutant-name m) #f)]) (if w (format "\n    EQUIVALENT: ~a" w) "\n    NOT SHOWN EQUIVALENT"))))
  (unless keep? (delete-directory/files dir)))
