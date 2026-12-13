#lang racket/base

;;; library.rkt — the IG's two Libraries of SQL, as data: a SQLQuery (a query over tables, with
;;; parameters) and a SQLView (a query other queries select from, with none). A Library is read
;;; into an Artifact and an Artifact is written as the Library; the two are inverse for every
;;; Library an Artifact can hold, and one it cannot hold is refused by the element in the way.
;;;
;;; What the IG's package states is named through the generated modules (guide/): the profile a
;;; Library claims and the values that profile fixes (its `type`, a dependency's `depends-on`),
;;; the `sql-text` extension, the content types with their dialects, the status a builder
;;; defaults to. What its pages say in prose is written here (StructureDefinition-SQLQuery,
;;; "Resource Content" and "Tooling"; StructureDefinition-SQLView):
;;;   - a dependency is a `relatedArtifact` of type depends-on: `label` the table's name in the
;;;     SQL, `resource` the canonical of a ViewDefinition or a SQLView;
;;;   - a parameter is a `parameter` of use `in`, written `:name` in the SQL; a view has none;
;;;   - the SQL is a `content` of type application/sql (with `;dialect=<d>` for a variant):
;;;     `data` its text in base64, the `sql-text` extension the same text to read.
;;;
;;; Pure: FHIR JSON in, FHIR JSON out; nothing is loaded and nothing runs.

(require racket/contract racket/list racket/string net/base64
         fhir/kernel/code-set
         (only-in fhir/kernel/extension-definition extension-json extension-value extension-definition-url)
         (only-in "guide/extensions.rkt" ext:sql-text)
         (only-in "guide/profiles.rkt" profile:SQLQuery profile:SQLView fixed:SQLQuery fixed:SQLView)
         (only-in "guide/codes.rkt" codes:AllSQLContentTypeCodes code:AllSQLContentTypeCodes
                  code:publication-status code:operation-parameter-use))

;; ---- data definitions ----------------------------------------------------------------------------
;; An Artifact is (artifact kind name elements params deps contents):
;;   kind     : 'query | 'view                 a SQLQuery | a SQLView
;;   name     : string | #f                    Library.name
;;   elements : (hash symbol jsexpr)           the Library's other elements as they stand (url,
;;                                             version, title, …); `status` and `meta` only when
;;                                             they are not the defaults; a value 'null says the
;;                                             Library has no such element where a default exists
;;   params   : (listof Param)                 a view has none
;;   deps     : (listof Dep)
;;   contents : (listof Content)               the default variant and the dialects', as written
;; A Param is (param name type doc): type a FHIR type's name, doc a string | #f.
;; A Dep is (dep label canonical doc): the table's name in the SQL; a ViewDefinition's or
;;   SQLView's canonical; what it is in words (relatedArtifact.display), a string | #f.
;; A Content is (content dialect sql): dialect #f (the default variant) | a dialect's name.
(struct artifact (kind name elements params deps contents) #:transparent)
(struct param (name type doc) #:transparent)
(struct dep (label canonical doc) #:transparent)
(struct content (dialect sql) #:transparent)

;; what cannot be read as an Artifact: the element in the way, said
(struct exn:fail:artifact exn:fail () #:transparent)
(define (refuse fmt . args) (raise (exn:fail:artifact (apply format fmt args) (current-continuation-marks))))

(provide (struct-out artifact) (struct-out param) (struct-out dep) (struct-out content)
         (struct-out exn:fail:artifact)
         (contract-out
          ;; sql-library? : jsexpr -> boolean   a Library whose type is one of the two the IG fixes
          [sql-library? (-> any/c boolean?)]
          ;; library-kind : jsexpr -> 'query | 'view | #f
          [library-kind (-> any/c (or/c 'query 'view #f))]
          ;; library->artifact : Library -> Artifact   (exn:fail:artifact for one it cannot hold)
          [library->artifact (-> hash? artifact?)]
          ;; artifact->library : Artifact -> Library
          [artifact->library (-> artifact? hash?)]
          ;; content-type : dialect|#f -> string     application/sql[;dialect=<d>]
          [content-type (-> (or/c string? #f) string?)]
          ;; dialect-of : content type -> dialect | #f | 'not-sql
          [dialect-of (-> any/c (or/c string? #f 'not-sql))]
          ;; known-dialects : (listof string)   the dialects the IG's code system names
          [known-dialects (listof string?)]
          ;; parameter-types : (listof string)   the types the IG says how to pass a value of
          [parameter-types (listof string?)]
          ;; default-elements : kind -> (hash symbol jsexpr)   what a built Library holds unless told otherwise
          [default-elements (-> (or/c 'query 'view) hash?)]
          ;; sql-name? : any -> boolean   a table's name in SQL, as the profiles' constraint has it
          [sql-name? (-> any/c boolean?)]
          ;; run-subject : (listof resource) [name] -> resource | #f   which of the resources a
          ;; file states is the one to run: the one of that name; with no name its first SQL
          ;; query, else its first SQL view, else its first resource (a view)
          [run-subject (->* ((listof hash?)) ((or/c string? #f)) (or/c hash? #f))]))

;; ---- what the generated profiles fix ---------------------------------------------------------------
(define (fixed-of kind) (if (eq? kind 'query) fixed:SQLQuery fixed:SQLView))
(define (profile-of kind) (if (eq? kind 'query) profile:SQLQuery profile:SQLView))
;; type-of : kind -> CodeableConcept   Library.type, as the kind's profile gives it
(define (type-of kind) (hash-ref (fixed-of kind) "Library.type"))
(define (dependency-type kind) (hash-ref (fixed-of kind) "Library.relatedArtifact.type"))

;; same-coding? : CodeableConcept CodeableConcept -> boolean   does the first hold the second's coding
(define (holds-coding? concept pattern)
  (define wanted (car (hash-ref pattern 'coding)))
  (and (hash? concept)
       (for/or ([c (in-list (let ([l (hash-ref concept 'coding '())]) (if (list? l) l '())))])
         (and (hash? c)
              (equal? (hash-ref c 'system #f) (hash-ref wanted 'system))
              (equal? (hash-ref c 'code #f) (hash-ref wanted 'code))))))

(define (library-kind js)
  (and (hash? js) (equal? (hash-ref js 'resourceType #f) "Library")
       (let ([type (hash-ref js 'type #f)])
         (cond [(holds-coding? type (type-of 'query)) 'query]
               [(holds-coding? type (type-of 'view)) 'view]
               [else #f]))))
(define (sql-library? js) (and (library-kind js) #t))

;; ---- content types ---------------------------------------------------------------------------------
(define plain-sql (code:AllSQLContentTypeCodes "application/sql"))
(define dialect-prefix (string-append plain-sql ";dialect="))
(define (content-type dialect) (if dialect (string-append dialect-prefix dialect) plain-sql))
(define (dialect-of type)
  (cond [(equal? type plain-sql) #f]
        [(and (string? type) (string-prefix? type dialect-prefix)) (substring type (string-length dialect-prefix))]
        [else 'not-sql]))
(define known-dialects
  (filter string? (map dialect-of (code-set-codes codes:AllSQLContentTypeCodes))))

;; the types of StructureDefinition-SQLQuery's "Parameter Types" table (prose: no package states it)
(define parameter-types '("string" "integer" "date" "dateTime" "boolean" "decimal"))

;; the profiles' constraint on a label (sql-name)
(define (sql-name? s) (and (string? s) (regexp-match? #px"^[A-Za-z][A-Za-z0-9_]*$" s)))

;; ---- which to run ----------------------------------------------------------------------------------
;; A file states tables and what is asked of them: the query is what running the file means.
(define (run-subject resources [name #f])
  (define (kind? k) (lambda (r) (eq? (library-kind r) k)))
  (cond [name (findf (lambda (r) (equal? (hash-ref r 'name #f) name)) resources)]
        [(null? resources) #f]
        [else (or (findf (kind? 'query) resources) (findf (kind? 'view) resources) (car resources))]))

;; ---- defaults ----------------------------------------------------------------------------------------
;; What a built Library holds without being told: the claim of its profile, and the status the
;; IG's builders default to.
(define (default-elements kind)
  (hasheq 'meta (hasheq 'profile (list (profile-of kind)))
          'status (code:publication-status "draft")))

;; the elements an Artifact's own fields are written to: never among `elements`
(define own-keys '(resourceType type name parameter relatedArtifact content))

;; ---- reading -----------------------------------------------------------------------------------------
(define (as-list v) (if (list? v) v '()))
(define (text-of data what)
  (with-handlers ([exn:fail? (lambda (_) (refuse "~a: `data` is not base64 of text" what))])
    (bytes->string/utf-8 (base64-decode (string->bytes/utf-8 data)))))

(define (library->artifact js)
  (define kind (or (library-kind js)
                   (refuse "not a SQLQuery or SQLView: a Library whose `type` is neither of the two the IG fixes")))
  (define what (format "Library ~a" (or (hash-ref js 'name #f) (hash-ref js 'id #f) "(unnamed)")))
  (define (only allowed h where)
    (for ([k (in-hash-keys h)] #:unless (memq k allowed))
      (refuse "~a: ~a.~a has no place in a statement" what where k)))
  ;; the type: the profile's coding and no more
  (unless (equal? (hash-ref js 'type) (type-of kind))
    (refuse "~a: `type` says more than the coding its profile fixes" what))
  (define params
    (for/list ([p (in-list (as-list (hash-ref js 'parameter '())))])
      (only '(name use type documentation) p "parameter")
      (unless (equal? (hash-ref p 'use #f) (code:operation-parameter-use "in"))
        (refuse "~a: parameter ~a is not of use `in`" what (hash-ref p 'name "?")))
      (param (hash-ref p 'name (lambda () (refuse "~a: a parameter with no name" what)))
             (hash-ref p 'type (lambda () (refuse "~a: parameter ~a has no type" what (hash-ref p 'name))))
             (hash-ref p 'documentation #f))))
  (when (and (eq? kind 'view) (pair? params))
    (refuse "~a: a SQLView declares no parameters" what))
  (define deps
    (for/list ([r (in-list (as-list (hash-ref js 'relatedArtifact '())))])
      (only '(type label resource display) r "relatedArtifact")
      (unless (equal? (hash-ref r 'type #f) (dependency-type kind))
        (refuse "~a: a relatedArtifact of type ~a (a dependency is `~a`)" what (hash-ref r 'type #f) (dependency-type kind)))
      (dep (hash-ref r 'label (lambda () (refuse "~a: a dependency with no label" what)))
           (hash-ref r 'resource (lambda () (refuse "~a: dependency ~a names no resource" what (hash-ref r 'label))))
           (hash-ref r 'display #f))))
  (define contents
    (for/list ([c (in-list (as-list (hash-ref js 'content '())))])
      (only '(contentType data extension) c "content")
      (define dialect (dialect-of (hash-ref c 'contentType #f)))
      (when (eq? dialect 'not-sql)
        (refuse "~a: a content of type ~a (every content is application/sql)" what (hash-ref c 'contentType #f)))
      (define sql (text-of (hash-ref c 'data (lambda () (refuse "~a: a content with no data" what))) what))
      ;; the readable copy says the same text, or it is not a copy
      (define extensions (as-list (hash-ref c 'extension '())))
      (define said (extension-value c ext:sql-text))
      (unless (and (<= (length extensions) 1) (or (null? extensions) (equal? said sql)))
        (refuse "~a: a content's extensions are not the one readable copy of its SQL" what))
      (when (null? extensions)
        (refuse "~a: a content without the readable copy of its SQL (the sql-text extension)" what))
      (content dialect sql)))
  (when (null? contents) (refuse "~a: no content" what))
  ;; the other elements as they stand; a default that is there is not said, one that is absent is 'null
  (define defaults (default-elements kind))
  (define others
    (for/fold ([h (hasheq)]) ([(k v) (in-hash js)] #:unless (memq k own-keys))
      (if (equal? (hash-ref defaults k #f) v) h (hash-set h k v))))
  (define elements
    (for/fold ([h others]) ([k (in-hash-keys defaults)] #:unless (hash-has-key? js k))
      (hash-set h k 'null)))
  (artifact kind (hash-ref js 'name #f) elements params deps contents))

;; ---- writing -----------------------------------------------------------------------------------------
(define (artifact->library a)
  (define kind (artifact-kind a))
  (define base
    (for/fold ([h (default-elements kind)]) ([(k v) (in-hash (artifact-elements a))])
      (if (eq? v 'null) (hash-remove h k) (hash-set h k v))))
  (define (set-unless-empty h k l) (if (null? l) h (hash-set h k l)))
  (let* ([h (hash-set* base 'resourceType "Library" 'type (type-of kind))]
         [h (if (artifact-name a) (hash-set h 'name (artifact-name a)) h)]
         [h (set-unless-empty
             h 'parameter
             (for/list ([p (in-list (artifact-params a))])
               (let ([j (hasheq 'name (param-name p) 'use (code:operation-parameter-use "in") 'type (param-type p))])
                 (if (param-doc p) (hash-set j 'documentation (param-doc p)) j))))]
         [h (set-unless-empty
             h 'relatedArtifact
             (for/list ([d (in-list (artifact-deps a))])
               (let ([j (hasheq 'type (dependency-type kind) 'label (dep-label d) 'resource (dep-canonical d))])
                 (if (dep-doc d) (hash-set j 'display (dep-doc d)) j))))])
    (hash-set h 'content
              (for/list ([c (in-list (artifact-contents a))])
                (hasheq 'contentType (content-type (content-dialect c))
                        'extension (list (extension-json ext:sql-text (content-sql c)))
                        'data (bytes->string/utf-8 (base64-encode (string->bytes/utf-8 (content-sql c)) #"")))))))

(module+ test
  (require rackunit json racket/runtime-path racket/port file/gunzip file/untar racket/file)
  (define-runtime-path ig "spec/hl7.fhir.uv.sql-on-fhir.tgz")

  ;; the IG's own example Libraries, read out of its package
  (define examples
    (let ([dir (make-temporary-file "sof-lib-~a" 'directory)])
      (define-values (in out) (make-pipe))
      (thread (lambda () (call-with-input-file ig (lambda (i) (gunzip-through-ports i out))) (close-output-port out)))
      (parameterize ([current-directory dir]) (untar in))
      (begin0
        (for/list ([f (in-list (directory-list (build-path dir "package" "example") #:build? #t))]
                   #:when (regexp-match? #rx"Library-[^/]*[.]json$" (path->string f)))
          (call-with-input-file f read-json))
        (delete-directory/files dir))))

  (test-case "the IG's example Libraries: each is one of the two kinds"
    (check-equal? (length examples) 5)
    (check-equal? (sort (map (lambda (l) (symbol->string (library-kind l))) examples) string<?)
                  '("query" "query" "query" "query" "view")))

  (test-case "the law: a Library read and written again is the Library"
    ;; the examples carry a narrative (`text`), which is kept as an element like any other
    (for ([l (in-list examples)])
      (check-equal? (artifact->library (library->artifact l)) l (hash-ref l 'id))))

  (test-case "what is read"
    (define q (library->artifact (findf (lambda (l) (equal? (hash-ref l 'id) "UniquePatientAddressesQuery")) examples)))
    (check-equal? (artifact-kind q) 'query)
    (check-equal? (artifact-name q) "UniquePatientAddressesQuery")
    (check-equal? (artifact-params q) (list (param "city" "string" "City to filter addresses")))
    (check-equal? (map dep-label (artifact-deps q)) '("patient_view" "patient_address_view"))
    (check-equal? (map content-dialect (artifact-contents q)) '(#f "postgresql"))
    ;; the defaults are not among the elements: the profile's claim, and here the status is its own
    (check-false (hash-has-key? (artifact-elements q) 'meta))
    (check-equal? (hash-ref (artifact-elements q) 'status) "active"))

  (test-case "what is built from little"
    (define l (artifact->library (artifact 'view "active_patients" (hasheq) '()
                                           (list (dep "patients" "http://example.org/ViewDefinition/patients" #f))
                                           (list (content #f "SELECT id FROM patients WHERE active")))))
    (check-equal? (hash-ref l 'status) "draft")
    (check-equal? (hash-ref (hash-ref l 'meta) 'profile) (list profile:SQLView))
    (check-equal? (library-kind l) 'view)
    (check-equal? (hash-ref (car (hash-ref l 'relatedArtifact)) 'type) "depends-on")
    (check-equal? (hash-ref (car (hash-ref l 'content)) 'contentType) "application/sql")
    (check-equal? (library->artifact l)
                  (artifact 'view "active_patients" (hasheq) '()
                            (list (dep "patients" "http://example.org/ViewDefinition/patients" #f))
                            (list (content #f "SELECT id FROM patients WHERE active")))))

  (test-case "a Library with no status, or no claim, is still itself"
    (define bare (hash-remove (hash-remove (artifact->library (artifact 'query #f (hasheq) '() '() (list (content #f "SELECT 1")))) 'status) 'meta))
    (check-equal? (hash-ref (artifact-elements (library->artifact bare)) 'status) 'null)
    (check-equal? (artifact->library (library->artifact bare)) bare))

  (test-case "what an Artifact cannot hold is refused by name"
    (define good (artifact->library (artifact 'view "v" (hasheq) '() '() (list (content #f "SELECT 1")))))
    (define (message l) (with-handlers ([exn:fail:artifact? exn-message]) (library->artifact l) "read"))
    (check-regexp-match #rx"declares no parameters"
                        (message (hash-set good 'parameter (list (hasheq 'name "p" 'use "in" 'type "string")))))
    (check-regexp-match #rx"relatedArtifact of type citation"
                        (message (hash-set good 'relatedArtifact (list (hasheq 'type "citation" 'label "x" 'resource "u")))))
    (check-regexp-match #rx"content of type text/cql"
                        (message (hash-set good 'content (list (hasheq 'contentType "text/cql" 'data "AA==")))))
    (check-regexp-match #rx"not a SQLQuery or SQLView" (message (hash-set good 'type (hasheq 'text "logic"))))
    (check-regexp-match #rx"parameter.min has no place"
                        (message (hash-set (artifact->library (artifact 'query "q" (hasheq) '() '() (list (content #f "SELECT 1"))))
                                           'parameter (list (hasheq 'name "p" 'use "in" 'type "string" 'min 1))))))

  (test-case "content types and dialects"
    (check-equal? (content-type #f) "application/sql")
    (check-equal? (content-type "sqlite") "application/sql;dialect=sqlite")
    (check-equal? (dialect-of "application/sql;dialect=postgresql") "postgresql")
    (check-equal? (dialect-of "application/sql") #f)
    (check-equal? (dialect-of "text/plain") 'not-sql)
    (check-not-false (member "sqlite" known-dialects))
    (check-not-false (member "duckdb" known-dialects))))
