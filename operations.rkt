#lang racket/base

;;; operations.rkt — the IG's operations as fhir/operation values, defined by the IG's own
;;; OperationDefinitions (generated from the package into model/operations.rkt):
;;;
;;;   ($sql-run view #:_format "csv")                  a ViewDefinition (the subject) over the data
;;;   (apply-operation "$sql-run" #:subjectCanonical url #:resource bundle)
;;;   (~> view ($sql-run #:_format "fhir"))            rows as a Parameters resource
;;;   (view-rows view [resources])                     the rows themselves, as hashes
;;;   ($sql-export #:subject (list view …))            synchronous: the manifest comes back completed
;;;
;;; (features.rkt lists every parameter of the two definitions with what is done with it here.)
;;;
;;; $sql-run per the OperationDefinition:
;;;   subject: exactly one of subjectResource (inline; the subject), subjectCanonical (url[|version])
;;;            or subjectReference ("ViewDefinition/id", "Library/id"), the latter two from what the
;;;            caller holds (`current-held-artifacts`) and `current-data-source`. A ViewDefinition,
;;;            or a Library that is a SQLQuery or a SQLView (library.rkt): its SQL is run over the
;;;            tables its dependencies resolve to (query.rkt), `context` the artifacts supplied
;;;            with the call, `parameters` the values of the parameters it declares. For a
;;;            ViewDefinition `parameters` is refused, as the definition says, and so is a
;;;            `context` entry (a view depends on nothing); for a Library, `resource` is.
;;;   data   : the inline `resource` inputs (Bundles unwrapped), else the data source's resources of
;;;            the view's type; `patient` keeps those patients' resources (and the Patients), `group`
;;;            those of the groups' members — either must resolve —, `_since` those whose
;;;            meta.lastUpdated is after it; `_limit` caps the rows. `source` (an external data
;;;            source) is `not-supported`. Where the subject is a Library, the same narrowing is
;;;            of the resources its views read.
;;;   output : `_format` ndjson (default) | json | csv (`header`, default true) as a Binary; fhir as a
;;;            Parameters (one `row` per row; a query's cell by its column's SQL type, the IG's
;;;            "SQL to FHIR type mapping"); parquet is not supported
;;; $sql-export runs every `subject` now and returns the completed manifest, one `output` per subject
;;; (named by the subject's `name` part, else the view's name) with its result inline as a Binary
;;; (no job store, no polling); `_format=fhir` is refused, as the definition says.

(require racket/contract racket/list racket/string racket/match racket/lazy-require json net/base64
         fhir/operation fhir/data-source
         "library.rkt"
         (only-in "terminology.rkt" terminology? terminology-relation find-terminology exn:fail:relation?)
         (only-in fhir/registry registered-resource)
         (only-in "guide/codes.rkt" code:issue-type code:OutputFormatCodes code:ExportOutputFormatCodes code:ExportStatusCodes)
         (only-in sql-on-fhir/model/operations sql-run-definition sql-export-definition)
         (only-in "view.rkt" eval-view view-columns exn:fail:view?)
         (only-in "definition.rkt" read-view)
         (only-in fhir/serialize/from-json from-json)
         (only-in fhir/result/result ok? ok-value)
         (only-in fhir/primitives/primitives constructor-of calendar-problem)
         (only-in fhir/serialize/lenient node-drops)
         (only-in fhirpath/temporal-ops parse-fp-datetime moment-compare))
;; the query runner brings the database library: loaded when a Library is first run
(lazy-require ["query.rkt" (run-artifact dependencies table-data column column-name column-type result-columns result-rows
                                         exn:fail:query? exn:fail:query-kind fhir-sql-type sql-value-key)])

(provide
 (contract-out
  ;; the IG's two operations as fhir/operation values ($sql-run's subject is the ViewDefinition)
  [$sql-run operation?]
  [$sql-export operation?]
  ;; what the lenient read of the data left out, for a caller that wants to say so: while
  ;; `current-read-log` holds a log (`make-read-log`), every resource a view reads is counted
  ;; (`read-log-count`) and, once it ran, each one whose read left out values the view read is
  ;; answered with them (`read-log-reads`: (cons resource drops), drops a list of
  ;; fhir/serialize/lenient Drops, or 'unreadable)
  [current-read-log (parameter/c (or/c #f read-log?))]
  [make-read-log (-> read-log?)]
  [read-log? (-> any/c boolean?)]
  [read-log-count (-> read-log? exact-nonnegative-integer?)]
  [read-log-reads (-> read-log? (listof (cons/c hash? (or/c list? 'unreadable))))]
  ;; ViewDefinitions and Libraries the caller holds beside the data source's (a file's own
  ;; statements): a dependency and a subject named by canonical are looked for here first
  [current-held-artifacts (parameter/c (listof hash?))]
  ;; query-rows : SQLQuery | SQLView [Parameters] -> (values columns rows)   a Library of SQL run
  ;; over the tables it names (held, registered or in the data source): its column names and its
  ;; rows, each a hash column -> value
  [query-rows (->* (hash?) ((or/c hash? #f)) (values (listof symbol?) (listof hash?)))]
  ;; text-parameters : Library (Listof (cons name text)) -> Parameters | #f   values given as text
  ;; (a command line's, a workspace's), each read in the type its parameter declares; a value that
  ;; is none of its type is an exn:fail:user
  [text-parameters (-> hash? (listof (cons/c string? string?)) (or/c hash? #f))]
  ;; library-parameter-values : Library Parameters|#f -> (hash name value)   the values a Parameters
  ;; resource gives, each held to the type its parameter declares (as `$sql-run` holds them); a
  ;; value of another type, or a name the Library does not declare, is an exn:fail:operation
  [library-parameter-values (-> hash? (or/c hash? #f) hash?)]
  ;; the parameters a Library declares that are not among the names given (each is NULL in the SQL)
  [parameters-not-given (-> hash? (listof string?) (listof (cons/c string? string?)))]
  ;; a ViewDefinition over the data source (or the resources given) -> its rows, each a hash column -> value
  [view-rows (->* (hash?) ((or/c #f (listof hash?))) (listof hash?))]
  ;; the output formats over eval-view's rows (a Row is an ordered (listof (cons column jsexpr)))
  [rows->csv (->* (list? list?) (#:header? boolean?) string?)]
  [rows->ndjson (-> list? string?)]
  [rows->json (-> list? string?)]))

;; ---- the view and its data ----------------------------------------------------------------------
;; typed-view : ViewDefinition jsexpr -> typed node   the view as its definition has it
;; (definition.rkt: the strict parse, required elements but `status`, required bindings, the
;; definition's constraints — what the #lang form checks), else the operation's `invalid` error
(define (typed-view js)
  (match (read-view js)
    [(? list? problems) (operation-error (code:issue-type "invalid") "not a valid ViewDefinition: ~a" (string-join problems "; "))]
    [node node]))

;; of-type : (listof resource) type-name -> (listof resource)   a view reads the resources of its type
(define (of-type resources type)
  (filter (lambda (r) (equal? (hash-ref r 'resourceType #f) type)) resources))
;; typed-resource : resource jsexpr -> typed node | #f   read leniently: an element the tower lacks
;; and a value that does not parse are left out. The node is lazy (fhir/model/node): only what the
;; view reads of it is read. With a read log, the resource is noted with its node, and what was left
;; out is asked of it when the log is read — after the view ran, so it is what the view read and
;; could not (`node-drops #:read-only? #t`), not the whole resource's.
(define (typed-resource js)
  (define r (from-json js #:lenient? #t))
  (define node (and (ok? r) (ok-value r)))
  (define log (current-read-log))
  (when log
    (set-read-log-count! log (add1 (read-log-count log)))
    (set-read-log-entries! log (cons (cons js (or node 'unreadable)) (read-log-entries log))))
  node)
;; A ReadLog is (read-log count entries): how many resources were read, and each with its node
;; (or 'unreadable), newest first.
(struct read-log (count entries) #:mutable)
(define (make-read-log) (read-log 0 '()))
;; read-log-reads : ReadLog -> (listof (cons resource (or/c Drops 'unreadable)))   the resources whose
;; read left something out of what has been read of them
(define (read-log-reads log)
  (for*/list ([e (in-list (reverse (read-log-entries log)))]
              [d (in-value (if (eq? (cdr e) 'unreadable) 'unreadable (node-drops (cdr e) #:read-only? #t)))]
              #:unless (null? d))
    (cons (car e) d)))
(define current-read-log (make-parameter #f))

;; subject-of : Inputs -> ViewDefinition | Library   the subject the inputs name: inline, by
;; canonical, or by reference. A Library must be one of the IG's two (a SQLQuery, a SQLView).
(define (subject-of in)
  (define inline (input in "subjectResource"))
  (define canonical (input in "subjectCanonical"))
  (define reference (input in "subjectReference"))
  (define given (length (filter values (list inline canonical reference))))
  (when (zero? given)
    (operation-error (code:issue-type "required") "a subject is needed: one of subjectResource, subjectCanonical and subjectReference"))
  (unless (= given 1)
    (operation-error (code:issue-type "invalid") "exactly one of subjectResource, subjectCanonical and subjectReference is needed; got ~a" given))
  (define subject
    (cond
      [inline inline]
      [canonical (or (stored-by-canonical canonical)
                     (operation-error (code:issue-type "not-found") "no ViewDefinition or Library with canonical ~a is held or in the data source" canonical))]
      [else
       (define ref (reference-text reference))
       (define m (regexp-match #px"^(?:.*/)?(ViewDefinition|Library)/([^/]+)$" ref))
       (or (and m ((data-source-read (current-data-source)) (cadr m) (caddr m)))
           (operation-error (code:issue-type "not-found") "cannot resolve subjectReference ~a" ref))]))
  (unless (or (equal? (hash-ref subject 'resourceType #f) "ViewDefinition") (sql-library? subject))
    (operation-error (code:issue-type "invalid") "the subject is neither a ViewDefinition nor a SQLQuery or SQLView (a Library of one of those two types)"))
  subject)
;; current-held-artifacts : what the caller holds beside the data source
(define current-held-artifacts (make-parameter '()))
;; held-artifact : url version|#f -> ViewDefinition | Library | #f   of that url (and version, when
;; one is asked): among what the caller holds, else what the process has registered (fhir/registry:
;; a workspace's files, a module's views), else in the data source
(define (held-artifact url version)
  (define (is? r) (and (hash? r) (equal? (hash-ref r 'url #f) url) (or (not version) (equal? (hash-ref r 'version #f) version))))
  (or (findf is? (current-held-artifacts))
      (for/or ([type (in-list '("ViewDefinition" "Library"))])
        (let ([r (registered-resource type url)]) (and (is? r) r)))
      (for/or ([type (in-list '("ViewDefinition" "Library"))])
        (findf is? ((data-source-all (current-data-source)) type)))))
;; held-dependency : (listof resource) -> (url version|#f -> resource | #f)   what a query's
;; dependency names: a view or a SQL view held here, else a ValueSet or a ConceptMap — held,
;; registered, in the data source, in the packages, or the value set a VCL url is
(define ((held-dependency context) url version)
  (or (held-artifact url version)
      (find-terminology url version (append context (current-held-artifacts)))))
;; current-job-relations : #f | (mutable-hash (list type url version) Relation)   the content of each
;; value set and concept map of an export, made once for all its subjects
(define current-job-relations (make-parameter #f))
;; relation-for : (listof resource) -> (ValueSet | ConceptMap -> Relation)   what cannot be told whole
;; is the draft's 422: `processing`
(define ((relation-for context) r)
  (define (make)
    (with-handlers ([exn:fail:relation? (lambda (e) (operation-error (code:issue-type "processing") "~a" (exn-message e)))])
      (terminology-relation r (append context (current-held-artifacts)))))
  (define job (current-job-relations))
  (if job
      (hash-ref! job (list (hash-ref r 'resourceType) (hash-ref r 'url #f) (hash-ref r 'version #f)) make)
      (make)))
;; job-relations! : (listof subject) -> void   every value set and concept map the
;; subjects reach, resolved before the first subject runs (a dependency that fails otherwise is
;; said when its subject runs)
(define (job-relations! subjects)
  (for* ([s (in-list subjects)] #:when (sql-library? s)
         [d (in-list (with-handlers ([exn:fail:query? (lambda (e) '())] [exn:fail:artifact? (lambda (e) '())])
                       (dependencies (library->artifact s) (held-dependency '()))))]
         #:when (terminology? (cdr d)))
    ((relation-for '()) (cdr d))))
;; stored-by-canonical : canonical -> ViewDefinition | Library | #f   (url, or url|version)
(define (stored-by-canonical canonical)
  (define parts (string-split canonical "|"))
  (held-artifact (car parts) (and (pair? (cdr parts)) (cadr parts))))
;; reference-text : Reference | string -> string   "Patient/p1"
(define (reference-text r) (if (hash? r) (hash-ref r 'reference "") r))

;; refused-inputs : (Listof (list name code message))   the inputs the definitions name that are
;; refused when given, not ignored, each with the OperationOutcome code and the reason:
;; `parameters` belong to a SQLQuery or SQLView (the definition: rejected for a ViewDefinition),
;; `source` names data this implementation cannot reach
;; A Refusal is (list input code message): an input that is refused whenever it is given.
(define refused-inputs
  (list (list "source" (code:issue-type "not-supported") "`source` is not supported: the data is the data source's, or the `resource` inputs")))
;; … and those refused for one kind of subject (the definition's error table)
(define refused-of-a-view
  (list (list "parameters" (code:issue-type "invalid") "`parameters` are a SQLQuery's or SQLView's: a ViewDefinition declares none")))
(define refused-of-a-library
  (list (list "resource" (code:issue-type "invalid") "`resource` is for a ViewDefinition: a SQLQuery or SQLView reads the tables of its dependencies")))
;; refuse-unheld! : Inputs [subject] -> void   an operation's inputs, or one `subject`'s; with the
;; subject, also what is refused of its kind
(define (refuse-unheld! in [subject #f])
  (for ([r (in-list (append refused-inputs
                            (cond [(not subject) '()]
                                  [(sql-library? subject) refused-of-a-library]
                                  [else refused-of-a-view])))])
    (when (pair? (hash-ref in (car r) '()))
      (operation-error (cadr r) "~a" (caddr r)))))

;; view-data : Inputs ViewDefinition -> (listof resource)   the resources the view runs over (FHIR
;; JSON, of its type): the inline `resource` inputs, else the data source's; of the `patient`s and of
;; the `group`s' members when given; changed after `_since` when given
(define (view-data in view)
  (define type (hash-ref view 'resource ""))
  (define inline (append-map bundle-resources (hash-ref in "resource" '())))
  (define base (if (pair? inline) (of-type inline type) ((data-source-all (current-data-source)) type)))
  ;; a patient is looked up in the data source; over inline resources the filter is by reference alone
  (define patients (for/list ([p (in-list (hash-ref in "patient" '()))])
                     (if (pair? inline) (reference-text p) (resolved "patient" "Patient" (reference-text p) inline))))
  (define members (append-map (lambda (g) (group-members (resolved "group" "Group" (reference-text g) inline) inline))
                              (hash-ref in "group" '())))
  (define since (input in "_since"))
  (for/list ([r (in-list base)]
             #:when (or (null? (hash-ref in "patient" '())) (of-any? r patients))
             #:when (or (null? (hash-ref in "group" '())) (of-any? r members))
             #:when (or (not since) (changed-after? r since)))
    r))
;; resolved : input-name type reference inline -> reference   the reference, when it names a
;; resource of the type that is there (among the inline resources, else in the data source); the
;; definition: "An unresolvable patient [group] is rejected"
(define (resolved name type ref inline)
  (unless (stored type ref inline)
    (operation-error (code:issue-type "invalid") "the ~a ~a does not resolve: there is no such ~a in the data" name ref type))
  ref)
;; stored : type reference inline -> resource | #f
(define (stored type ref inline)
  (define m (regexp-match (pregexp (string-append "^" type "/([^/]+)$")) ref))
  (and m (or (findf (lambda (r) (and (equal? (hash-ref r 'resourceType #f) type) (equal? (hash-ref r 'id #f) (cadr m)))) inline)
             ((data-source-read (current-data-source)) type (cadr m)))))
;; group-members : reference inline -> (listof reference)   the group's members that are active
(define (group-members ref inline)
  (for*/list ([m (in-list (hash-ref (stored "Group" ref inline) 'member '()))]
              #:unless (eq? (hash-ref m 'inactive #f) #t)
              [e (in-value (hash-ref m 'entity #f))]
              #:when (and (hash? e) (string? (hash-ref e 'reference #f))))
    (hash-ref e 'reference)))
;; of-any? : resource (listof reference) -> boolean   the resource is one of them, or names one as
;; its patient
(define (of-any? r refs)
  (or (and (member (format "~a/~a" (hash-ref r 'resourceType "") (hash-ref r 'id "")) refs) #t)
      (for/or ([ref (in-list (patient-reference-of r))]) (and (member ref refs) #t))))
;; changed-after? : resource instant -> boolean   meta.lastUpdated is after it, as instants (a zone
;; offset is no part of the order); what does not compare as instants is compared as text
(define (changed-after? r since)
  (define updated (hash-ref (hash-ref r 'meta (hasheq)) 'lastUpdated #f))
  (and (string? updated)
       (let ([order (let ([a (parse-fp-datetime updated)] [b (parse-fp-datetime since)]) (and a b (moment-compare a b)))])
         (if (memv order '(-1 0 1)) (= order 1) (string>? updated since)))))

;; view-rows : view [resources] -> (listof row-hash)   resources default to the current data source's
(define (view-rows view [resources #f])
  (define v (typed-view view))
  (define type (hash-ref view 'resource ""))
  (map row->hash
       (eval-view v (filter-map typed-resource
                                (if resources (of-type resources type) ((data-source-all (current-data-source)) type))))))

;; ---- formats ------------------------------------------------------------------------------------
;; A Row is eval-view's ordered (Listof (cons column jsexpr)).
(define (row->hash row) (for/hasheq ([c (in-list row)]) (values (car c) (cdr c))))
(define (rows->json rows) (jsexpr->string (map row->hash rows)))
(define (rows->ndjson rows)
  (string-append (string-join (for/list ([r (in-list rows)]) (jsexpr->string (row->hash r))) "\n")
                 (if (null? rows) "" "\n")))
;; RFC-4180: quote fields containing comma / quote / CR / LF; a quote doubles
(define (csv-field v)
  (define s (cond [(eq? v 'null) ""] [(boolean? v) (if v "true" "false")]
                  [(list? v) (jsexpr->string v)] [else (format "~a" v)]))
  (if (regexp-match? #px"[\",\r\n]" s) (string-append "\"" (string-replace s "\"" "\"\"") "\"") s))
(define (rows->csv cols rows #:header? [header? #t])
  (define lines
    (append (if header? (list (string-join (map symbol->string cols) ",")) '())
            (for/list ([r (in-list rows)])
              (string-join (for/list ([c (in-list cols)]) (csv-field (cond [(assq c r) => cdr] [else 'null]))) ","))))
  (string-append (string-join lines "\r\n") (if (null? lines) "" "\r\n")))
(define (cell->part cell)
  (match-define (cons col v) cell)
  (define name (symbol->string col))
  (cond [(eq? v 'null) #f]
        [(boolean? v) (hasheq 'name name 'valueBoolean v)]
        [(exact-integer? v) (hasheq 'name name 'valueInteger v)]
        [(real? v) (hasheq 'name name 'valueDecimal v)]
        [(list? v) (hasheq 'name name 'valueString (jsexpr->string v))]
        [else (hasheq 'name name 'valueString (format "~a" v))]))
(define (binary content-type body)
  (hasheq 'resourceType "Binary" 'contentType content-type
          'data (bytes->string/utf-8 (base64-encode (string->bytes/utf-8 body) #""))))

;; An Answer is (answer columns rows part): a table to be written —
;;   columns : (listof symbol)   in order
;;   rows    : (listof Row)
;;   part    : (cons column cell) -> Parameters part | #f   a cell as `_format=fhir` writes it
(struct answer (columns rows part))

;; A Format is (list name writer export?): an output format by its `_format` code;
;;   writer  : Answer header? -> resource   the table as the resource answered
;;   export? : whether $sql-export writes it too (an export writes files)
;; formats : (Listof Format)   the formats written. The IG's code system has one more, in
;; `unwritten-formats`: a code in neither is no format.
(define formats
  (list (list (code:OutputFormatCodes "ndjson") (lambda (a header?) (binary "application/x-ndjson" (rows->ndjson (answer-rows a)))) #t)
        (list (code:OutputFormatCodes "json") (lambda (a header?) (binary "application/json" (rows->json (answer-rows a)))) #t)
        (list (code:OutputFormatCodes "csv") (lambda (a header?) (binary "text/csv" (rows->csv (answer-columns a) (answer-rows a) #:header? header?))) #t)
        (list (code:OutputFormatCodes "fhir") (lambda (a header?)
                       (hasheq 'resourceType "Parameters"
                               'parameter (for/list ([r (in-list (answer-rows a))])
                                            (hasheq 'name "row" 'part (filter-map (answer-part a) r)))))
              #f)))
(define default-format (code:OutputFormatCodes "ndjson"))
;; unwritten-formats : (Listof (cons name message))   formats of the IG this implementation does not write
(define unwritten-formats
  (list (cons (code:OutputFormatCodes "parquet") "parquet output is not supported")))

;; view-rows-over : ViewDefinition Inputs -> (values typed-view (listof Row))   the view over the
;; data the inputs select. What the engine refuses of the view itself (a path that is not
;; FHIRPath, unionAll branches of different columns) is an invalid view; a view that fails on the
;; data (a column with several values and no `collection`) is the operation's error — each an
;; OperationOutcome, not a crash
(define (view-rows-over view in)
  (define v (typed-view view))
  (define (engine-message e) (regexp-replace #rx"^eval-view: " (exn-message e) ""))
  (values v
          (with-handlers ([exn:fail:view? (lambda (e) (operation-error (code:issue-type "invalid") "not a valid ViewDefinition: ~a" (engine-message e)))]
                          [(lambda (e) (and (exn:fail? e) (not (exn:fail:operation? e))))
                           (lambda (e) (operation-error (code:issue-type "processing") "~a" (engine-message e)))])
            (eval-view v (filter-map typed-resource (view-data in view))))))

;; ---- a Library as the subject -------------------------------------------------------------------
;; column-types : ViewDefinition -> (hash name type)   the type each column of the view states
;; (a column that holds a list states none here: its cell is the list, as JSON)
(define (column-types view)
  (let walk ([selects (hash-ref view 'select '())] [h (hash)])
    (for/fold ([h h]) ([s (in-list (if (list? selects) selects '()))] #:when (hash? s))
      (define own
        (for/fold ([h h]) ([c (in-list (let ([cs (hash-ref s 'column '())]) (if (list? cs) cs '())))] #:when (hash? c))
          (if (and (hash-ref c 'type #f) (not (eq? (hash-ref c 'collection #f) #t)))
              (hash-set h (hash-ref c 'name "") (hash-ref c 'type))
              h)))
      (walk (hash-ref s 'unionAll '()) (walk (hash-ref s 'select '()) own)))))

;; view-table : ViewDefinition Inputs -> Table   a dependency's rows, as the query runner takes them
(define (view-table view in)
  (define-values (v rows) (view-rows-over view in))
  (define names (view-columns v))
  (define types (column-types view))
  (table-data (for/list ([n (in-list names)]) (column (symbol->string n) (fhir-sql-type (hash-ref types (symbol->string n) #f))))
              (for/list ([row (in-list rows)])
                (for/list ([n (in-list names)]) (let ([c (assq n row)]) (if c (cdr c) 'null))))))

;; parameter-values : Artifact Inputs -> (hash name value)   the values `parameters` gives, each
;; under the `value[x]` of the type its parameter declares (the SQLQuery profile, "Parameter Types")
(define (parameter-values a in)
  (define given (input in "parameters"))
  (define declared (artifact-params a))
  (for/hash ([p (in-list (if (hash? given) (let ([ps (hash-ref given 'parameter '())]) (if (list? ps) ps '())) '()))])
    (define name (hash-ref p 'name #f))
    (define d (findf (lambda (d) (equal? (param-name d) name)) declared))
    (unless d
      (operation-error (code:issue-type "invalid") "`parameters`: the subject declares no parameter `~a`~a" name
                       (if (null? declared) "" (format " (it declares ~a)" (string-join (map param-name declared) ", ")))))
    (define type (param-type d))
    (define key (string->symbol (string-append "value" (string-upcase (substring type 0 1)) (substring type 1))))
    (unless (hash-has-key? p key)
      (operation-error (code:issue-type "invalid") "`parameters`: `~a` is declared ~a: give its value as ~a" name type key))
    (define value (hash-ref p key))
    (define problem (value-problem type value))
    (when problem
      (operation-error (code:issue-type "invalid") "`parameters`: `~a` is declared ~a, and ~s ~a" name type value problem))
    (values name value)))

;; library-parameter-values : Library Parameters|#f -> (hash name value)
(define (library-parameter-values library given)
  (if given (parameter-values (library->artifact library) (hash "parameters" (list given))) (hash)))

;; value-problem : type-name value -> string | #f   why a value is none of its declared FHIR type
;; (the type's own constructor decides: a date's pattern and calendar, an integer's range), #f
;; when it is one or the type has no constructor here
(define (value-problem type value)
  (define make (constructor-of (string->symbol type)))
  (cond
    [(not (and make (or (string? value) (real? value) (boolean? value)))) #f]
    [(ok? (make value)) #f]
    [(and (string? value) (calendar-problem value)) => (lambda (why) (format "is no ~a: ~a" type why))]
    [else (format "is no ~a" type)]))

;; typed-part : Column -> ((cons name cell) -> part | #f)   a query's cell as `_format=fhir` writes
;; it: by the SQL type its column declares (the IG's table), else by the value
(define (typed-part types)
  (lambda (cell)
    (match-define (cons col v) cell)
    (define name (symbol->string col))
    (define key
      (cond [(sql-value-key (hash-ref types col #f)) => values]
            [(boolean? v) 'valueBoolean]
            [(exact-integer? v) (if (<= (- (expt 2 31)) v (sub1 (expt 2 31))) 'valueInteger 'valueInteger64)]
            [(real? v) 'valueDecimal]
            [else 'valueString]))
    (and (not (eq? v 'null))
         (hasheq 'name name key (cond [(eq? key 'valueInteger64) (format "~a" v)]
                                      [(memq key '(valueString valueDate valueDateTime valueInstant valueTime)) (format "~a" v)]
                                      [else v])))))

;; library-answer : Library Inputs limit -> Answer   a SQLQuery or SQLView run (query.rkt), its
;; failures as the operation's outcomes
(define (library-answer library in limit)
  (define a (with-handlers ([exn:fail:artifact? (lambda (e) (operation-error (code:issue-type "invalid") "~a" (exn-message e)))])
              (library->artifact library)))
  (define codes (list (cons 'not-found (code:issue-type "not-found")) (cons 'context (code:issue-type "invalid"))
                      (cons 'invalid (code:issue-type "invalid")) (cons 'parameters (code:issue-type "invalid"))))
  (define context (filter hash? (hash-ref in "context" '())))
  (define r
    (with-handlers ([exn:fail:query? (lambda (e) (operation-error (cdr (assq (exn:fail:query-kind e) codes)) "~a" (exn-message e)))])
      (run-artifact a
                    #:resolve (held-dependency context)
                    #:context context
                    #:relation (relation-for context)
                    #:table (lambda (view) (view-table view in))
                    #:parameters (parameter-values a in)
                    #:limit (and (exact-integer? limit) (>= limit 0) limit))))
  (define cols (for/list ([c (in-list (result-columns r))]) (string->symbol (column-name c))))
  (answer cols
          (for/list ([row (in-list (result-rows r))]) (map cons cols row))
          (typed-part (for/hasheq ([c (in-list (result-columns r))]) (values (string->symbol (column-name c)) (column-type c))))))

;; query-rows : Library [Parameters] -> (values columns rows)
(define (query-rows library [parameters #f])
  (define a (library-answer library (if parameters (hash "parameters" (list parameters)) (hash)) #f))
  (values (answer-columns a) (map row->hash (answer-rows a))))

;; parameters-not-given : Library (Listof name) -> (Listof (cons name type))
;; The parameters the Library declares that are not among the names given, in its order. Such a
;; parameter is NULL in the SQL, which a query may mean (`:since IS NULL OR …`) and a forgotten
;; `--param` does not: whoever runs the query for a person says so.
(define (parameters-not-given library names)
  (for/list ([p (in-list (let ([ps (hash-ref library 'parameter '())]) (if (list? ps) ps '())))]
             #:when (and (hash? p) (string? (hash-ref p 'name #f)) (not (member (hash-ref p 'name) names))))
    (cons (hash-ref p 'name) (hash-ref p 'type "string"))))

;; text-parameters : Library (Listof (cons name text)) -> Parameters | #f
;; A name the Library does not declare is given as a string: running it says what it declares.
(define (text-parameters library given)
  (define declared
    (for/hash ([p (in-list (let ([ps (hash-ref library 'parameter '())]) (if (list? ps) ps '())))] #:when (hash? p))
      (values (hash-ref p 'name #f) (hash-ref p 'type #f))))
  (define (entry name value)
    (define (number what)
      (or (string->number value 10) (raise-user-error (format "~a is ~a, and ~s is no number" name what value))))
    (case (hash-ref declared name #f)
      [("integer") (hasheq 'name name 'valueInteger (number "an integer"))]
      [("decimal") (hasheq 'name name 'valueDecimal (number "a decimal"))]
      [("boolean") (hasheq 'name name 'valueBoolean (cond [(equal? value "true") #t] [(equal? value "false") #f]
                                                        [else (raise-user-error (format "~a is a boolean: true or false, not ~s" name value))]))]
      [("date") (hasheq 'name name 'valueDate value)]
      [("dateTime") (hasheq 'name name 'valueDateTime value)]
      [else (hasheq 'name name 'valueString value)]))
  (and (pair? given)
       (hasheq 'resourceType "Parameters" 'parameter (for/list ([g (in-list given)]) (entry (car g) (cdr g))))))

;; view-answer : ViewDefinition Inputs limit -> Answer
(define (view-answer view in limit)
  (for ([c (in-list (filter hash? (hash-ref in "context" '())))])
    (operation-error (code:issue-type "invalid") "`context`: ~a is no dependency of the subject (a ViewDefinition depends on nothing)"
                     (or (hash-ref c 'url #f) "an artifact with no url")))
  (define-values (v rows-all) (view-rows-over view in))
  (answer (view-columns v)
          (if (and (exact-integer? limit) (>= limit 0)) (take rows-all (min limit (length rows-all))) rows-all)
          cell->part))

;; job-context! : (listof resource) (listof subject) -> void   an export's supplied artifacts held
;; to the definition's rules for the job as a whole: each has a url, no two share one, and each
;; is a dependency some subject reaches (supplied artifacts are read before held ones)
(define (job-context! context subjects)
  (unless (null? context)
    (for ([c (in-list context)])
      (unless (string? (hash-ref c 'url #f))
        (operation-error (code:issue-type "invalid") "`context`: a supplied artifact has no url: nothing can depend on it")))
    (cond [(check-duplicates (map (lambda (c) (hash-ref c 'url)) context))
           => (lambda (u) (operation-error (code:issue-type "invalid") "`context`: two supplied artifacts have the url ~a" u))])
    (define reached
      (parameterize ([current-held-artifacts (append context (current-held-artifacts))])
        (for*/list ([s (in-list subjects)] #:when (sql-library? s)
                    [d (in-list (with-handlers ([exn:fail:query? (lambda (e) '())]
                                                [exn:fail:artifact? (lambda (e) '())])
                                  (dependencies (library->artifact s) (held-dependency '()))))])
          (car (string-split (car d) "|")))))
    (for ([c (in-list context)] #:unless (member (hash-ref c 'url) reached))
      (operation-error (code:issue-type "invalid") "`context`: ~a is no dependency of any subject" (hash-ref c 'url)))))

;; run : ViewDefinition | Library, inputs, format -> resource   one subject, formatted
(define (run subject in fmt #:limit [limit #f] #:header? [header? #t])
  (define a (if (sql-library? subject) (library-answer subject in limit) (view-answer subject in limit)))
  (cond [(assoc fmt formats) => (lambda (f) ((cadr f) a header?))]
        [(assoc fmt unwritten-formats) => (lambda (u) (operation-error (code:issue-type "not-supported") "~a" (cdr u)))]
        [else (operation-error (code:issue-type "invalid") "unknown _format ~a" fmt)]))

;; ---- the operations -----------------------------------------------------------------------------
;; header? : Inputs -> boolean   `header`, true unless given false. A false given in a Parameters
;; resource arrives as the parameter itself (fhir/operation's `parameters->inputs` takes a
;; parameter's first true value), so that form is read here.
(define (header? in)
  (match (input in "header" #t)
    [#f #f]
    [(hash-table ('valueBoolean #f) _ ...) #f]
    [_ #t]))

(define $sql-run
  (make-operation
   sql-run-definition #:subject "subjectResource"
   (lambda (in _)
     (define subject (subject-of in))
     (refuse-unheld! in subject)
     (run subject in (input in "_format" default-format) #:limit (input in "_limit") #:header? (header? in)))))

;; subject-inputs : a `subject` repetition -> Inputs   its parts (name, subjectResource |
;; subjectCanonical | subjectReference); applied as a procedure, a subject may be the view itself, a
;; Reference to one, or a canonical
(define (subject-inputs s)
  (cond [(and (hash? s) (hash-ref s 'part #f)) => (lambda (parts) (parameters->inputs (hasheq 'parameter parts)))]
        [(and (hash? s) (hash-has-key? s 'reference)) (hash "subjectReference" (list s))]
        [(hash? s) (hash "subjectResource" (list s))]
        [else (hash "subjectCanonical" (list s))]))

(define export-counter (box 0))
(define $sql-export
  (make-operation
   sql-export-definition
   (lambda (in _)
     (define fmt (input in "_format" default-format))
     (when (for/or ([f (in-list formats)]) (and (equal? (car f) fmt) (not (caddr f))))
       (operation-error (code:issue-type "invalid") "_format=~a is $sql-run's: an export writes files (csv, ndjson or json)" fmt))
     (refuse-unheld! in)
     (define subjects (map subject-inputs (hash-ref in "subject" '())))
     (define views (map subject-of subjects))
     (for-each refuse-unheld! subjects views)
     ;; `context` is the JOB's: one set of supplied artifacts for every subject's dependencies,
     ;; each of which some subject must reach (operations-common, "Supporting artifacts")
     (define context (filter hash? (hash-ref in "context" '())))
     (job-context! context views)
     (define job (hash-remove in "context"))
     ;; an output is named by its subject's `name`, else the view's own, else a generated one; the
     ;; definition: names are unique across the job
     (define names (for/list ([s (in-list subjects)] [v (in-list views)] [i (in-naturals 1)])
                     (or (input s "name") (hash-ref v 'name #f) (format "view-~a" i))))
     (cond [(check-duplicates names)
            => (lambda (n) (operation-error (code:issue-type "invalid") "two subjects would be the output ~s: give one a `name` of its own" n))])
     (define relations (make-hash))          ; (current-job-relations)
     (parameterize ([current-held-artifacts (append context (current-held-artifacts))] [current-job-relations relations])
       (job-relations! views))
     (define outputs
       (for/list ([v (in-list views)] [s (in-list subjects)] [name (in-list names)])
         (hasheq 'name "output"
                 'part (list (hasheq 'name "name" 'valueString name)
                             (hasheq 'name "location" 'valueUri (format "urn:sql-export:~a" name))
                             ;; a subject's own `parameters` are its own; the rest is the job's
                             (hasheq 'name "result"
                                     'resource (parameterize ([current-held-artifacts (append context (current-held-artifacts))]
                                                              [current-job-relations relations])
                                                 (run v (hash-set job "parameters" (hash-ref s "parameters" '()))
                                                      fmt #:header? (header? in))))))))
     (set-box! export-counter (add1 (unbox export-counter)))
     (define id (format "export-~a" (unbox export-counter)))
     (define (echoed name key) (let ([v (input in name)]) (if v (list (hasheq 'name name key v)) '())))
     (hasheq 'resourceType "Parameters"
             'parameter (append (list (hasheq 'name "exportId" 'valueString id)
                                      (hasheq 'name "status" 'valueCode (code:ExportStatusCodes "completed")))
                                (echoed "clientTrackingId" 'valueString)
                                (echoed "_format" 'valueCode)
                                outputs)))))

(for-each register-operation! (list $sql-run $sql-export))

(module+ test
  (require rackunit (only-in racket/dict keyword-apply/dict)
           (only-in "features.rkt" features-of feature-names feature-state))
  (define pts (list (hasheq 'resourceType "Patient" 'id "p1" 'gender "female" 'meta (hasheq 'lastUpdated "2026-01-02T00:00:00Z"))
                    (hasheq 'resourceType "Patient" 'id "p2" 'gender "male")))
  (define view (hasheq 'resourceType "ViewDefinition" 'name "patients" 'status "active" 'resource "Patient"
                       'url "http://example.org/ViewDefinition/patients"
                       'select (list (hasheq 'column (list (hasheq 'name "id" 'path "getResourceKey()")
                                                           (hasheq 'name "gender" 'path "gender"))))))
  (define (body b) (bytes->string/utf-8 (base64-decode (string->bytes/utf-8 (hash-ref b 'data)))))
  (parameterize ([current-data-source (resources->data-source (cons view pts))])
    ;; the view as the subject; data from the data source
    (check-equal? (body ($sql-run view #:_format "csv")) "id,gender\r\np1,female\r\np2,male\r\n")
    (check-equal? (body ($sql-run view #:_format "csv" #:header "false")) "p1,female\r\np2,male\r\n")
    (check-equal? (body (~> view ($sql-run))) "{\"gender\":\"female\",\"id\":\"p1\"}\n{\"gender\":\"male\",\"id\":\"p2\"}\n")
    ;; codes outside their required value sets are refused, as the #lang form refuses them
    (check-exn #rx"\"live\" is not in the required value set for ViewDefinition.status" (lambda () (view-rows (hash-set view 'status "live"))))
    (check-exn #rx"\"Patiant\" is not in the required value set for ViewDefinition.resource" (lambda () (view-rows (hash-set view 'resource "Patiant"))))
    ;; an element the definition requires and the view lacks is refused, named where it is missing:
    ;; an OperationOutcome from $sql-run, not `string->symbol: contract violation`
    (check-exn (lambda (e) (and (exn:fail:operation? e)
                                (equal? (exn-message e)
                                        "not a valid ViewDefinition: the view has no `resource` (the type of resource the view reads, such as \"Patient\")")))
               (lambda () ($sql-run (hash-remove view 'resource))))
    (define (with-columns . cs) (hash-set view 'select (list (hasheq 'column cs) (hasheq 'select (list (hasheq 'column cs))))))
    (check-exn #rx"select\\[0\\].column\\[1\\] has no `name` [(]the column's name in the table[)]; select\\[1\\].select\\[0\\].column\\[1\\] has no `name`"
               (lambda () (view-rows (with-columns (hasheq 'name "id" 'path "id") (hasheq 'path "gender")))))
    (check-exn #rx"select\\[0\\].column\\[0\\] has no `path`" (lambda () (view-rows (with-columns (hasheq 'name "id")))))
    (check-exn #rx"the view has no `select` [(]the columns of the table[)]" (lambda () (view-rows (hash-remove view 'select))))
    (check-exn #rx"where\\[0\\] has no `path`" (lambda () (view-rows (hash-set view 'where (list (hasheq))))))
    (check-exn #rx"constant\\[0\\] has no `value\\[x\\]`" (lambda () (view-rows (hash-set view 'constant (list (hasheq 'name "c"))))))
    (check-not-exn (lambda () (view-rows (hash-set view 'constant (list (hasheq 'name "c" 'valueString "x"))))))
    ;; the read log: what the lenient read left out of what the view READ of each resource, counted
    ;; over those read. A node is read a field at a time (fhir/model/node), so a view that does not
    ;; take the birth date never meets the one that is no date; a view that takes it does.
    (let ([odd (hasheq 'resourceType "Patient" 'id "p3" 'gender "female" 'birthDate "1990-02-30")]
          [born (hash-set view 'select (list (hasheq 'column (list (hasheq 'name "id" 'path "id") (hasheq 'name "born" 'path "birthDate")))))])
      (let ([log (make-read-log)])
        (check-equal? (length (parameterize ([current-read-log log]) (view-rows view (append pts (list odd))))) 3)
        (check-equal? (read-log-count log) 3)
        (check-equal? (read-log-reads log) '()))
      (let ([log (make-read-log)])
        (check-equal? (map (lambda (r) (hash-ref r 'born)) (parameterize ([current-read-log log]) (view-rows born (append pts (list odd)))))
                      (list 'null 'null 'null))
        (check-equal? (read-log-count log) 3)
        (check-equal? (read-log-reads log) (list (cons odd '(("birthDate" "1990-02-30")))))))
    ;; `status` is required too and is not held: the shared suite's own views leave it out
    (check-equal? (length (view-rows (hash-remove view 'status))) 2)
    ;; by canonical, filtered, limited
    (check-equal? (body (apply-operation "$sql-run" #:subjectCanonical "http://example.org/ViewDefinition/patients"
                                         #:patient "Patient/p2" #:_format "json"))
                  "[{\"gender\":\"male\",\"id\":\"p2\"}]")
    (check-equal? (length (hash-ref ($sql-run view #:_format "fhir" #:_limit "1") 'parameter)) 1)
    (check-equal? (body ($sql-run view #:_since "2026-01-01" #:_format "csv" #:header "false")) "p1,female\r\n")
    ;; inline data overrides the data source
    (check-equal? (view-rows view (list (cadr pts))) (list (hasheq 'id "p2" 'gender "male")))
    (check-exn #rx"exactly one of" (lambda () ($sql-run view #:subjectCanonical "x")))
    (check-exn #rx"not a valid ViewDefinition" (lambda () ($sql-run (hash-set view 'select "oops"))))
    (check-exn #rx"parquet output is not supported" (lambda () ($sql-run view #:_format "parquet")))
    ;; $sql-export: completed at once, one output per subject
    (define manifest ($sql-export #:subject (list view) #:_format "csv"))
    (define (parameter m name) (for/first ([p (in-list (hash-ref m 'parameter))] #:when (equal? (hash-ref p 'name) name)) p))
    (define (part p name) (for/first ([x (in-list (hash-ref p 'part))] #:when (equal? (hash-ref x 'name) name)) x))
    (check-equal? (hash-ref (parameter manifest "status") 'valueCode) "completed")
    (check-equal? (hash-ref (parameter manifest "_format") 'valueCode) "csv")       ; echoed, as the definition has it
    (check-equal? (hash-ref (part (parameter manifest "output") "name") 'valueString) "patients")
    (check-equal? (body (hash-ref (part (parameter manifest "output") "result") 'resource)) "id,gender\r\np1,female\r\np2,male\r\n")
    ;; `header` is the export's too (it was $sql-run's alone); a subject's `name` part names its output
    (define named ($sql-export #f (hasheq 'resourceType "Parameters"
                                          'parameter (list (hasheq 'name "subject"
                                                                   'part (list (hasheq 'name "name" 'valueString "people")
                                                                               (hasheq 'name "subjectResource" 'resource view)))
                                                           (hasheq 'name "_format" 'valueCode "csv")
                                                           (hasheq 'name "header" 'valueBoolean #f)))))
    (check-equal? (hash-ref (part (parameter named "output") "name") 'valueString) "people")
    (check-equal? (body (hash-ref (part (parameter named "output") "result") 'resource)) "p1,female\r\np2,male\r\n")
    ;; `header: false` in a Parameters resource (a POST's body) is false for $sql-run too
    (check-equal? (body ($sql-run view (hasheq 'resourceType "Parameters"
                                               'parameter (list (hasheq 'name "_format" 'valueCode "csv") (hasheq 'name "header" 'valueBoolean #f)))))
                  "p1,female\r\np2,male\r\n")
    ;; the definition: output names are unique across the job; `_format=fhir` is rejected (it became
    ;; NDJSON without a word); an export needs a subject
    (check-exn #rx"two subjects would be the output \"patients\"" (lambda () ($sql-export #:subject (list view view))))
    (check-exn (lambda (e) (and (exn:fail:operation? e) (regexp-match? #rx"_format=fhir is [$]sql-run's" (exn-message e))))
               (lambda () ($sql-export #:subject (list view) #:_format "fhir")))
    (check-exn #rx"needs input 'subject'" (lambda () ($sql-export)))
    (check-equal? (length (filter (lambda (p) (equal? (hash-ref p 'name) "output"))
                                  (hash-ref ($sql-export #:subject (list view (hash-set view 'name "again"))) 'parameter)))
                  2))
  ;; ---- the tables above are the rows features.rkt lists ---------------------------------------------
  (define (rows-in area state)
    (sort (for*/list ([f (in-list (features-of area))] #:when (eq? (feature-state f) state) [n (in-list (feature-names f))]) n) string<?))
  (define (format-rows area state) (for*/list ([n (in-list (rows-in area state))] [m (in-value (regexp-match #rx"^_format=(.*)$" n))] #:when m) (cadr m)))
  (check-equal? (format-rows 'sql-run 'yes) (sort (map car formats) string<?))
  (check-equal? (format-rows 'sql-export 'yes) (sort (for/list ([f (in-list formats)] #:when (caddr f)) (car f)) string<?))
  (check-equal? (format-rows 'sql-run 'refused) (map car unwritten-formats))
  (check-equal? (format-rows 'sql-export 'refused)
                (sort (append (map car unwritten-formats) (for/list ([f (in-list formats)] #:unless (caddr f)) (car f))) string<?))
  (define (not-a-format names) (filter (lambda (n) (not (regexp-match? #rx"^_format=" n))) names))
  (check-equal? (not-a-format (rows-in 'sql-run 'refused)) (sort (map car refused-inputs) string<?))
  (check-equal? (not-a-format (rows-in 'sql-export 'refused))
                (sort (map car refused-inputs) string<?))
  ;; ---- what the definitions of the operations say, held -------------------------------------------
  (define (code-of thunk) (with-handlers ([exn:fail:operation? (lambda (e) (hash-ref (car (hash-ref (exn:fail:operation-outcome e) 'issue)) 'code))]) (thunk) 'ran))
  (define obs (for/list ([id (in-list '("o1" "o2" "o3"))] [patient (in-list '("p1" "p2" "p3"))])
                (hasheq 'resourceType "Observation" 'id id 'status "final" 'subject (hasheq 'reference (string-append "Patient/" patient)))))
  (define obs-view (hasheq 'resourceType "ViewDefinition" 'status "active" 'resource "Observation"
                           'select (list (hasheq 'column (list (hasheq 'name "id" 'path "id"))))))
  (define group (hasheq 'resourceType "Group" 'id "g" 'member (list (hasheq 'entity (hasheq 'reference "Patient/p1"))
                                                                    (hasheq 'entity (hasheq 'reference "Patient/p2") 'inactive #t)
                                                                    (hasheq 'entity (hasheq 'reference "Patient/p3")))))
  (parameterize ([current-data-source (resources->data-source (append pts obs (list group)))])
    (define (ids . inputs) (map (lambda (r) (hash-ref r 'id)) (string->jsexpr (body (keyword-apply/dict $sql-run (apply hasheq inputs) (list obs-view))))))
    ;; `group`: the resources of the group's active members (it was ignored: every patient's came back)
    (check-equal? (ids '#:_format "json" '#:group "Group/g") '("o1" "o3"))
    (check-equal? (ids '#:_format "json" '#:group "Group/g" '#:patient "Patient/p1") '("o1"))
    ;; a patient or a group that does not resolve is rejected (an unknown patient filtered to nothing)
    (check-exn #rx"the patient Patient/nobody does not resolve" (lambda () ($sql-run obs-view #:patient "Patient/nobody")))
    (check-exn #rx"the group Group/none does not resolve" (lambda () ($sql-run obs-view #:group "Group/none")))
    (check-equal? (code-of (lambda () ($sql-run obs-view #:patient "Patient/nobody"))) "invalid")
    ;; over inline resources a patient filters by reference: the Patient need not be among them
    (check-equal? (length (hash-ref ($sql-run obs-view #:resource (list (car obs) (cadr obs)) #:patient "Patient/p2" #:_format "fhir") 'parameter)) 1)
    ;; `parameters` are a Library's, rejected for a ViewDefinition; `source` and a Library subject
    ;; are said to be unsupported (they were ignored, and a Library read as a broken view)
    (check-equal? (code-of (lambda () ($sql-run obs-view #:parameters (hasheq 'resourceType "Parameters")))) "invalid")
    (check-equal? (code-of (lambda () ($sql-run obs-view #:source "s3://bucket"))) "not-supported")
    (check-equal? (code-of (lambda () ($sql-run (hasheq 'resourceType "Library" 'status "active")))) "invalid")
    (check-equal? (code-of (lambda () ($sql-export #:subject (list obs-view) #:source "s3://bucket"))) "not-supported")
    ;; `_since` orders instants, whatever their zone offsets: 23:30 at -05:00 is after midnight UTC
    ;; of the next day (as text it sorted before it)
    (define (updated id at) (hasheq 'resourceType "Observation" 'id id 'status "final" 'meta (hasheq 'lastUpdated at)))
    (define (since at . rs) (map (lambda (r) (hash-ref r 'id)) (view-data (hash "resource" rs "_since" (list at)) obs-view)))
    (check-equal? (since "2026-01-02T00:00:00Z" (updated "late" "2026-01-01T23:30:00-05:00") (updated "early" "2026-01-02T05:00:00+10:00")
                         (updated "same" "2026-01-02T00:00:00Z") (hasheq 'resourceType "Observation" 'id "undated"))
                  '("late"))
    ;; a view the engine refuses is an invalid view whatever the data: a path that is not FHIRPath
    ;; (over no data it printed an empty table), unionAll branches that differ, a column name twice
    (define (columns . cs) (hash-set obs-view 'select (list (hasheq 'column cs))))
    (define (refusal v) (with-handlers ([exn:fail:operation? exn-message]) ($sql-run v #:resource (list (hasheq 'resourceType "Patient" 'id "x")))))
    (check-equal? (refusal (columns (hasheq 'name "id" 'path "id.")))
                  "not a valid ViewDefinition: the path \"id.\" is not FHIRPath: the expression ends after `.`")
    (check-equal? (code-of (lambda () ($sql-run (columns (hasheq 'name "id" 'path "id."))))) "invalid")
    (check-equal? (refusal (columns (hasheq 'name "id" 'path "id") (hasheq 'name "id" 'path "status")))
                  "not a valid ViewDefinition: the column name `id` is used twice: the columns of a table are named apart")
    (check-equal? (refusal (hash-set obs-view 'select (list (hasheq 'unionAll (list (hasheq 'column (list (hasheq 'name "a" 'path "id")))
                                                                                    (hasheq 'column (list (hasheq 'name "b" 'path "id"))))))))
                  "not a valid ViewDefinition: unionAll branches disagree on columns: ((a) (b))")
    ;; the definition's own constraints are held (definition.rkt)
    (check-regexp-match #rx"select\\[0\\].column\\[0\\].name \"first-name\" is not a name a database takes"
                        (refusal (columns (hasheq 'name "first-name" 'path "id"))))
    ;; a view reads the resources of its type: the others are not read at all, nor counted
    (let ([log (make-read-log)])
      (check-equal? (length (parameterize ([current-read-log log]) (view-rows obs-view (append pts obs)))) 3)
      (check-equal? (read-log-count log) 3))))

(module+ test
  ;; ---- a Library as the subject: the IG's SQLQuery and SQLView, run ---------------------------------
  (require (only-in "annotations.rkt" annotated-sql->artifact))
  (let ()
    (define people
      (list (hasheq 'resourceType "Patient" 'id "p1" 'active #t 'birthDate "1980" 'name (list (hasheq 'family "Ng")))
            (hasheq 'resourceType "Patient" 'id "p2" 'active #f 'birthDate "1990-02-01" 'name (list (hasheq 'family "Oduya")))
            (hasheq 'resourceType "Patient" 'id "p3" 'active #t 'name (list (hasheq 'family "Silva"))
                    'address (list (hasheq 'city "Leeds") (hasheq 'city "York")))
            (hasheq 'resourceType "Patient" 'id "p1b" 'active #t 'address (list (hasheq 'city "Leeds")))))
    (define patient-view
      (hasheq 'resourceType "ViewDefinition" 'name "patient_view" 'status "active" 'resource "Patient"
              'url "https://example.org/ViewDefinition/patient_view"
              'select (list (hasheq 'column (list (hasheq 'name "id" 'path "getResourceKey()")
                                                  (hasheq 'name "name" 'path "name.family.first()" 'type "string")
                                                  (hasheq 'name "active" 'path "active" 'type "boolean")
                                                  (hasheq 'name "birth_date" 'path "birthDate" 'type "date"))))))
    (define address-view
      (hasheq 'resourceType "ViewDefinition" 'name "patient_address_view" 'status "active" 'resource "Patient"
              'url "https://example.org/ViewDefinition/patient_address_view"
              'select (list (hasheq 'column (list (hasheq 'name "patient_id" 'path "getResourceKey()"))
                                    'select (list (hasheq 'forEach "address"
                                                          'column (list (hasheq 'name "city" 'path "city"))))))))
    ;; the IG's own SQLView and the SQLQuery over it, as its package publishes them (their SQL here)
    (define active-view
      (artifact->library
       (artifact 'view "ActivePatientsView" (hasheq 'url "http://hl7.org/fhir/uv/sql-on-fhir/Library/ActivePatientsView" 'id "ActivePatientsView") '()
                 (list (dep "patient_view" "https://example.org/ViewDefinition/patient_view" #f))
                 (list (content #f "SELECT patient_view.id AS patient_id, patient_view.name AS patient_name, patient_view.birth_date FROM patient_view WHERE patient_view.active = true")))))
    (define addresses-query
      (artifact->library
       (artifact 'query "ActivePatientAddressesQuery" (hasheq 'url "http://example.org/Library/addresses" 'id "addresses")
                 (list (param "city" "string" #f))
                 (list (dep "active_patients" "http://hl7.org/fhir/uv/sql-on-fhir/Library/ActivePatientsView" #f)
                       (dep "patient_address_view" "https://example.org/ViewDefinition/patient_address_view" #f))
                 (list (content #f (string-append "SELECT active_patients.patient_id, active_patients.patient_name, active_patients.birth_date, patient_address_view.city\n"
                                                  "FROM active_patients JOIN patient_address_view ON active_patients.patient_id = patient_address_view.patient_id\n"
                                                  "WHERE patient_address_view.city = :city ORDER BY 1"))))))
    (define (city v) (hasheq 'resourceType "Parameters" 'parameter (list (hasheq 'name "city" 'valueString v))))
    (define (code-of thunk)
      (with-handlers ([exn:fail:operation? (lambda (e) (hash-ref (car (hash-ref (exn:fail:operation-outcome e) 'issue)) 'code))]) (thunk) 'ran))
    (define (message-of thunk)
      (with-handlers ([exn:fail:operation? (lambda (e) (hash-ref (car (hash-ref (exn:fail:operation-outcome e) 'issue)) 'diagnostics ""))]) (thunk) "ran"))
    (parameterize ([current-data-source (resources->data-source (append people (list patient-view address-view active-view addresses-query)))])
      (test-case "a SQLQuery over a ViewDefinition and a SQLView, its parameter bound"
        (check-equal? (body ($sql-run addresses-query #:_format "csv" #:parameters (city "Leeds")))
                      "patient_id,patient_name,birth_date,city\r\np1b,,,Leeds\r\np3,Silva,,Leeds\r\n")
        ;; by canonical and by reference, as a view is named
        (check-equal? (body (apply-operation "$sql-run" #:subjectCanonical "http://example.org/Library/addresses" #:_format "json" #:parameters (city "York")))
                      "[{\"birth_date\":null,\"city\":\"York\",\"patient_id\":\"p3\",\"patient_name\":\"Silva\"}]")
        (check-equal? (body (apply-operation "$sql-run" #:subjectReference (hasheq 'reference "Library/addresses") #:_format "csv" #:header #f
                                             #:parameters (city "York")))
                      "p3,Silva,,York\r\n")
        ;; a SQLView is a subject too
        (check-equal? (body ($sql-run active-view #:_format "csv" #:_limit 1)) "patient_id,patient_name,birth_date\r\np1,Ng,1980\r\n"))
      (test-case "_format=fhir: a cell by the SQL type its column was declared with"
        (define rows (hash-ref ($sql-run (artifact->library
                                          (artifact 'query "q" (hasheq) '() (list (dep "p" "https://example.org/ViewDefinition/patient_view" #f))
                                                    (list (content #f "SELECT id, active, birth_date, name, 1.5 AS x, 2 AS n FROM p WHERE id = 'p1'"))))
                                         #:_format "fhir")
                               'parameter))
        (check-equal? (hash-ref (car rows) 'part)
                      (list (hasheq 'name "id" 'valueString "p1") (hasheq 'name "active" 'valueBoolean #t)
                            (hasheq 'name "birth_date" 'valueDate "1980") (hasheq 'name "name" 'valueString "Ng")
                            (hasheq 'name "x" 'valueDecimal 1.5) (hasheq 'name "n" 'valueInteger 2))))
      (test-case "the filters narrow the resources the query's views read"
        (check-equal? (body ($sql-run active-view #:_format "csv" #:header #f #:patient (list (hasheq 'reference "Patient/p3")))) "p3,Silva,\r\n"))
      (test-case "what the definition's error table says"
        (check-equal? (code-of (lambda () (apply-operation "$sql-run"))) "required")
        (check-equal? (code-of (lambda () ($sql-run addresses-query #:parameters (city "Leeds") #:resource (list (car people))))) "invalid")
        ;; a parameter the subject does not declare; a value of another type than declared
        (check-regexp-match #rx"declares no parameter `town`"
                            (message-of (lambda () ($sql-run addresses-query #:parameters (hasheq 'resourceType "Parameters" 'parameter (list (hasheq 'name "town" 'valueString "x")))))))
        (check-regexp-match #rx"`city` is declared string: give its value as valueString"
                            (message-of (lambda () ($sql-run addresses-query #:parameters (hasheq 'resourceType "Parameters" 'parameter (list (hasheq 'name "city" 'valueInteger 3)))))))
        ;; a value its declared type refuses: the type's own constructor decides, the calendar says why
        (let ([born (artifact->library
                     (artifact 'query "q" (hasheq) (list (param "born" "date" #f))
                               (list (dep "p" "https://example.org/ViewDefinition/patient_view" #f))
                               (list (content #f "SELECT id FROM p WHERE birth_date < :born"))))]
              [given (lambda (v) (hasheq 'resourceType "Parameters" 'parameter (list (hasheq 'name "born" 'valueDate v))))])
          (check-regexp-match #rx"`born` is declared date, and \"soon\" is no date$"
                              (message-of (lambda () ($sql-run born #:parameters (given "soon")))))
          (check-regexp-match #rx"is no date: February 1990 has 28 days"
                              (message-of (lambda () ($sql-run born #:parameters (given "1990-02-30")))))
          (check-equal? (code-of (lambda () ($sql-run born #:parameters (given "soon")))) "invalid")
          (check-equal? (body ($sql-run born #:_format "csv" #:header #f #:parameters (given "1981"))) "p1\r\n"))
        ;; a dependency nothing resolves; SQL the database refuses
        (check-equal? (code-of (lambda () ($sql-run (artifact->library (artifact 'query "q" (hasheq) '() (list (dep "t" "http://nowhere/ViewDefinition/x" #f))
                                                                                 (list (content #f "SELECT * FROM t")))))))
                      "not-found")
        (check-regexp-match #rx"no such column: nope"
                            (message-of (lambda () ($sql-run (artifact->library (artifact 'query "q" (hasheq) '() (list (dep "p" "https://example.org/ViewDefinition/patient_view" #f))
                                                                                          (list (content #f "SELECT nope FROM p"))))))))
        ;; a ViewDefinition depends on nothing: a supplied artifact is no dependency of it
        (check-equal? (code-of (lambda () ($sql-run patient-view #:context (list address-view)))) "invalid"))
      (test-case "context: supplied artifacts are read before held ones, and must be used"
        (define mine (hash-set* patient-view 'where (list (hasheq 'path "active = false"))))
        (define q (artifact->library (artifact 'query "q" (hasheq) '() (list (dep "p" "https://example.org/ViewDefinition/patient_view" #f))
                                               (list (content #f "SELECT id FROM p")))))
        (check-equal? (body ($sql-run q #:_format "csv" #:header #f #:context (list mine))) "p2\r\n")
        (check-equal? (code-of (lambda () ($sql-run q #:context (list address-view)))) "invalid"))
      (test-case "an export of a view and a query, each parameter its subject's own; context is the job's"
        (define out
          ($sql-export #:_format "csv"
                       #:subject (list (hasheq 'name "subject" 'part (list (hasheq 'name "subjectResource" 'resource addresses-query)
                                                                           (hasheq 'name "parameters" 'resource (city "York"))))
                                       (hasheq 'name "subject" 'part (list (hasheq 'name "subjectResource" 'resource patient-view))))))
        (define outputs (filter (lambda (p) (equal? (hash-ref p 'name) "output")) (hash-ref out 'parameter)))
        (define (result-of o) (body (hash-ref (findf (lambda (p) (equal? (hash-ref p 'name) "result")) (hash-ref o 'part)) 'resource)))
        (check-equal? (map (lambda (o) (hash-ref (car (hash-ref o 'part)) 'valueString)) outputs) '("ActivePatientAddressesQuery" "patient_view"))
        (check-equal? (result-of (car outputs)) "patient_id,patient_name,birth_date,city\r\np3,Silva,,York\r\n")
        (check-regexp-match #rx"^id,name,active,birth_date\r\np1,Ng,true,1980" (result-of (cadr outputs)))
        (check-equal? (code-of (lambda () ($sql-export #:subject (list patient-view) #:context (list address-view)))) "invalid")))
    ;; the guide's DRAFT (3.1.0-draft, "Terminology in SQL"): its two worked queries, over the
    ;; conditions, the value set and the concept map its page shows, and the rows it says they give
    (test-case "a value set and a concept map as tables: the draft's worked examples"
      (define sct "http://snomed.info/sct")
      (define icd "http://hl7.org/fhir/sid/icd-10")
      (define (condition n system code)
        (hasheq 'resourceType "Condition" 'id (format "c~a" n) 'subject (hasheq 'reference (format "Patient/p~a" n))
                'code (hasheq 'coding (list (hasheq 'system system 'code code)))))
      (define data (list (condition 1 sct "22298006") (condition 2 icd "I21") (condition 3 sct "73211009") (condition 4 sct "102499006")))
      (define conditions
        (hasheq 'resourceType "ViewDefinition" 'name "conditions" 'status "active" 'resource "Condition" 'url "https://example.org/ViewDefinition/conditions"
                'select (list (hasheq 'column (list (hasheq 'name "patient_id" 'path "subject.getReferenceKey(Patient)")) )
                              (hasheq 'forEach "code.coding"
                                      'column (list (hasheq 'name "system" 'path "system") (hasheq 'name "code" 'path "code"))))))
      (define disease
        (hasheq 'resourceType "ValueSet" 'url "http://example.org/ValueSet/cardiovascular-disease" 'version "2026" 'status "active"
                'expansion (hasheq 'timestamp "2026-09-16T00:00:00Z" 'total 3
                                   'contains (list (hasheq 'abstract #t 'display "Ischaemic heart disease"
                                                           'contains (list (hasheq 'system sct 'code "22298006") (hasheq 'system icd 'version "2019" 'code "I21")))))))
      (define to-icd
        (hasheq 'resourceType "ConceptMap" 'url "http://example.org/ConceptMap/sct-to-icd10" 'version "2026" 'status "active"
                'group (list (hasheq 'source sct 'target (string-append icd "|2019")
                                     'element (list (hasheq 'code "22298006" 'target (list (hasheq 'code "I21" 'relationship "equivalent")))
                                                    (hasheq 'code "73211009" 'target (list (hasheq 'code "E14" 'relationship "source-is-broader-than-target")))
                                                    (hasheq 'code "102499006" 'noMap #t))))))
      (define (query name sql . deps)
        (artifact->library (artifact 'query name (hasheq) '() (cons (dep "conditions" "https://example.org/ViewDefinition/conditions" #f) deps) (list (content #f sql)))))
      (define patients-with
        (query "patients_with" "SELECT patient_id, code FROM conditions WHERE EXISTS (SELECT 1 FROM cvd_codes WHERE cvd_codes.system = conditions.system AND cvd_codes.code = conditions.code) ORDER BY 1"
               (dep "cvd_codes" "http://example.org/ValueSet/cardiovascular-disease|2026" #f)))
      (define translated
        (query "translated" "SELECT conditions.patient_id, conditions.code, m.target_code, m.relationship FROM conditions LEFT JOIN m ON m.source_system = conditions.system AND m.source_code = conditions.code AND (m.relationship IS NULL OR m.relationship <> 'not-related-to') ORDER BY 1"
               (dep "m" "http://example.org/ConceptMap/sct-to-icd10|2026" #f)))
      (define (body b) (bytes->string/utf-8 (base64-decode (string->bytes/utf-8 (hash-ref b 'data)))))
      (define (code-of thunk) (with-handlers ([exn:fail:operation? (lambda (e) (hash-ref (car (hash-ref (exn:fail:operation-outcome e) 'issue)) 'code))]) (thunk) 'ran))
      (define members "p1,22298006\r\np2,I21\r\n")
      (define mapped "p1,22298006,I21,equivalent\r\np2,I21,,\r\np3,73211009,E14,source-is-broader-than-target\r\np4,102499006,,\r\n")
      (parameterize ([current-data-source (resources->data-source (append data (list conditions)))])
        (check-equal? (body ($sql-run patients-with #:_format "csv" #:header #f #:context (list disease))) members)
        (check-equal? (body ($sql-run translated #:_format "csv" #:header #f #:context (list to-icd))) mapped)
        ;; not here: not-found (the draft's 404); here and not to be told whole: processing (its 422)
        (check-equal? (code-of (lambda () ($sql-run patients-with))) "not-found")
        (check-equal? (code-of (lambda () ($sql-run patients-with #:context (list (hash-set disease 'expansion (hasheq 'total 9 'contains '())))))) "processing")
        (check-equal? (code-of (lambda () ($sql-run patients-with #:context (list disease to-icd)))) "invalid")
        ;; an export: one content for the job, and one that fails is the job's failure
        (define out ($sql-export #:_format "csv" #:header #f #:subject (list patients-with translated) #:context (list disease to-icd)))
        (check-equal? (for/list ([o (in-list (hash-ref out 'parameter))] #:when (equal? (hash-ref o 'name) "output"))
                        (body (hash-ref (findf (lambda (p) (equal? (hash-ref p 'name) "result")) (hash-ref o 'part)) 'resource)))
                      (list members mapped))
        (check-equal? (code-of (lambda () ($sql-export #:subject (list translated patients-with) #:context (list to-icd (hash-remove disease 'expansion))))) "processing"))
      ;; held beside the conditions, they are found in the data source
      (parameterize ([current-data-source (resources->data-source (append data (list conditions disease)))])
        (check-equal? (body ($sql-run patients-with #:_format "csv" #:header #f)) members)))
    ;; a `.sql` file as the IG annotates one, built and run with what the caller holds
    (test-case "an annotated SQL file, run over held views"
      (define-values (a notes)
        (annotated-sql->artifact
         "-- @param: wanted string\n-- @relatedDependency: https://example.org/ViewDefinition/patient_view as p\nSELECT count(*) AS n FROM p WHERE name = :wanted"
         "count_named.sql"))
      (check-equal? notes '())
      (parameterize ([current-data-source (resources->data-source people)]
                     [current-held-artifacts (list patient-view)])
        (check-equal? (body ($sql-run (artifact->library a) #:_format "csv" #:header #f
                                      #:parameters (hasheq 'resourceType "Parameters" 'parameter (list (hasheq 'name "wanted" 'valueString "Ng")))))
                      "1\r\n")))))
