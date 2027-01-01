#lang racket/base

;;; query.rkt — a SQLQuery or a SQLView, run: the tables it names found, made, and its SQL asked
;;; of them. The steps are the IG's (operations-common, "Supporting artifacts"; the SQLQuery
;;; profile's pages), and the engine underneath is SQLite, in memory, for the length of one run.
;;;
;;;   1. THE GRAPH. Each dependency (a label and a canonical) resolves to a ViewDefinition, a
;;;      ValueSet or a ConceptMap, which are leaves, or to a SQLView, which has dependencies of
;;;      its own (ValueSet and ConceptMap: the guide's draft, terminology.rkt). A canonical is resolved
;;;      once a run: among the artifacts supplied with the call (`context`: by url, and by
;;;      version where the dependency pins one), else by the resolver the caller gives. One
;;;      nothing resolves is the run's failure, naming it; so is a supplied artifact with no url,
;;;      two of one url, and one that no dependency reached. A view that depends on itself,
;;;      through whatever else, is refused (the IG leaves cycles to the implementation).
;;;   2. THE TABLES. A ViewDefinition is a table of the rows the caller's `table` gives for it,
;;;      its columns declared by the types the view states. A ValueSet or a ConceptMap is the table
;;;      of its members or mappings, every one made before any SQL runs. A SQLView is its SQL asked of its own
;;;      tables, and the answer kept as a table (the IG: materialized or inlined is ours to
;;;      choose). A table is made once a run, whatever number of labels name it.
;;;   3. THE SQL. Of a Library's contents the one in this engine's dialect, else the one in no
;;;      dialect; a Library with neither is refused, not translated. It must be one reading
;;;      statement. A parameter is written `:name` and is BOUND, never spliced into the text; a
;;;      name the Library does not declare is refused; one given no value is NULL.
;;;   4. THE ANSWER. The columns, each with the SQL type it was declared with where SQLite knows
;;;      one, and the rows; `limit` cuts the rows after the query has run.
;;;
;;; What fails is an `exn:fail:query` with a kind the operation maps to its outcome:
;;;   'not-found (a dependency), 'context (a supplied artifact), 'invalid (the artifact or its
;;;   SQL), 'parameters (a value for no declared parameter).

(require racket/contract racket/list racket/string racket/match json
         db/base db/sqlite3
         "library.rkt" "sql-text.rkt"
         (only-in "terminology.rkt" terminology? terminology-relation relation? relation-columns relation-rows))

;; ---- data definitions ----------------------------------------------------------------------------
;; A Table is (table-data columns rows): columns (listof Column), rows (listof (listof Cell)),
;;   a Cell a string | exact integer | real | boolean | 'null | list | hash (FHIR JSON).
;; A Column is (column name type): type the SQL type it is declared with — one of `sql-types`'
;;   names — or #f when nothing says.
;; A Result is (result columns rows): a Table as answered.
(struct table-data (columns rows) #:transparent)
(struct column (name type) #:transparent)
(struct result (columns rows) #:transparent)
(struct exn:fail:query exn:fail (kind) #:transparent)
(define (fail kind fmt . args) (raise (exn:fail:query (apply format fmt args) (current-continuation-marks) kind)))

(provide (struct-out table-data) (struct-out column) (struct-out result) (struct-out exn:fail:query)
         (contract-out
          ;; run-artifact : Artifact … -> Result
          ;;   resolve    : canonical-url version|#f -> resource | #f      what the caller holds
          ;;   context    : (listof resource)                               supplied with the call
          ;;   table      : ViewDefinition -> Table                         a view's rows
          ;;   parameters : (hash name Cell)                                values by parameter name
          ;;   relation   : ValueSet | ConceptMap -> Relation               its content (terminology.rkt)
          [run-artifact (->* (artifact? #:resolve (-> string? (or/c string? #f) (or/c hash? #f))
                                        #:table (-> hash? table-data?))
                             (#:context (listof hash?) #:parameters hash? #:limit (or/c exact-nonnegative-integer? #f)
                              #:relation (-> hash? relation?))
                             result?)]
          ;; dependencies : Artifact resolve context -> (listof (cons canonical resource))
          ;;   every artifact the run would read, each once, in the order reached
          [dependencies (->* (artifact? (-> string? (or/c string? #f) (or/c hash? #f))) ((listof hash?))
                             (listof (cons/c string? hash?)))]
          ;; fhir-sql-type : FHIR type name | #f -> SQL type | #f     how a view's column is declared
          [fhir-sql-type (-> (or/c string? #f) (or/c string? #f))]
          ;; sql-types : (listof (list SQL-type value-key))   the IG's table "SQL to FHIR type
          ;;   mapping", for the types this engine declares
          [sql-types (listof (list/c string? symbol?))]
          ;; sql-value-key : SQL type | #f -> value[x] key | #f   by that table
          [sql-value-key (-> (or/c string? #f) (or/c symbol? #f))]
          ;; engine-dialect : string
          [engine-dialect string?]))

(define engine-dialect "sqlite")

;; ---- types -----------------------------------------------------------------------------------------
;; The SQL types a column is declared with, and the `value[x]` each is answered as (the IG's
;; table). A date or a time is kept as the text FHIR writes it (SQLite has no type of its own for
;; one, and a partial date such as 2024 must not become a number): its declared type ends in
;; TEXT, which is what SQLite reads to choose how the column holds a value.
(define sql-types
  '(("BOOLEAN" valueBoolean) ("INTEGER" valueInteger) ("BIGINT" valueInteger64) ("DECIMAL" valueDecimal)
    ("DATE TEXT" valueDate) ("TIMESTAMP TEXT" valueDateTime) ("INSTANT TEXT" valueInstant) ("TIME TEXT" valueTime)
    ("TEXT" valueString)))
(define (sql-value-key type) (cond [(and type (assoc type sql-types)) => cadr] [else #f]))
;; a FHIR primitive, by its name or its type url's last step, as a column of that type
(define by-fhir-type
  (hash "boolean" "BOOLEAN" "integer" "INTEGER" "positiveInt" "INTEGER" "unsignedInt" "INTEGER"
        "integer64" "BIGINT" "decimal" "DECIMAL" "date" "DATE TEXT" "dateTime" "TIMESTAMP TEXT"
        "instant" "INSTANT TEXT" "time" "TIME TEXT"))
(define (fhir-sql-type t)
  (and t (let ([name (last (string-split t "/"))])
           (hash-ref by-fhir-type name (lambda () (and (regexp-match? #px"^[a-z]" name) "TEXT"))))))

;; ---- 1. the graph ------------------------------------------------------------------------------------
(define (split-canonical c) (let ([parts (string-split c "|")]) (values (car parts) (and (pair? (cdr parts)) (cadr parts)))))

;; A Resolved is a leaf's JSON (a ViewDefinition, a ValueSet, a ConceptMap) or a SQLView's Artifact.
;; resolved-graph : Artifact resolve context -> (values (hash canonical Resolved) (listof canonical) (hash canonical resource))
;;   every dependency's resolution, the order the canonicals were first reached in, and the JSON of each
(define (resolved-graph subject resolve context)
  (for ([c (in-list context)])
    (unless (string? (hash-ref c 'url #f))
      (fail 'context "a supplied artifact (~a) has no url: nothing can depend on it"
            (or (hash-ref c 'name #f) (hash-ref c 'id #f) (hash-ref c 'resourceType "?")))))
  (cond [(check-duplicates (map (lambda (c) (hash-ref c 'url)) context))
         => (lambda (u) (fail 'context "two supplied artifacts have the url ~a" u))])
  (define used (make-hash))        ; url -> #t   the supplied artifacts a dependency selected
  (define (supplied url version)
    (for/or ([c (in-list context)])
      (and (equal? (hash-ref c 'url) url)
           (or (not version) (equal? (hash-ref c 'version #f) version))
           (begin (hash-set! used url #t) c))))
  (define resolved (make-hash))
  (define sources (make-hash))
  (define order '())
  ;; reach : Artifact (listof canonical) -> void   resolve what `a` depends on; `path` is how we got here
  (define (reach a path)
    (for ([d (in-list (artifact-deps a))])
      (define canonical (dep-canonical d))
      (when (member canonical path)
        (fail 'invalid "~a depends on itself (through ~a)" canonical (string-join (reverse path) ", ")))
      (unless (hash-has-key? resolved canonical)
        (define-values (url version) (split-canonical canonical))
        (define found (or (supplied url version) (resolve url version)))
        (unless found (fail 'not-found "nothing resolves the dependency ~a (the table `~a`)" canonical (dep-label d)))
        (define r
          (cond [(or (equal? (hash-ref found 'resourceType #f) "ViewDefinition") (terminology? found)) found]
                [(eq? (library-kind found) 'view)
                 (with-handlers ([exn:fail:artifact? (lambda (e) (fail 'invalid "~a" (exn-message e)))])
                   (library->artifact found))]
                [else (fail 'invalid "the dependency ~a is no ViewDefinition, SQLView, ValueSet or ConceptMap" canonical)]))
        (hash-set! resolved canonical r)
        (hash-set! sources canonical found)
        (set! order (cons canonical order))
        (when (artifact? r) (reach r (cons canonical path))))))
  (reach subject '())
  (for ([c (in-list context)])
    (unless (hash-ref used (hash-ref c 'url) #f)
      (fail 'context "the supplied artifact ~a is no dependency of the subject" (hash-ref c 'url))))
  (values resolved (reverse order) sources))

(define (dependencies subject resolve [context '()])
  (define-values (_r order sources) (resolved-graph subject resolve context))
  (for/list ([c (in-list order)]) (cons c (hash-ref sources c))))

;; ---- 2 and 3. tables and SQL ----------------------------------------------------------------------------
(define (quoted name) (string-append "\"" (string-replace name "\"" "\"\"") "\""))

;; cell->sql : Cell -> a value SQLite takes
(define (cell->sql v)
  (cond [(or (eq? v 'null) (void? v) (sql-null? v)) sql-null]
        [(boolean? v) (if v 1 0)]
        [(exact-integer? v) (if (<= (- (expt 2 63)) v (sub1 (expt 2 63))) v (exact->inexact v))]
        [(real? v) (exact->inexact v)]
        [(string? v) v]
        [(symbol? v) (symbol->string v)]
        [else (jsexpr->string v)]))

;; sql->cell : value type -> Cell   a value SQLite answered, read by the type its column declares
(define (sql->cell v type)
  (cond [(sql-null? v) 'null]
        [(and (equal? type "BOOLEAN") (exact-integer? v)) (not (zero? v))]
        [(bytes? v) (bytes->string/latin-1 v)]
        [else v]))

;; make-table! : connection name Table -> void
(define (make-table! db name t)
  (define cols (table-data-columns t))
  (when (null? cols) (fail 'invalid "a table with no columns cannot be selected from"))
  (query-exec db (format "CREATE TABLE ~a (~a)" (quoted name)
                         (string-join (for/list ([c (in-list cols)])
                                        (string-append (quoted (column-name c)) (if (column-type c) (string-append " " (column-type c)) "")))
                                      ", ")))
  (define insert (prepare db (format "INSERT INTO ~a VALUES (~a)" (quoted name)
                                     (string-join (for/list ([_ (in-list cols)]) "?") ", "))))
  (call-with-transaction db (lambda () (for ([row (in-list (table-data-rows t))]) (apply query-exec db insert (map cell->sql row))))))

;; chosen-sql : Artifact -> SQL text   the content for this engine (the IG's rule of choice)
(define (chosen-sql a)
  (define cs (artifact-contents a))
  (define (in dialect) (findf (lambda (c) (equal? (content-dialect c) dialect)) cs))
  (define c (or (in engine-dialect) (in #f)))
  (unless c
    (fail 'invalid "~a has no SQL for this engine (~a) and none in no dialect: its SQL is for ~a"
          (or (artifact-name a) "the Library") engine-dialect
          (string-join (map (lambda (c) (or (content-dialect c) "none")) cs) ", ")))
  (define sql (content-sql c))
  (unless (reading-statement? sql)
    (fail 'invalid "~a: its SQL is not one statement that reads (SELECT, WITH or VALUES)" (or (artifact-name a) "the Library")))
  sql)

;; asked : connection Artifact (hash canonical table-name) (hash name Cell) -> Table
;;   the artifact's SQL over its own labels: each label a view of its table for as long as it runs
(define (asked db a tables parameters)
  (define who (or (artifact-name a) "the Library"))
  (define sql (chosen-sql a))
  (cond [(check-duplicates (map dep-label (artifact-deps a)))
         => (lambda (l) (fail 'invalid "~a: two dependencies are called `~a`" who l))])
  (define declared (map param-name (artifact-params a)))
  (define names (sql-parameters sql))
  (for ([n (in-list names)] #:unless (member n declared))
    (fail 'invalid "~a: its SQL names the parameter :~a, which it does not declare" who n))
  (for ([n (in-hash-keys parameters)] #:unless (member n declared))
    (fail 'parameters "~a declares no parameter `~a`~a" who n
          (if (null? declared) "" (format " (it declares ~a)" (string-join declared ", ")))))
  (define labels (map dep-label (artifact-deps a)))
  (dynamic-wind
   (lambda ()
     (for ([d (in-list (artifact-deps a))])
       (query-exec db (format "CREATE TEMP VIEW ~a AS SELECT * FROM ~a" (quoted (dep-label d))
                              (quoted (hash-ref tables (dep-canonical d)))))))
   (lambda ()
     (define answer
       (with-handlers ([exn:fail:sql? (lambda (e) (fail 'invalid "~a: ~a" who (sql-message e)))])
         (apply query db sql (for/list ([n (in-list names)]) (cell->sql (hash-ref parameters n 'null))))))
     (define cols
       (for/list ([h (in-list (rows-result-headers answer))])
         (column (cdr (assq 'name h)) (let ([d (assq 'decltype h)]) (and d (cdr d) (string-upcase (cdr d)))))))
     (table-data cols
                 (for/list ([row (in-list (rows-result-rows answer))])
                   (for/list ([v (in-vector row)] [c (in-list cols)]) (sql->cell v (column-type c))))))
   (lambda () (for ([l (in-list labels)]) (query-exec db (format "DROP VIEW IF EXISTS ~a" (quoted l)))))))

;; sql-message : exn:fail:sql -> string   SQLite's own words, without the library's frame
(define (sql-message e)
  (define m (regexp-match #px"^[a-z-]+: (.*?)(?:\n|$)" (exn-message e)))
  (if m (cadr m) (exn-message e)))

(define (run-artifact subject #:resolve resolve #:table table
                      #:context [context '()] #:parameters [parameters (hash)] #:limit [limit #f]
                      #:relation [relation terminology-relation])
  (define-values (resolved order _sources) (resolved-graph subject resolve context))
  ;; the content of every value set and concept map, before any SQL runs: one that cannot be told
  ;; whole fails the run here
  (define contents                       ; canonical -> Table
    (for*/hash ([c (in-list order)] [r (in-value (hash-ref resolved c))] #:when (terminology? r))
      (define t (relation r))
      (values c (table-data (for/list ([col (in-list (relation-columns t))]) (column (car col) (cdr col))) (relation-rows t)))))
  (define db (sqlite3-connect #:database 'memory))
  (dynamic-wind
   void
   (lambda ()
     (define tables (make-hash))       ; canonical -> the name of its table
     (define made-so-far 0)
     ;; made : canonical -> table name   the table of a dependency, made the first time it is asked for
     (define (made canonical)
       (or (hash-ref tables canonical #f)
           (let ([name (begin (set! made-so-far (add1 made-so-far)) (format "sof_~a" made-so-far))]
                 [r (hash-ref resolved canonical)])
             (define data
               (cond [(artifact? r)
                      (for ([d (in-list (artifact-deps r))]) (made (dep-canonical d)))
                      (asked db r tables (hash))]
                     [(hash-ref contents canonical #f)]
                     [else (table r)]))
             (make-table! db name data)
             (hash-set! tables canonical name)
             name)))
     (for ([d (in-list (artifact-deps subject))]) (made (dep-canonical d)))
     (define answer (asked db subject tables parameters))
     (define rows (table-data-rows answer))
     (result (table-data-columns answer) (if limit (take rows (min limit (length rows))) rows)))
   (lambda () (disconnect db))))

(module+ test
  (require rackunit (only-in "terminology.rkt" exn:fail:relation?))
  ;; a small world: two views with rows of their own, a view over one, a query over both
  (define patients (hasheq 'resourceType "ViewDefinition" 'url "http://x/ViewDefinition/patients" 'name "patients"))
  (define addresses (hasheq 'resourceType "ViewDefinition" 'url "http://x/ViewDefinition/addresses" 'name "addresses" 'version "2"))
  (define (rows-of view)
    (match (hash-ref view 'name)
      ["patients" (table-data (list (column "id" "TEXT") (column "active" "BOOLEAN") (column "born" "DATE TEXT") (column "weight" "DECIMAL"))
                              '(("p1" #t "1980" 70.5) ("p2" #f "1990-02-01" 82) ("p3" #t null null)))]
      ["addresses" (table-data (list (column "patient_id" #f) (column "city" #f))
                               '(("p1" "Leeds") ("p3" "York") ("p3" "Leeds") ("p2" "Hull")))]))
  (define active
    (artifact->library
     (artifact 'view "active" (hasheq 'url "http://x/Library/active") '()
               (list (dep "p" "http://x/ViewDefinition/patients" #f))
               (list (content #f "SELECT id, born, active FROM p WHERE active")))))
  (define held (list patients addresses active))
  (define (resolve url version)
    (findf (lambda (r) (and (equal? (hash-ref r 'url) url) (or (not version) (equal? (hash-ref r 'version #f) version)))) held))
  (define (query-of sql #:params [params '()] #:deps [deps (list (dep "active_patients" "http://x/Library/active" #f)
                                                                 (dep "a" "http://x/ViewDefinition/addresses" #f))])
    (artifact 'query "q" (hasheq) params deps (list (content #f sql))))
  (define (run a #:parameters [ps (hash)] #:context [ctx '()] #:limit [limit #f] #:resolve [r resolve])
    (run-artifact a #:resolve r #:table rows-of #:parameters ps #:context ctx #:limit limit))
  (define (failure thunk) (with-handlers ([exn:fail:query? (lambda (e) (cons (exn:fail:query-kind e) (exn-message e)))]) (thunk) 'ran))

  (test-case "a query over a view and a SQLView, a parameter bound"
    (define r (run (query-of "SELECT ap.id, ap.born, ap.active, a.city FROM active_patients ap JOIN a ON a.patient_id = ap.id WHERE a.city = :city ORDER BY ap.id"
                             #:params (list (param "city" "string" #f)))
                   #:parameters (hash "city" "Leeds")))
    (check-equal? (result-rows r) '(("p1" "1980" #t "Leeds") ("p3" null #t "Leeds")))
    ;; the declared types travel through the view: a partial date is still its text, a boolean a boolean
    (check-equal? (map column-type (result-columns r)) '("TEXT" "DATE TEXT" "BOOLEAN" #f))
    (check-equal? (map column-name (result-columns r)) '("id" "born" "active" "city")))

  (test-case "a parameter is a value, never text of the SQL"
    (define q (query-of "SELECT count(*) AS n FROM a WHERE city = :city" #:params (list (param "city" "string" #f))
                        #:deps (list (dep "a" "http://x/ViewDefinition/addresses" #f))))
    (check-equal? (result-rows (run q #:parameters (hash "city" "Leeds' OR '1'='1"))) '((0)))
    (check-equal? (result-rows (run q #:parameters (hash "city" "Leeds"))) '((2)))
    ;; no value: NULL
    (check-equal? (result-rows (run q)) '((0))))

  (test-case "the limit cuts the answer, not the query"
    (define q (query-of "SELECT count(*) OVER () AS n, city FROM a ORDER BY city" #:deps (list (dep "a" "http://x/ViewDefinition/addresses" #f))))
    (check-equal? (result-rows (run q #:limit 1)) '((4 "Hull"))))

  (test-case "what is supplied is used before what is held, and must be used"
    (define mine (hasheq 'resourceType "ViewDefinition" 'url "http://x/ViewDefinition/addresses" 'name "patients"))
    ;; (a supplied view of that url is read in place of the held one: its rows are the patients')
    (define q (query-of "SELECT count(*) AS n FROM a" #:deps (list (dep "a" "http://x/ViewDefinition/addresses" #f))))
    (check-equal? (result-rows (run q #:context (list mine))) '((3)))
    (check-equal? (car (failure (lambda () (run q #:context (list (hash-set mine 'url "http://x/ViewDefinition/other")))))) 'context)
    (check-equal? (car (failure (lambda () (run q #:context (list (hash-remove mine 'url)))))) 'context)
    (check-equal? (car (failure (lambda () (run q #:context (list mine mine))))) 'context)
    ;; a pinned version is matched only by that version
    (define pinned (query-of "SELECT count(*) AS n FROM a" #:deps (list (dep "a" "http://x/ViewDefinition/addresses|2" #f))))
    (check-equal? (result-rows (run pinned)) '((4)))
    (check-equal? (car (failure (lambda () (run (query-of "SELECT 1 FROM a" #:deps (list (dep "a" "http://x/ViewDefinition/addresses|9" #f))))))) 'not-found))

  (test-case "what cannot run says why"
    (check-match (failure (lambda () (run (query-of "SELECT 1 FROM nowhere" #:deps (list (dep "t" "http://x/ViewDefinition/none" #f))))))
                 (cons 'not-found (regexp #rx"nothing resolves the dependency http://x/ViewDefinition/none")))
    (check-match (failure (lambda () (run (query-of "SELEC 1" #:deps '()))))
                 (cons 'invalid (regexp #rx"not one statement that reads")))
    (check-match (failure (lambda () (run (query-of "SELECT nope FROM a" #:deps (list (dep "a" "http://x/ViewDefinition/addresses" #f))))))
                 (cons 'invalid (regexp #rx"no such column: nope")))
    (check-match (failure (lambda () (run (query-of "SELECT :x" #:deps '()))))
                 (cons 'invalid (regexp #rx"names the parameter :x, which it does not declare")))
    (check-match (failure (lambda () (run (query-of "SELECT 1" #:deps '()) #:parameters (hash "y" 1))))
                 (cons 'parameters (regexp #rx"declares no parameter `y`")))
    (check-match (failure (lambda () (run (artifact 'query "q" (hasheq) '() '() (list (content "postgresql" "SELECT 1"))))))
                 (cons 'invalid (regexp #rx"no SQL for this engine [(]sqlite[)]")))
    ;; a view that depends on itself
    (define loop (artifact->library (artifact 'view "loop" (hasheq 'url "http://x/Library/loop") '()
                                              (list (dep "me" "http://x/Library/loop" #f)) (list (content #f "SELECT * FROM me")))))
    (check-match (failure (lambda () (run (query-of "SELECT * FROM l" #:deps (list (dep "l" "http://x/Library/loop" #f)))
                                          #:resolve (lambda (u v) (and (equal? u "http://x/Library/loop") loop)))))
                 (cons 'invalid (regexp #rx"depends on itself"))))

  (test-case "a value set and a concept map are tables"
    (define codes (hasheq 'resourceType "ValueSet" 'url "http://x/ValueSet/cities" 'version "1"
                          'expansion (hasheq 'contains (list (hasheq 'system "s" 'code "Leeds") (hasheq 'system "s" 'code "Hull" 'inactive #t)))))
    (define to-county (hasheq 'resourceType "ConceptMap" 'url "http://x/ConceptMap/county"
                              'group (list (hasheq 'source "s" 'target "c"
                                                   'element (list (hasheq 'code "Leeds" 'target (list (hasheq 'code "WY" 'relationship "source-is-narrower-than-target")))
                                                                  (hasheq 'code "York" 'noMap #t))))))
    (define deps (list (dep "a" "http://x/ViewDefinition/addresses" #f) (dep "cities" "http://x/ValueSet/cities|1" #f)
                       (dep "county" "http://x/ConceptMap/county" #f)))
    (define context (list codes to-county))
    (check-equal? (result-rows (run (query-of "SELECT a.patient_id FROM a WHERE EXISTS (SELECT 1 FROM cities WHERE cities.code = a.city AND (inactive IS NULL OR inactive = FALSE)) ORDER BY 1" #:deps deps) #:context context))
                  '(("p1") ("p3")))
    ;; translated, said to have no mapping, and not in the map at all
    (define r (run (query-of "SELECT DISTINCT a.city, county.target_code, county.source_code IS NULL AS silent FROM a LEFT JOIN county ON county.source_code = a.city ORDER BY 1" #:deps deps) #:context context))
    (check-equal? (result-rows r) '(("Hull" null 1) ("Leeds" "WY" 0) ("York" null 0)))
    ;; inactive is a boolean in the answer
    (check-equal? (result-rows (run (query-of "SELECT code, inactive FROM cities ORDER BY 1" #:deps (list (cadr deps))) #:context (list codes))) '(("Hull" #t) ("Leeds" null)))
    ;; a pinned version is matched by that version alone, and a leaf that is not used is refused
    (check-equal? (car (failure (lambda () (run (query-of "SELECT 1 FROM v" #:deps (list (dep "v" "http://x/ValueSet/cities|2" #f))) #:context (list codes))))) 'not-found)
    (check-equal? (car (failure (lambda () (run (query-of "SELECT 1" #:deps '()) #:context (list codes))))) 'context)
    ;; content that cannot be told fails before any table is made or SQL read
    (check-exn exn:fail:relation?
               (lambda () (run-artifact (query-of "SELEC nonsense" #:deps deps) #:resolve resolve #:context (list (hash-set codes 'expansion (hasheq 'offset 0)) to-county)
                                        #:table (lambda (v) (error "a view was read"))))))

  (test-case "the dialect of this engine is taken before the plain one"
    (define q (artifact 'query "q" (hasheq) '() '() (list (content #f "SELECT 'plain' AS d") (content "sqlite" "SELECT 'sqlite' AS d")
                                                          (content "postgresql" "SELECT 'pg'::text AS d"))))
    (check-equal? (result-rows (run q)) '(("sqlite"))))

  (test-case "the same label for two tables in two Libraries is no clash"
    ;; `p` is the patients inside `active`, and the addresses here
    (define q (query-of "SELECT (SELECT count(*) FROM p) AS addresses, (SELECT count(*) FROM ap) AS actives"
                        #:deps (list (dep "p" "http://x/ViewDefinition/addresses" #f) (dep "ap" "http://x/Library/active" #f))))
    (check-equal? (result-rows (run q)) '((4 2))))

  (test-case "what a run would read"
    (check-equal? (map car (dependencies (query-of "SELECT 1") resolve))
                  '("http://x/Library/active" "http://x/ViewDefinition/patients" "http://x/ViewDefinition/addresses")))

  (test-case "a view's column types as SQL declares them"
    (check-equal? (fhir-sql-type "boolean") "BOOLEAN")
    (check-equal? (fhir-sql-type "http://hl7.org/fhirpath/System.DateTime") #f)
    (check-equal? (fhir-sql-type "http://hl7.org/fhir/StructureDefinition/date") "DATE TEXT")
    (check-equal? (fhir-sql-type "dateTime") "TIMESTAMP TEXT")
    (check-equal? (fhir-sql-type "code") "TEXT")
    (check-equal? (fhir-sql-type "Quantity") #f)
    (check-equal? (fhir-sql-type #f) #f)))
