#lang racket/base

;;; script.rkt — a `.sql` file as the IG's resources (LANGUAGE.md, "SQL files").
;;;
;;; What a data scientist writes is SQL, as they would write it against any database:
;;;
;;;     -- @param: since date
;;;     SELECT p.gender, count(*) AS n
;;;     FROM fhir.Patient p
;;;     WHERE p.birthDate >= :since
;;;     GROUP BY p.gender
;;;
;;; and what comes out is what the IG defines: a SQLQuery Library (its SQL, its parameters, the
;;; tables it depends on) and, for each `fhir.<Type> alias`, a ViewDefinition nobody wrote, with a
;;; column for each FHIRPath the SQL reads of the alias (sources.rkt). Nothing runs: compiling a
;;; script reads no data.
;;;
;;; The file is a script: statements separated by `;`.
;;;   - `CREATE VIEW name AS <query>` is a SQLView, as `CREATE VIEW` is a view in SQL: other
;;;     statements select from it by its name;
;;;   - a statement that reads (SELECT, WITH, VALUES) is a SQLQuery;
;;;   - the comments of a statement may hold the IG's annotations ("SQL Annotations": `@name`,
;;;     `@title`, `@param: name type`, `@relatedDependency: URL as label`, …), which are that
;;;     statement's. A file of one query is exactly the IG's annotated SQL file.
;;; The tables a statement's SQL names are found: those its annotations name; a SQL view of the
;;; same file by its name; a table the caller knows (#:tables, name -> canonical); `fhir.<Type>`.
;;;
;;; SQL itself is the database's to judge. What is read here is no more than the IG's form needs:
;;; where statements end, their comments, `:name` parameters (sql-text.rkt) and the FHIRPath after
;;; an alias, which is read by the source language's tokenizer (parser/lexer.rkt).
;;;
;;; Data definitions.
;;; A Scripted is (scripted resource loc): a resource as JSON and where its statement begins.
;;; A Statement is (stmt n kind name name-tok artifact from to body-from body-to content-from toks
;;;   first): its number, 'query | 'view, its name and the token that says it (#f when it is not
;;;   written), its Artifact before the file's other statements have had their say, the offsets of
;;;   the statement, of its query and of where its SQL text (the content) begins, the query's
;;;   tokens, and its first token.
;;; A problem of the text is raised as an exn:fail:diagnostic at its place; what the IG's builder
;;; list asks to be told (an annotation it does not define, a type that is none of the six) is a
;;; warning.

(require racket/contract racket/list racket/match racket/string
         "parser/lexer.rkt" "library.rkt" "sources.rkt" "annotations.rkt"
         (only-in "sql-text.rkt" sql-pieces sql-parameters sql-words reading-statement?)
         (only-in fhir/diagnostic diagnostic diagnostic? diagnostic-loc diagnostic-message loc loc-position
                  exn:fail:diagnostic exn:fail:diagnostic? exn:fail:diagnostic-diagnostic)
         (only-in fhirpath/parser/parse parse-fhirpath))

(provide
 (struct-out scripted)
 (contract-out
  ;; compile-sql : text [source] -> (values (Listof Scripted) (Listof diagnostic))   every
  ;; statement's resource — before a statement's Library the ViewDefinitions derived for the
  ;; resources its SQL reads —, and the warnings; raises an exn:fail:diagnostic at a problem.
  ;; #:canonical is where a statement another reads is said to be; #:tables the tables known
  ;; besides the file's own (a name -> its canonical).
  [compile-sql (->* (string?) (any/c #:canonical string? #:tables (hash/c string? string?))
                    (values (listof scripted?) (listof diagnostic?)))]
  ;; sql->resources : text [source] -> (Listof JSON)   the resources alone
  [sql->resources (->* (string?) (any/c #:canonical string? #:tables (hash/c string? string?)) (listof hash?))]
  ;; library->sql : Library -> text   a SQLQuery or SQLView as the file that compiles to it (for a
  ;; query, the IG's annotated file); exn:fail:artifact for one no such file says
  [library->sql (-> hash? string?)]
  ;; resources->sql : (Listof Library) -> text   several, one statement each, separated by `;`
  [resources->sql (-> (listof hash?) string?)]
  ;; default-canonical : the base a statement another reads is said to be at, unless told
  [default-canonical string?]))

(struct scripted (resource loc) #:transparent)
(struct stmt (n kind name name-tok artifact from to body-from body-to content-from toks first) #:transparent)
(define default-canonical "http://example.org")

;; ---- places and problems --------------------------------------------------------------------------
(define current-text (make-parameter ""))
(define current-source (make-parameter #f))
;; offset-loc : from to -> loc   (lines and columns counted from 1; a column in characters)
(define (offset-loc from to)
  (define t (current-text))
  (define-values (line start)
    (for/fold ([line 1] [start 0]) ([i (in-range (min from (string-length t)))])
      (if (char=? (string-ref t i) #\newline) (values (add1 line) (add1 i)) (values line start))))
  (loc (current-source) line (add1 (- from start)) (add1 from) (max 0 (- to from))))
(define (raise-problem message l)
  (raise (exn:fail:diagnostic message (current-continuation-marks) (diagnostic 'sql-on-fhir 'compile 'error message l))))
(define (problem-at from to fmt . args) (raise-problem (apply format fmt args) (offset-loc from to)))
(define (problem t fmt . args) (raise-problem (apply format fmt args) (offset-loc (tok-start t) (tok-end t))))

;; ---- the text cut into statements ---------------------------------------------------------------
;; statement-ranges : text -> (Listof (cons from to))   each statement's text, without its `;`: a
;; `;` outside comments and quotes ends one. What holds nothing but space and comments is none.
(define (statement-ranges text)
  (define-values (ranges start _)
    (for/fold ([ranges '()] [start 0] [at 0]) ([p (in-list (sql-pieces text))])
      (define end (+ at (string-length (cdr p))))
      (if (eq? (car p) 'other)
          (let loop ([ranges ranges] [start start] [i at])
            (define j (for/first ([k (in-range i end)] #:when (char=? (string-ref text k) #\;)) k))
            (if j (loop (cons (cons start j) ranges) (add1 j) (add1 j)) (values ranges start end)))
          (values ranges start end))))
  (filter (lambda (r) (code-in? text (car r) (cdr r))) (reverse (cons (cons start (string-length text)) ranges))))

;; code-in? : text from to -> boolean   is there anything but space and comments between?
(define (code-in? text from to)
  (for/or ([p (in-list (sql-pieces (substring text from to)))])
    (and (not (memq (car p) '(line block))) (regexp-match? #px"\\S" (cdr p)))))

;; masked : text -> text   the comments as space (a line break kept): what the tokenizer reads
(define (masked text)
  (string-append*
   (for/list ([p (in-list (sql-pieces text))])
     (if (memq (car p) '(line block))
         (list->string (for/list ([c (in-string (cdr p))]) (if (char=? c #\newline) c #\space)))
         (cdr p)))))

;; sql-tokens : text source -> (Listof Tok)   the tokens of the source language over SQL: a
;; character the tokenizer takes for no token (`#`, `@x`, a backslash) is read as space, since SQL
;; is not this package's to judge; only the FHIRPath after an alias needs reading, and it has none.
(define (sql-tokens text source)
  (let loop ([s (masked text)])
    (with-handlers ([exn:fail:diagnostic?
                     (lambda (e)
                       (define l (diagnostic-loc (exn:fail:diagnostic-diagnostic e)))
                       (define i (and l (loc-position l) (sub1 (loc-position l))))
                       (if (and i (< -1 i (string-length s)) (not (char-whitespace? (string-ref s i))))
                           (loop (string-append (substring s 0 i) " " (substring s (add1 i))))
                           '()))])
      (vector->list (tokenize s source)))))

;; trimmed-end : text from to -> offset   where the text between ends, space at its end left out
(define (trimmed-end text from to)
  (let loop ([j to]) (if (and (> j from) (char-whitespace? (string-ref text (sub1 j)))) (loop (sub1 j)) j)))
(define (trimmed-start text from to)
  (let loop ([i from]) (if (and (< i to) (char-whitespace? (string-ref text i))) (loop (add1 i)) i)))

(define (word-ci? t w) (and t (string-ci=? (tok-text t) w)))

;; ---- a statement --------------------------------------------------------------------------------
;; statement-of : text source all-toks n (cons from to) whole-file? -> (values Statement notes)
(define (statement-of text source all n range whole?)
  (match-define (cons from to) range)
  (define toks (filter (lambda (t) (and (>= (tok-start t) from) (<= (tok-end t) to))) all))
  (define first (car toks))
  (define-values (kind name-tok body after-as)
    (cond
      [(word-ci? first "create")
       (define rest (cdr toks))
       (define (expected what t) (if t (problem t "~a" what) (problem first "~a" what)))
       (unless (word-ci? (and (pair? rest) (car rest)) "view")
         (expected "a SQL file creates views alone: CREATE VIEW name AS SELECT …" (and (pair? rest) (car rest))))
       (define nm (and (pair? (cdr rest)) (cadr rest)))
       (unless (and nm (eq? (tok-type nm) 'WORD)) (expected "the view's name is expected: CREATE VIEW name AS SELECT …" nm))
       (define as (and (pair? (cddr rest)) (caddr rest)))
       (unless (word-ci? as "as") (expected "AS and the view's query are expected: CREATE VIEW name AS SELECT …" as))
       (when (null? (cdddr rest)) (problem as "the view's query is expected after AS: CREATE VIEW name AS SELECT …"))
       (values 'view nm (cdddr rest) (tok-end as))]
      [else (values 'query #f toks #f)]))
  (define body-from (tok-start (car body)))
  (define body-to (if whole? to (trimmed-end text body-from to)))
  (define body-text (substring text body-from body-to))
  (unless (reading-statement? body-text)
    (problem (car body) "a statement of a SQL file is a query — it begins SELECT, WITH or VALUES — or CREATE VIEW name AS a query"))
  (define start (trimmed-start text from to))
  ;; the IG's annotations are the statement's comments; a query's content is its text as it stands
  ;; (a file of one query: the file), a view's its query
  (define said-text (if whole? text (substring text start body-to)))
  (define-values (a notes) (annotated-sql->artifact said-text (and whole? source (format "~a" source))))
  (define name
    (cond
      [(eq? kind 'view)
       (define written (tok-text name-tok))
       (define annotated (findf (lambda (x) (equal? (car x) "name")) (annotations said-text)))
       (when (and annotated (not (equal? (cdr annotated) written)))
         (problem name-tok "@name says `~a`, and CREATE VIEW calls the view `~a`: a view is called what CREATE VIEW calls it" (cdr annotated) written))
       written]
      [else (artifact-name a)]))
  (when (and (eq? kind 'view) (pair? (artifact-params a)))
    (problem name-tok "a SQL view takes no parameters (@param): a query does"))
  ;; every `:name` the SQL reads is declared
  (for ([p (in-list (sql-parameters body-text))])
    (unless (findf (lambda (q) (equal? (param-name q) p)) (artifact-params a))
      (define m (car (regexp-match-positions (pregexp (string-append ":" (regexp-quote p) "(?![A-Za-z0-9_])")) body-text)))
      (define at (cons (+ body-from (car m)) (+ body-from (cdr m))))
      (if (eq? kind 'view)
          (problem-at (car at) (cdr at) "the SQL reads `:~a`: a SQL view takes no parameters (a query does: -- @param: ~a string)" p p)
          (problem-at (car at) (cdr at) "the SQL reads `:~a`, which no annotation declares: -- @param: ~a string (or date, dateTime, integer, decimal, boolean)" p p))))
  ;; (a view's SQL begins after AS: a comment there is its own)
  (define content-from (cond [(eq? kind 'view) (trimmed-start text after-as body-from)] [whole? 0] [else start]))
  (define content-text (substring text content-from (if whole? (string-length text) body-to)))
  (values (stmt n kind name name-tok
                (struct-copy artifact a [kind kind] [name name] [contents (list (content #f content-text))])
                from to body-from body-to content-from
                (filter (lambda (t) (>= (tok-start t) body-from)) body)
                first)
          (for/list ([note (in-list notes)])
            (diagnostic 'sql-on-fhir 'compile 'warning note (offset-loc start (+ start 1))))))

;; ---- the file ---------------------------------------------------------------------------------------
(define (compile-sql text [source #f] #:canonical [base default-canonical] #:tables [known (hash)])
  (parameterize ([current-text text] [current-source source])
    (define ranges (statement-ranges text))
    (define all (sql-tokens text source))
    ;; a file of one statement and no `;` is the IG's annotated file: its text is the statement's
    (define whole? (and (= (length ranges) 1) (= (cdar ranges) (string-length text))))
    (define-values (stmts notes)
      (for/fold ([ss '()] [ns '()] #:result (values (reverse ss) ns)) ([r (in-list ranges)] [n (in-naturals 1)])
        (define-values (s more) (statement-of text source all n r whole?))
        ;; a query of a file of several statements is named by its own `@name` (the file's name
        ;; names one query: it wrote `name: null` before)
        (unless (or whole? (stmt-name s))
          (problem (stmt-first s) "a file of several statements names each query: -- @name: <its name> before it"))
        (when (and (stmt-name s) (findf (lambda (o) (equal? (stmt-name o) (stmt-name s))) ss))
          (if (stmt-name-tok s)
              (problem (stmt-name-tok s) "two statements are called `~a`" (stmt-name s))
              (problem (stmt-first s) "two statements are called `~a`" (stmt-name s))))
        (values (cons s ss) (append ns more))))
    (values (linked stmts base known text) notes)))

(define (sql->resources text [source #f] #:canonical [base default-canonical] #:tables [known (hash)])
  (define-values (all _) (compile-sql text source #:canonical base #:tables known))
  (map scripted-resource all))

;; linked : (Listof Statement) base known text -> (Listof Scripted)
;; A table a statement's SQL names without an annotation saying where it is is found for it: a SQL
;; view of the same file by its name; a table the caller knows; `fhir.<Type> alias`, for which a
;; ViewDefinition is derived and stands before the Library. A SQL view another statement reads is
;; said to be at <base>/Library/<name>.
(define (linked stmts base known text)
  (define own
    (for/fold ([h (hash)]) ([s (in-list stmts)])
      (if (and (eq? (stmt-kind s) 'view) (sql-name? (stmt-name s)) (not (hash-has-key? h (stmt-name s))))
          (hash-set h (stmt-name s) s)
          h)))
  (define (url-of name) (format "~a/Library/~a" base name))
  (define finished (for/hasheq ([s (in-list stmts)]) (values s (finish s own url-of base known text))))
  (define read-by-another
    (for*/fold ([h (hasheq)]) ([f (in-hash-values finished)] [name (in-list (caddr f))])
      (hash-set h (hash-ref own name) name)))
  (append*
   (for/list ([s (in-list stmts)])
     (define at (offset-loc (tok-start (stmt-first s)) (tok-end (stmt-first s))))
     (match-define (list views a _) (hash-ref finished s))
     (define name (hash-ref read-by-another s #f))
     (define a* (if name (struct-copy artifact a [elements (hash-set (artifact-elements a) 'url (url-of name))]) a))
     (append (for/list ([v (in-list views)]) (scripted v at))
             (list (scripted (artifact->library a*) at))))))

;; finish : Statement own url-of base known text -> (list derived-views Artifact names-of-own-tables-read)
(define (finish s own url-of base known text)
  (define a (stmt-artifact s))
  (define said (map dep-label (artifact-deps a)))
  (define sc (scan-sql (stmt-toks s) (lambda (t message) (problem t "~a" message))))
  (define sources (scan-sources sc))
  (define stem
    (let ([name (stmt-name s)])
      (if name
          (let ([plain (regexp-replace* #px"[^A-Za-z0-9_]" name "_")]) (if (regexp-match? #px"^[A-Za-z]" plain) plain (string-append "q_" plain)))
          (format "q~a" (stmt-n s)))))
  (define (table-of alias) (format "~a_~a" stem alias))
  (define columns                       ; alias -> (Listof (cons path name)), in the order read
    (for/hash ([src (in-list sources)])
      (define alias (source-alias src))
      (define paths
        (for/list ([r (in-list (scan-readings sc))] #:when (equal? (reading-alias r) alias))
          (define path (substring text (reading-from r) (reading-to r)))
          (with-handlers ([exn:fail:diagnostic?
                           (lambda (e) (problem-at (reading-from r) (reading-to r) "`~a.~a` reads ~s, which is not FHIRPath: ~a" alias path path
                                                   (diagnostic-message (exn:fail:diagnostic-diagnostic e))))])
            (parse-fhirpath path))
          path))
      (values alias (column-names paths))))
  (for ([src (in-list sources)])
    (define label (table-of (source-alias src)))
    (when (or (member label said) (hash-has-key? own label))
      (problem (source-tok src) "the table of `~a` would be named `~a`, which names another table here: give it another alias" (source-alias src) label)))
  (define status (let ([st (hash-ref (artifact-elements a) 'status #f)]) (if (string? st) st (hash-ref (default-elements (artifact-kind a)) 'status))))
  (define views
    (for/list ([src (in-list sources)])
      (define alias (source-alias src))
      (define cols (hash-ref columns alias))
      (hasheq 'resourceType "ViewDefinition"
              'name (table-of alias)
              'url (format "~a/ViewDefinition/~a" base (table-of alias))
              'status status
              'resource (source-type src)
              'select (list (hasheq 'column
                                    (if (null? cols)
                                        ;; a table nothing is read of still has its rows: one to a resource
                                        (list (hasheq 'path "getResourceKey()" 'name "id"))
                                        (for/list ([c (in-list cols)]) (hasheq 'path (car c) 'name (cdr c)))))))))
  ;; the SQL, each source as its table and each reading as its column (a query's comments kept)
  (define old (content-sql (car (artifact-contents a))))
  (define sql
    (if (null? sources)
        old
        (let ([cf (stmt-content-from s)])
          (string-append (substring old 0 (- (stmt-body-from s) cf))
                         (rewritten text (stmt-body-from s) (stmt-body-to s) sc table-of
                                    (lambda (alias path) (cdr (assoc path (hash-ref columns alias)))))
                         (substring old (- (stmt-body-to s) cf))))))
  ;; the tables the SQL names besides
  (define aliases (map source-alias sources))
  (define words (remove-duplicates (sql-words (substring text (stmt-body-from s) (stmt-body-to s)))))
  (define-values (found own-read)
    (for/fold ([found '()] [own-read '()] #:result (values (reverse found) (reverse own-read)))
              ([w (in-list words)]
               #:unless (or (member w said) (member w aliases) (equal? w (stmt-name s))))
      (cond [(hash-ref own w #f) (values (cons (dep w (url-of w) #f) found) (cons w own-read))]
            [(hash-ref known w #f) => (lambda (canonical) (values (cons (dep w canonical #f) found) own-read))]
            [else (values found own-read)])))
  (list views
        (struct-copy artifact a
                     [deps (append (artifact-deps a)
                                   (for/list ([v (in-list views)]) (dep (hash-ref v 'name) (hash-ref v 'url) #f))
                                   found)]
                     [contents (list (content #f sql))])
        own-read))

;; ---- back to SQL -----------------------------------------------------------------------------------
;; library->sql : a query is the IG's annotated file; a view is `CREATE VIEW name AS` its SQL, after
;; the annotations of its other elements. Either is held to compiling back to the Library, but for
;; a query's text (which is the file, annotations and all).
(define (library->sql l)
  (define a (library->artifact l))
  (define (refuse fmt . args) (raise (exn:fail:artifact (apply format fmt args) (current-continuation-marks))))
  (define text
    (case (artifact-kind a)
      [(query) (artifact->annotated-sql a)]
      [else
       (define name (artifact-name a))
       (unless (and name (sql-name? name)) (refuse "a SQL view is written CREATE VIEW <name>: this one has ~a" (if name (format "the name ~s" name) "no name")))
       ;; its other elements, written as a query's would be (the annotation writer's own checks)
       (define as-query (artifact->annotated-sql (struct-copy artifact a [kind 'query] [name #f] [contents (list (content #f "SELECT 1"))])))
       (define header (substring as-query 0 (- (string-length as-query) (string-length "SELECT 1"))))
       (define cs (artifact-contents a))
       (string-append header "CREATE VIEW " name " AS\n" (content-sql (car cs)))]))
  (define back
    (with-handlers ([exn:fail:diagnostic? (lambda (e) (refuse "the SQL it would be written as does not compile: ~a" (exn-message e)))])
      (sql->resources text)))
  (define back-a (and (pair? back) (library->artifact (last back))))
  (unless (and (= (length back) 1)
               (equal? (struct-copy artifact back-a [contents '()]) (struct-copy artifact a [contents '()]))
               (or (eq? (artifact-kind a) 'query) (equal? (artifact-contents back-a) (artifact-contents a))))
    (refuse "the Library is not what its SQL file would say (an element no annotation names, or SQL that reads `fhir.<Type>`)"))
  text)

(define (resources->sql ls)
  (string-join (for/list ([l (in-list ls)])
                 (define t (library->sql l))
                 (substring t 0 (trimmed-end t 0 (string-length t))))
               ";\n\n"
               #:after-last "\n"))

(module+ test
  (require rackunit (only-in fhir/diagnostic loc-line loc-column diagnostic-severity))
  (define (library-of text) (last (sql->resources text)))
  (define (problem-of text)
    (with-handlers ([exn:fail:diagnostic? (lambda (e) (define d (exn:fail:diagnostic-diagnostic e))
                                            (list (loc-line (diagnostic-loc d)) (loc-column (diagnostic-loc d)) (diagnostic-message d)))])
      (sql->resources text "q.sql")
      'compiled))

  (test-case "a file of one query is the IG's annotated file"
    (define text "/*\n@name: born_since\n@title: Born since\n*/\n-- @param: since date\nSELECT id FROM patients WHERE born >= :since\n")
    (define l (library-of text))
    (check-equal? (hash-ref l 'name) "born_since")
    (check-equal? (hash-ref l 'title) "Born since")
    (check-equal? (map (lambda (p) (hash-ref p 'name)) (hash-ref l 'parameter)) '("since"))
    (check-equal? (library->artifact l)
                  (let-values ([(a _) (annotated-sql->artifact text)]) a)))

  (test-case "resources as tables: the views derived, the SQL rewritten, the comments kept"
    (define rs (sql->resources "-- @name: by_sex\nSELECT p.gender AS sex, count(*) AS n\nFROM fhir.Patient p\nGROUP BY p.gender"))
    (check-equal? (map (lambda (r) (hash-ref r 'resourceType)) rs) '("ViewDefinition" "Library"))
    (check-equal? (hash-ref (car rs) 'name) "by_sex_p")
    (check-equal? (hash-ref (car rs) 'select) (list (hasheq 'column (list (hasheq 'path "gender" 'name "gender")))))
    (define a (library->artifact (cadr rs)))
    (check-equal? (content-sql (car (artifact-contents a)))
                  "-- @name: by_sex\nSELECT p.\"gender\" AS sex, count(*) AS n\nFROM by_sex_p p\nGROUP BY p.\"gender\"")
    (check-equal? (map dep-label (artifact-deps a)) '("by_sex_p")))

  (test-case "a script: CREATE VIEW is a SQL view, found by its name"
    (define rs (sql->resources (string-append "CREATE VIEW women AS SELECT p.id FROM fhir.Patient p WHERE p.gender = 'female';\n\n"
                                              "-- @name: how_many\nSELECT count(*) AS n FROM women")))
    (check-equal? (map (lambda (r) (list (hash-ref r 'resourceType) (hash-ref r 'name))) rs)
                  '(("ViewDefinition" "women_p") ("Library" "women") ("Library" "how_many")))
    (check-equal? (library-kind (cadr rs)) 'view)
    (check-equal? (hash-ref (cadr rs) 'url) "http://example.org/Library/women")
    (check-equal? (content-sql (car (artifact-contents (library->artifact (cadr rs)))))
                  "SELECT p.\"id\" FROM women_p p WHERE p.\"gender\" = 'female'")
    (check-equal? (map dep-label (artifact-deps (library->artifact (caddr rs)))) '("women")))

  (test-case "SQL the source language has no token for is SQL all the same"
    (check-equal? (hash-ref (library-of "SELECT a #>> '{b}' FROM t WHERE x = @y") 'resourceType) "Library"))

  (test-case "problems at their places"
    (check-equal? (problem-of "SELECT id FROM t WHERE born >= :since")
                  '(1 32 "the SQL reads `:since`, which no annotation declares: -- @param: since string (or date, dateTime, integer, decimal, boolean)"))
    (check-equal? (problem-of "CREATE TABLE x (a int)") '(1 8 "a SQL file creates views alone: CREATE VIEW name AS SELECT …"))
    (check-equal? (problem-of "DELETE FROM t") '(1 1 "a statement of a SQL file is a query — it begins SELECT, WITH or VALUES — or CREATE VIEW name AS a query"))
    (check-equal? (problem-of "CREATE VIEW v AS SELECT a FROM t WHERE b = :b")
                  '(1 44 "the SQL reads `:b`: a SQL view takes no parameters (a query does: -- @param: b string)"))
    (check-equal? (problem-of "SELECT p.nmae( FROM fhir.Patient p") '(1 14 "this `(` is not closed"))
    (check-equal? (problem-of "CREATE VIEW v AS SELECT 1;\nCREATE VIEW v AS SELECT 2") '(2 13 "two statements are called `v`"))
    (check-equal? (problem-of "CREATE VIEW v AS SELECT 1;\nSELECT * FROM v")
                  '(2 1 "a file of several statements names each query: -- @name: <its name> before it")))

  (test-case "the annotations' own notes are warnings"
    (define-values (_ notes) (compile-sql "-- @colour: blue\nSELECT 1"))
    (check-equal? (map diagnostic-severity notes) '(warning)))

  (test-case "back to SQL, and compiled again it is the Library"
    (define q (library-of "/*\n@name: q\n*/\n-- @param: n integer\nSELECT :n AS n\n"))
    (check-equal? (library-of (library->sql q)) q)
    (define v (car (sql->resources "CREATE VIEW names AS SELECT id FROM t;\n-- @name: all_names\nSELECT * FROM names")))
    (check-regexp-match #rx"`url`" (with-handlers ([exn:fail:artifact? exn-message]) (library->sql v)))
    (check-equal? (library->sql (hash-remove v 'url)) "CREATE VIEW names AS\nSELECT id FROM t")
    (check-equal? (library-of (library->sql (hash-remove v 'url))) (hash-remove v 'url))))
