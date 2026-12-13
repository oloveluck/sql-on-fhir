#lang racket/base

;;; annotations.rkt — the IG's annotated SQL: a `.sql` file whose comments say what its Library
;;; holds (StructureDefinition-SQLQuery, "SQL Annotations" and "Tooling"). The file is the SQL of
;;; a SQLQuery; an annotation is `@key: value` on a line of a `--` or a `/* */` comment:
;;;
;;;   @name @title @description @version @status @publisher     the Library's element of that name
;;;   @author: Name                 (repeatable)                Library.author.name
;;;   @param: name type [text]      (repeatable)                Library.parameter
;;;   @relatedDependency: URL [as label]   (repeatable)         Library.relatedArtifact
;;;
;;; A builder, by the page's lists: the Library's one content is the file's text as it stands
;;; (the comments too: the IG's own example keeps them), its type and each entry's `use` and
;;; `type` the profile's; the name is the file's when no @name says it; the status `draft` when
;;; none is said. What the page asks a builder to check is answered as Notes (a parameter type
;;; that is none of the IG's six, a label that is no SQL name, an annotation it does not define):
;;; the Artifact is built all the same. A dependency with no `as label` is called by the last
;;; step of its URL.
;;;
;;; The reverse writes an Artifact as such a file, when an annotated file can say it.
;;;
;;; Pure.

(require racket/contract racket/list racket/string
         "library.rkt" "sql-text.rkt")

(provide (contract-out
          ;; annotated-sql->artifact : text [file-name] -> (values Artifact (listof Note))
          [annotated-sql->artifact (->* (string?) ((or/c string? #f)) (values artifact? (listof string?)))]
          ;; artifact->annotated-sql : Artifact -> text   (exn:fail:artifact for one such a file cannot say)
          [artifact->annotated-sql (-> artifact? string?)]
          ;; annotations : text -> (listof (cons key value))   every `@key: value` of the text's comments, in order
          [annotations (-> string? (listof (cons/c string? string?)))]))

;; the annotations that are an element of the Library under their own name
(define plain-keys '("name" "title" "description" "version" "status" "publisher"))
(define known-keys (append plain-keys '("author" "param" "relatedDependency")))

;; annotations : text -> (listof (cons key value))
(define (annotations text)
  (for*/list ([comment (in-list (sql-comments text))]
              [line (in-list (string-split comment "\n"))]
              [m (in-value (regexp-match #px"^\\s*\\*?\\s*@([A-Za-z][A-Za-z0-9]*):\\s*(.*?)\\s*$" line))]
              #:when m)
    (cons (cadr m) (caddr m))))

;; stem : file name -> name | #f   the file's name without its folder and extension, when it is a name
(define (stem file)
  (define m (and file (regexp-match #px"([^/\\\\]+?)(?:[.][A-Za-z0-9]+)?$" file)))
  (and m (regexp-match? #px"^[A-Za-z][A-Za-z0-9_]*$" (cadr m)) (cadr m)))

(define (annotated-sql->artifact text [file #f])
  (define found (annotations text))
  (define (all key) (for/list ([a (in-list found)] #:when (equal? (car a) key)) (cdr a)))
  (define (one key) (let ([vs (all key)]) (and (pair? vs) (last vs))))
  (define notes '())
  (define (note! fmt . args) (set! notes (cons (apply format fmt args) notes)))
  (for ([a (in-list found)] #:unless (member (car a) known-keys))
    (note! "@~a is no annotation of the specification: it is passed over" (car a)))
  (for ([key (in-list plain-keys)] #:when (> (length (all key)) 1))
    (note! "@~a is given ~a times: the last is taken" key (length (all key))))
  (define params
    (filter values
            (for/list ([v (in-list (all "param"))])
              (define m (regexp-match #px"^(\\S+)\\s+(\\S+)(?:\\s+(.*))?$" v))
              (cond [(not m) (note! "@param: ~a — a parameter is `name type [description]`: passed over" v) #f]
                    [else
                     (unless (member (caddr m) parameter-types)
                       (note! "@param ~a: ~a is none of the types a value can be passed as (~a)"
                              (cadr m) (caddr m) (string-join parameter-types ", ")))
                     (param (cadr m) (caddr m) (cadddr m))]))))
  (define deps
    (filter values
            (for/list ([v (in-list (all "relatedDependency"))])
              (define m (regexp-match #px"^(\\S+)(?:\\s+as\\s+(\\S+))?$" v))
              (define label (and m (or (caddr m) (cadr (regexp-match #px"([^/|]*)(?:[|].*)?$" (cadr m))))))
              (cond [(not m) (note! "@relatedDependency: ~a — a dependency is `URL [as label]`: passed over" v) #f]
                    [else
                     (unless (sql-name? label)
                       (note! "@relatedDependency ~a: `~a` is no name a table can have in SQL" (cadr m) label))
                     (dep label (cadr m) #f)]))))
  (cond [(check-duplicates (map dep-label deps))
         => (lambda (l) (note! "two dependencies are called `~a`: a label names one table" l))])
  (define elements
    (let* ([h (for/fold ([h (hasheq)]) ([key (in-list '("title" "description" "version" "status" "publisher"))])
                (define v (one key))
                (if v (hash-set h (string->symbol key) v) h))]
           [authors (all "author")])
      (if (pair? authors) (hash-set h 'author (for/list ([a (in-list authors)]) (hasheq 'name a))) h)))
  (values (artifact 'query (or (one "name") (stem file)) elements params deps (list (content #f text)))
          (reverse notes)))

;; ---- the reverse -------------------------------------------------------------------------------------
;; An annotated file says a query with one content in no dialect, and of its elements only those
;; an annotation names. A file whose own annotations already say the Artifact is itself; else the
;; annotations are written before its SQL.
(define (artifact->annotated-sql a)
  (define (refuse fmt . args) (raise (exn:fail:artifact (apply format fmt args) (current-continuation-marks))))
  (unless (eq? (artifact-kind a) 'query) (refuse "an annotated SQL file is a SQLQuery: a SQLView has no annotations"))
  (define sql
    (let ([cs (artifact-contents a)])
      (unless (and (= (length cs) 1) (not (content-dialect (car cs))))
        (refuse "an annotated SQL file holds one SQL text, in no dialect"))
      (content-sql (car cs))))
  (define elements (artifact-elements a))
  (for ([(k v) (in-hash elements)])
    (unless (or (memq k '(title description version status publisher))
                (and (eq? k 'author) (list? v) (andmap (lambda (x) (and (hash? x) (equal? (hash-keys x) '(name)))) v)))
      (refuse "no annotation says the Library's `~a`" k))
    (when (and (string? v) (regexp-match? #rx"\n" v))
      (refuse "an annotation is one line: the Library's `~a` has several" k)))
  (for ([d (in-list (artifact-deps a))] #:when (dep-doc d))
    (refuse "no annotation says a dependency's display (`~a`)" (dep-label d)))
  (define-values (said _notes) (annotated-sql->artifact sql))
  (cond
    [(equal? said a) sql]
    [else
     ;; what the SQL's own annotations do not say yet: the elements above it, the parameters and
     ;; dependencies after it (so that those it says stay first, as they stand in the Library)
     (define header
       (append (if (and (artifact-name a) (not (equal? (artifact-name said) (artifact-name a))))
                   (list (format "@name: ~a" (artifact-name a)))
                   '())
               (for/list ([k (in-list '(title description version status publisher))]
                          #:when (and (hash-ref elements k #f) (not (equal? (hash-ref (artifact-elements said) k #f) (hash-ref elements k)))))
                 (format "@~a: ~a" k (hash-ref elements k)))
               (if (equal? (hash-ref (artifact-elements said) 'author #f) (hash-ref elements 'author #f))
                   '()
                   (for/list ([x (in-list (hash-ref elements 'author '()))]) (format "@author: ~a" (hash-ref x 'name))))))
     (define param-lines
       (for/list ([p (in-list (artifact-params a))] #:unless (member p (artifact-params said)))
         (format "-- @param: ~a ~a~a" (param-name p) (param-type p) (if (param-doc p) (string-append " " (param-doc p)) ""))))
     (define dep-lines
       (for/list ([d (in-list (artifact-deps a))] #:unless (member d (artifact-deps said)))
         (format "-- @relatedDependency: ~a as ~a" (dep-canonical d) (dep-label d))))
     ;; a kind the SQL says nothing of goes before it; one it says goes on after it, so that what it
     ;; says stays first, as it stands in the Library
     (define-values (before after)
       (for/fold ([before '()] [after '()]) ([ls (in-list (list param-lines dep-lines))]
                                             [own (in-list (list (artifact-params said) (artifact-deps said)))])
         (if (null? own) (values (append before ls) after) (values before (append after ls)))))
     (define text
       (string-append (if (pair? header) (string-append "/*\n" (string-join header "\n") "\n*/\n") "")
                      (if (pair? before) (string-append (string-join before "\n") "\n") "")
                      sql
                      (if (pair? after)
                          (string-append (if (regexp-match? #rx"\n$" sql) "" "\n") (string-join after "\n") "\n")
                          "")))
     ;; the file must say the Artifact, but for its one SQL text, which is now the file
     (define-values (back _n) (annotated-sql->artifact text))
     (unless (equal? (struct-copy artifact back [contents (artifact-contents a)]) a)
       (refuse "the SQL's own annotations say otherwise than the Library does"))
     text]))

(module+ test
  (require rackunit json racket/runtime-path racket/file file/gunzip file/untar)
  (define-runtime-path ig "spec/hl7.fhir.uv.sql-on-fhir.tgz")
  (define page-example
    (string-append
     "/*\n@name: PatientBloodPressure\n@title: Patient Blood Pressure Report\n@version: 1.0.0\n@status: active\n*/\n\n"
     "-- @param: patient_id string Patient identifier\n-- @param: from_date date Start date\n"
     "-- @relatedDependency: https://example.org/ViewDefinition/patient_view as patient\n"
     "-- @relatedDependency: https://example.org/ViewDefinition/bp_view as bp\n\n"
     "SELECT patient.id, bp.systolic\nFROM patient JOIN bp ON patient.id = bp.patient_id\n"
     "WHERE patient.id = :patient_id AND bp.effective_date >= :from_date\n"))

  (test-case "the specification's own example"
    (define-values (a notes) (annotated-sql->artifact page-example))
    (check-equal? notes '())
    (check-equal? (artifact-kind a) 'query)
    (check-equal? (artifact-name a) "PatientBloodPressure")
    (check-equal? (artifact-elements a) (hasheq 'title "Patient Blood Pressure Report" 'version "1.0.0" 'status "active"))
    (check-equal? (artifact-params a) (list (param "patient_id" "string" "Patient identifier") (param "from_date" "date" "Start date")))
    (check-equal? (artifact-deps a) (list (dep "patient" "https://example.org/ViewDefinition/patient_view" #f)
                                          (dep "bp" "https://example.org/ViewDefinition/bp_view" #f)))
    ;; the content is the file as it stands
    (check-equal? (artifact-contents a) (list (content #f page-example)))
    ;; and the Library built is what the page's builder list asks for
    (define l (artifact->library a))
    (check-equal? (hash-ref l 'status) "active")
    (check-equal? (map (lambda (p) (hash-ref p 'use)) (hash-ref l 'parameter)) '("in" "in"))
    (check-equal? (map (lambda (r) (hash-ref r 'type)) (hash-ref l 'relatedArtifact)) '("depends-on" "depends-on"))
    (check-equal? (hash-ref (car (hash-ref l 'content)) 'contentType) "application/sql"))

  (test-case "what a builder should do: a name from the file, draft, and its checks as notes"
    (define-values (a notes)
      (annotated-sql->artifact
       "-- @param: n int\n-- @relatedDependency: http://x/ViewDefinition/patient-view\n-- @relatedDependency: http://x/ViewDefinition/obs|1.0\n-- @colour: blue\nSELECT 1"
       "reports/by_city.sql"))
    (check-equal? (artifact-name a) "by_city")
    (check-equal? (hash-ref (artifact->library a) 'status) "draft")
    (check-equal? (map dep-label (artifact-deps a)) '("patient-view" "obs"))
    (check-equal? (length notes) 3)
    (check-regexp-match #rx"@colour is no annotation" (car notes))
    (check-regexp-match #rx"int is none of the types" (cadr notes))
    (check-regexp-match #rx"`patient-view` is no name a table can have" (caddr notes)))

  (test-case "the reverse: a file that says itself is itself; else its annotations are written"
    (define-values (a _) (annotated-sql->artifact page-example))
    (check-equal? (artifact->annotated-sql a) page-example)
    (define plain (artifact 'query "by_city" (hasheq 'title "By city" 'author (list (hasheq 'name "A. Ng")))
                            (list (param "city" "string" "the city")) (list (dep "patients" "http://x/ViewDefinition/patients" #f))
                            (list (content #f "SELECT * FROM patients WHERE city = :city"))))
    (define text (artifact->annotated-sql plain))
    (check-equal? text
                  (string-append "/*\n@name: by_city\n@title: By city\n@author: A. Ng\n*/\n"
                                 "-- @param: city string the city\n-- @relatedDependency: http://x/ViewDefinition/patients as patients\n"
                                 "SELECT * FROM patients WHERE city = :city"))
    ;; read again it is the same query, its SQL now the file
    (define-values (back notes) (annotated-sql->artifact text))
    (check-equal? notes '())
    (check-equal? (struct-copy artifact back [contents (artifact-contents plain)]) plain)
    (check-equal? (artifact->annotated-sql back) text))

  (test-case "the IG's own annotated example: its SQL's annotations and its Library say the same names"
    ;; (Library-SqlOnFhirExample; "Library elements are authoritative": the texts of its
    ;; descriptions differ from the annotations', the names, types and labels do not)
    (define l
      (let ([dir (make-temporary-file "sof-ann-~a" 'directory)])
        (define-values (in out) (make-pipe))
        (thread (lambda () (call-with-input-file ig (lambda (i) (gunzip-through-ports i out))) (close-output-port out)))
        (parameterize ([current-directory dir]) (untar in))
        (begin0 (call-with-input-file (build-path dir "package" "example" "Library-SqlOnFhirExample.json") read-json)
                (delete-directory/files dir))))
    (define held (library->artifact l))
    (define-values (said notes) (annotated-sql->artifact (content-sql (car (artifact-contents held)))))
    (check-equal? notes '())
    (check-equal? (artifact-name said) (artifact-name held))
    (check-equal? (map param-name (artifact-params said)) (map param-name (artifact-params held)))
    (check-equal? (map param-type (artifact-params said)) (map param-type (artifact-params held)))
    (check-equal? (map dep-label (artifact-deps said)) (map dep-label (artifact-deps held)))
    (check-equal? (map dep-canonical (artifact-deps said)) (map dep-canonical (artifact-deps held))))

  (test-case "what such a file cannot say is refused"
    (define (message a) (with-handlers ([exn:fail:artifact? exn-message]) (artifact->annotated-sql a) "written"))
    (check-regexp-match #rx"a SQLView has no annotations" (message (artifact 'view "v" (hasheq) '() '() (list (content #f "SELECT 1")))))
    (check-regexp-match #rx"no annotation says the Library's `url`"
                        (message (artifact 'query "q" (hasheq 'url "http://x") '() '() (list (content #f "SELECT 1")))))
    (check-regexp-match #rx"one SQL text, in no dialect"
                        (message (artifact 'query "q" (hasheq) '() '() (list (content "sqlite" "SELECT 1")))))))
