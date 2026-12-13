#lang racket/base

;;; guide-test.rkt — guide.md (the guide agents read: fhir-mcp serves it as learn://sql-on-fhir, the
;;; sql-on-fhir skill points to it) keeps its promises: every ```view block is a ViewDefinition the
;;; generated model accepts, the examples give the rows the text says, and the common problems it
;;; names behave as written.

(require rackunit racket/runtime-path racket/file racket/list racket/string json
         fhir/operation
         (only-in sql-on-fhir/workspace guide with-unread status-problem version-problem)
         (only-in fhir/diagnostic diagnostic-message diagnostic-loc loc-line loc-column)
         (only-in sql-on-fhir/operations view-rows $sql-run)
         (only-in sql-on-fhir/sof read-sof)
         (only-in sql-on-fhir/compile compiled-view)
         (only-in sql-on-fhir/parser/lexer keywords)
         (only-in fhir/diagnostic exn:fail:diagnostic? exn:fail:diagnostic-diagnostic))

(define-runtime-path guide-file "../guide.md")
(define text (file->string guide-file))
(define views (map (lambda (b) (string->jsexpr (cadr b))) (regexp-match* #px"```view\n(.*?)```" text #:match-select values)))
(define (view-named n) (findf (lambda (v) (equal? (hash-ref v 'name #f) n)) views))
(define (row . kvs) (for/hasheq ([k (in-list kvs)] [i (in-naturals)] #:when (even? i)) (values k (list-ref kvs (add1 i)))))

;; the data the text describes
(define patients
  (list (hasheq 'resourceType "Patient" 'id "p1" 'gender "female" 'birthDate "1974-12-25")
        (hasheq 'resourceType "Patient" 'id "p2" 'gender "male" 'birthDate "1990-03-01")))
(define (component code v)
  (hasheq 'code (hasheq 'coding (list (hasheq 'system "http://loinc.org" 'code code)))
          'valueQuantity (hasheq 'value v 'unit "mm[Hg]")))
(define panel
  (hasheq 'resourceType "Observation" 'id "o1" 'status "final" 'subject (hasheq 'reference "Patient/p1")
          'code (hasheq 'coding (list (hasheq 'system "http://loinc.org" 'code "85354-9")))
          'effectiveDateTime "2024-03-01T09:00:00Z"
          'component (list (component "8480-6" 152) (component "8462-4" 95))))

(test-case "the guide the workspace serves is this file"
  (check-equal? guide text))

(test-case "every view the guide writes as source text is the ViewDefinition it shows"
  (define sources (regexp-match* #px"```sof\n(.*?)```" text #:match-select cadr))
  (check-true (>= (length sources) 2))
  (for ([source (in-list sources)])
    (define compiled (map compiled-view (read-sof source)))
    (check-equal? (length compiled) 1)
    (check-equal? (car compiled) (view-named (hash-ref (car compiled) 'name)) source)))

(test-case "the keywords the guide lists are the language's"
  (define listed (cadr (regexp-match #px"Keywords are in capitals[*]* [(]`([A-Z \n]+)`[)]" text)))
  (check-equal? (sort (string-split listed) string<?) (sort keywords string<?)))

(test-case "the common problems of source text are said as the guide says them"
  (define (said text)
    (with-handlers ([exn:fail:diagnostic? (lambda (e) (diagnostic-message (exn:fail:diagnostic-diagnostic e)))]) (read-sof text) #f))
  (for ([case (in-list (list (cons "select id from Patient" "unexpected word `select` (keywords are written in capitals: `SELECT`; in lower case `select` is read as part of a path)")
                             (cons "SELECT name.family FROM Patient" "this column needs a name: write `name.family AS <name>`")))])
    (check-equal? (said (car case)) (cdr case))
    (check-true (string-contains? (string-normalize-spaces text) (cdr case)) (cdr case)))
  (check-regexp-match #rx"^a UNION ALL group comes last in its SELECT" (said "SELECT (SELECT a UNION ALL SELECT a), id FROM Patient")))

(test-case "every view in the guide is a ViewDefinition"
  (check-true (>= (length views) 2))
  (for ([v (in-list views)]) (check-not-exn (lambda () (view-rows v '())) (hash-ref v 'name ""))))

(test-case "the worked example gives the rows the text shows"
  (check-equal? (view-rows (view-named "patients") patients)
                (list (row 'id "p1" 'gender "female" 'birth_date "1974-12-25")
                      (row 'id "p2" 'gender "male" 'birth_date "1990-03-01")))
  ;; and as CSV, the text's table
  (define csv ($sql-run (view-named "patients") #:resource patients #:_format "csv"))
  (check-equal? (bytes->string/utf-8 ((dynamic-require 'net/base64 'base64-decode) (string->bytes/utf-8 (hash-ref csv 'data))))
                "id,gender,birth_date\r\np1,female,1974-12-25\r\np2,male,1990-03-01\r\n"))

(test-case "the cheat sheet: one row per component, with the Observation's columns"
  (check-equal? (view-rows (view-named "bp_readings") (list panel))
                (list (row 'id "o1" 'patient "p1" 'date "2024-03-01T09:00:00Z" 'code "8480-6" 'value 152)
                      (row 'id "o1" 'patient "p1" 'date "2024-03-01T09:00:00Z" 'code "8462-4" 'value 95))))

(test-case "the common problems behave as the guide says"
  (define (view resource select) (hasheq 'resourceType "ViewDefinition" 'status "active" 'resource resource 'select select))
  ;; an unknown element is refused, naming it
  (check-exn #rx"unknown field selct"
             (lambda () (view-rows (hasheq 'resourceType "ViewDefinition" 'status "active" 'resource "Patient" 'selct '()) '())))
  ;; several values in a column: an error from $sql-run, a list with collection
  (define codes (hasheq 'name "codes" 'path "component.code.coding.code"))
  (check-exn #rx"path yields 2 items without collection=true"
             (lambda () ($sql-run (view "Observation" (list (hasheq 'column (list codes)))) #:resource (list panel) #:_format "json")))
  (check-equal? (view-rows (view "Observation" (list (hasheq 'column (list (hash-set codes 'collection #t))))) (list panel))
                (list (row 'codes '("8480-6" "8462-4"))))
  ;; forEach drops a resource without the element; forEachOrNull keeps it
  (define id (hasheq 'column (list (hasheq 'name "id" 'path "id"))))
  (define family (list (hasheq 'name "family" 'path "family")))
  (check-equal? (view-rows (view "Patient" (list id (hasheq 'forEach "name" 'column family))) patients) '())
  (check-equal? (length (view-rows (view "Patient" (list id (hasheq 'forEachOrNull "name" 'column family))) patients)) 2)
  ;; getReferenceKey reads a relative reference; an absolute url gives null
  (define key (list (hasheq 'column (list (hasheq 'name "p" 'path "subject.getReferenceKey(Patient)")))))
  (check-equal? (view-rows (view "Observation" key) (list (hash-set panel 'subject (hasheq 'reference "http://example.org/fhir/Patient/p1"))))
                (list (row 'p 'null)))
  ;; JSON is checked against the required value sets too, with the message the guide quotes
  (check-exn (regexp (regexp-quote "\"live\" is not in the required value set for ViewDefinition.status"))
             (lambda () (view-rows (hash-set (view "Patient" (list id)) 'status "live") patients)))
  ;; a required element left out is named where it is missing, in the words the guide quotes;
  ;; `status` is the one not held
  (check-true (regexp-match? (regexp-quote "the view has no `resource` (the type of resource the view reads, such as \"Patient\")") text))
  (check-exn (regexp (regexp-quote "the view has no `resource` (the type of resource the view reads, such as \"Patient\")"))
             (lambda () (view-rows (hash-remove (view "Patient" (list id)) 'resource) patients)))
  (define three (list (hasheq 'name "id" 'path "id") (hasheq 'name "gender" 'path "gender") (hasheq 'path "birthDate")))
  (check-exn (regexp (regexp-quote "select[0].column[2] has no `name` "))
             (lambda () (view-rows (view "Patient" (list (hasheq 'column three))) patients)))
  (check-equal? (length (view-rows (hash-remove (view "Patient" (list id)) 'status) patients)) 2)
  ;; quoted? : sentence -> boolean   the guide says it, whatever its line breaks
  (define (quoted? sentence) (regexp-match? (regexp-quote sentence) (regexp-replace* #px"\\s+" text " ")))
  ;; the definition's own rules and the engine's refusals, in the words the guide quotes
  (define (refused v) (with-handlers ([exn:fail? exn-message]) ($sql-run v #:resource patients) "ran"))
  (define (quoted-refusal? v sentence)
    (and (regexp-match? (regexp-quote sentence) (refused v))
         (regexp-match? (regexp-quote sentence) (regexp-replace* #px"\\s+" text " "))))
  (check-true (quoted-refusal? (view "Patient" (list (hasheq 'column (list (hasheq 'name "id" 'path "id") (hasheq 'name "first-name" 'path "name.given.first()")))))
                               "select[0].column[1].name \"first-name\" is not a name a database takes: letters, digits and _ only, starting with a letter"))
  (check-true (quoted-refusal? (view "Patient" (list (hasheq 'column (list (hasheq 'name "id" 'path "id") (hasheq 'name "id" 'path "gender")))))
                               "the column name `id` is used twice"))
  (check-true (quoted-refusal? (view "Patient" (list (hasheq 'forEach "name" 'repeat '("name") 'column family)))
                               "select[0] has more than one of `forEach`, `forEachOrNull` and `repeat`: a select takes one"))
  (check-true (quoted-refusal? (view "Patient" (list (hasheq 'column (list (hasheq 'name "n" 'path "name.")))))
                               "the path \"name.\" is not FHIRPath: the expression ends after `.`"))
  ;; the FHIR versions a view is for, against the one read; R6's `resourceDefinition` is no element
  (define for-r4 "{\"resource\": \"Patient\",\n \"status\": \"active\",\n \"fhirVersion\": [\"4.0\"], \"select\": []}")
  (check-equal? (diagnostic-message (version-problem "view.json" for-r4 (string->jsexpr for-r4) "R6"))
                "the view is for FHIR 4.0 (`fhirVersion`) and the data is read as FHIR R6")
  (check-equal? (let ([l (diagnostic-loc (version-problem "view.json" for-r4 (string->jsexpr for-r4) "R6"))]) (list (loc-line l) (loc-column l))) '(3 2))
  (check-true (quoted? "warning: view.json:3:2: the view is for FHIR 4.0 (`fhirVersion`) and the data is read as FHIR R6; --fhir-version 4.0.1 reads it as R4"))
  (check-equal? (length (view-rows (hash-set (view "Patient" (list id)) 'resourceDefinition "http://hl7.org/fhir/StructureDefinition/ViewDefinition|3.0.0-ballot") patients)) 2)
  ;; read as R6 (this process, like the command line by default), an R4 MedicationRequest's drug is
  ;; not found by a path valid in both versions: an empty column, and the sentence the guide quotes
  (define r4-request (hasheq 'resourceType "MedicationRequest" 'id "m1" 'status "active" 'intent "order"
                             'medicationCodeableConcept (hasheq 'text "metformin 500 mg")))
  (define drug (list (hasheq 'column (list (hasheq 'name "drug" 'path "medication.ofType(CodeableConcept).text")))))
  (define (rows+unread v resources) (call-with-values (lambda () (with-unread v "R6" (lambda () (view-rows v resources)))) list))
  (define no-element
    (string-append "1 of 1 MedicationRequest resources holds `medicationCodeableConcept`, which was not read: FHIR R6 has no such "
                   "element (the first: MedicationRequest/m1); --fhir-version 4.0.1 reads the data as R4"))
  (check-equal? (rows+unread (view "MedicationRequest" drug) (list r4-request)) (list (list (row 'drug 'null)) (list no-element)))
  (check-true (quoted? no-element))
  ;; a value that is not valid FHIR is not read: a time with no time zone
  (define (observed at) (hash-set (hash-remove panel 'component) 'effectiveDateTime at))
  (define date (list (hasheq 'column (list (hasheq 'name "date" 'path "effective.ofType(dateTime)")))))
  (define not-valid
    (string-append "1 of 2 Observation resources holds a value at `effectiveDateTime` that is not valid FHIR and was not read "
                   "(the first: Observation/o1: \"2021-05-31T00:00:00\" — a time needs a time zone, such as Z or +01:00)"))
  (check-equal? (rows+unread (view "Observation" date) (list (observed "2021-05-31T00:00:00") (observed "2021-05-31T00:00:00Z")))
                (list (list (row 'date 'null) (row 'date "2021-05-31T00:00:00Z")) (list not-valid)))
  (check-true (quoted? not-valid))
  ;; a view that does not read the element is told nothing
  (check-equal? (cadr (rows+unread (view "Observation" (list id)) (list (observed "2021-05-31T00:00:00")))) '())
  ;; a view with no `status`: the warning the guide quotes
  (check-equal? (diagnostic-message (status-problem "view.json" "{}" (hasheq 'resource "Patient")))
                "no `status` (the standard requires it: \"draft\", \"active\", \"retired\" or \"unknown\")")
  (check-true (quoted? "warning: view.json:1:1: no `status` (the standard requires it: \"draft\", \"active\", \"retired\" or \"unknown\")")))

;; ---- queries ----
(test-case "the guide's query, over the worked example's patients, gives the table the text shows"
  (define source (cadr (regexp-match #px"```sof-query\n(.*?)```" text)))
  (define stated (map compiled-view (read-sof source)))
  ;; a ViewDefinition derived for the resources the SQL reads, and the query
  (check-equal? (map (lambda (r) (hash-ref r 'resourceType)) stated) '("ViewDefinition" "Library"))
  (define csv
    (parameterize ([(dynamic-require 'sql-on-fhir/operations 'current-held-artifacts) stated]
                   [(dynamic-require 'fhir/data-source 'current-data-source) ((dynamic-require 'fhir/data-source 'resources->data-source) patients)])
      ($sql-run (last stated) #:_format "csv"
                #:parameters (hasheq 'resourceType "Parameters" 'parameter (list (hasheq 'name "born_before" 'valueDate "2000-01-01"))))))
  (define shown (cadr (regexp-match #px"as CSV:\n```\n(sex,.*?)```" text)))
  (check-equal? (bytes->string/utf-8 ((dynamic-require 'net/base64 'base64-decode) (string->bytes/utf-8 (hash-ref csv 'data))))
                (regexp-replace* #rx"\n" shown "\r\n")))

(test-case "the problems of a query are said as the guide says them"
  (define (said text)
    (with-handlers ([exn:fail:diagnostic? (lambda (e) (diagnostic-message (exn:fail:diagnostic-diagnostic e)))]) (read-sof text) #f))
  (check-regexp-match #rx"^the SQL reads `:since`, which is no parameter of the query" (said "CREATE QUERY q AS SELECT :since"))
  (check-equal? (said "CREATE QUERY q AS SELECT a # b") "unrecognized text `#`")
  (check-true (string-contains? text "the SQL reads `:since`, which is no parameter of the query")))

