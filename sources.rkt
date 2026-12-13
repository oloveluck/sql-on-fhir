#lang racket/base

;;; sources.rkt — FHIR resources named as tables inside a statement's SQL (LANGUAGE.md, "Resources
;;; as tables").
;;;
;;; In the SQL of a CREATE QUERY or CREATE SQL VIEW statement,
;;;
;;;     FROM fhir.Patient p            a SOURCE: the resources of a type, under an alias
;;;     p.name.family.first()          a READING: the alias and, directly after it, a FHIRPath
;;;
;;; stand for a table nobody wrote: the compiler derives one ViewDefinition for each source, with a
;;; column for each distinct path read of it, and writes the SQL that selects from that table. So
;;; the Library that comes out is plain SQL over a ViewDefinition, as the IG defines both, and the
;;; person who wrote the statement never saw either.
;;;
;;; This module is the reading of the text, and the rewriting; it builds no resource and knows no
;;; name of a table (compile.rkt gives each alias its table's name). Pure over tokens and text.
;;;
;;; Data definitions.
;;; A Source is (source alias type from to named? tok): the alias (the type's own name when the
;;;   text gives none: named? is #f then), the resource type, the offsets of `fhir.Type` in the
;;;   text, and its first token (where a problem with it is said).
;;; A Reading is (reading alias from to): the alias, and the offsets in the text of the FHIRPath
;;;   after its dot (the alias and the dot stay as they are).
;;; A Scan is (scan sources readings).

(require racket/contract racket/list racket/string "parser/lexer.rkt")

(provide (struct-out source) (struct-out reading) (struct-out scan)
         (contract-out
          ;; scan-sql : (Listof Tok) (Tok string -> none) -> Scan   the sources and readings of one
          ;; SQL text's tokens; a problem is raised through the procedure given, at its token
          [scan-sql (-> (listof tok?) procedure? scan?)]
          ;; column-names : (Listof path) -> (Listof (cons path name))   a column's name for each
          ;; distinct path, in order: the names its path walks, joined by `_`, told apart by a number
          [column-names (-> (listof string?) (listof (cons/c string? string?)))]
          ;; rewritten : text from to Scan (alias -> table) (alias path -> column) -> string
          ;; the text between two offsets with each source as its table and each path as its column
          [rewritten (-> string? exact-nonnegative-integer? exact-nonnegative-integer? scan?
                         (-> string? string?) (-> string? string? string?) string?)]
          ;; schema-word : the word that names FHIR's resources as a schema of tables
          [schema-word string?]))

(struct source (alias type from to named? tok) #:transparent)
(struct reading (alias from to) #:transparent)
(struct scan (sources readings) #:transparent)

(define schema-word "fhir")

;; the words of SQL that may follow a table in FROM: after `fhir.Type` such a word is no alias
(define after-a-table
  '("where" "join" "inner" "left" "right" "full" "outer" "cross" "natural" "on" "using" "group" "order"
    "limit" "offset" "having" "union" "except" "intersect" "window" "fetch" "for" "returning"))

;; adjacent? : Tok Tok -> boolean   does the second begin where the first ends?
(define (adjacent? a b) (= (tok-end a) (tok-start b)))
(define (member-tok? t) (and (eq? (tok-type t) 'MEMBER) (string-prefix? (tok-text t) ".")))
(define (word? t) (eq? (tok-type t) 'WORD))
(define (as? t) (or (eq? (tok-type t) 'AS) (and (word? t) (string-ci=? (tok-text t) "as"))))

(define (scan-sql toks problem)
  (define v (list->vector toks))
  (define n (vector-length v))
  (define (at i) (and (< -1 i n) (vector-ref v i)))
  ;; ---- sources: `fhir` and, directly after it, `.Type`; then an alias, with or without AS --------
  (define sources
    (for/list ([i (in-range n)]
               #:when (let ([t (at i)] [m (at (add1 i))] [before (at (sub1 i))])
                        (and (word? t) (equal? (tok-text t) schema-word) m (member-tok? m) (adjacent? t m)
                             ;; `x.fhir.Patient` and `:fhir` are somebody's own names
                             (not (and before (adjacent? before t) (or (member-tok? before) (member (tok-type before) '(":" SYMBOL))))))))
      (define t (at i))
      (define m (at (add1 i)))
      (define type (substring (tok-text m) 1))
      (define after (at (+ i 2)))
      (when (and after (adjacent? m after) (or (member-tok? after) (equal? (tok-type after) "(")))
        (problem after (format "`~a.~a` names the resources of a type as a table: nothing is read of it here (give it an alias — `~a.~a p` — and read `p~a…`)"
                               schema-word type schema-word type (tok-text after))))
      (define alias-tok
        (cond [(and after (as? after)) (let ([a (at (+ i 3))]) (if (and a (word? a)) a (problem after (format "an alias is expected after `~a`" (tok-text after)))))]
              [(and after (word? after) (not (member (string-downcase (tok-text after)) after-a-table))) after]
              [else #f]))
      (source (if alias-tok (tok-text alias-tok) type) type (tok-start t) (tok-end m) (and alias-tok #t) t)))
  (for ([s (in-list sources)] [k (in-naturals)])
    (for ([other (in-list (take sources k))])
      (when (equal? (source-alias other) (source-alias s))
        (problem (source-tok s) (format "two tables are called `~a`: give each `~a.<Type>` its own alias" (source-alias s) schema-word)))))
  ;; ---- readings: an alias and, directly after it, a path ------------------------------------------
  (define aliases (map source-alias sources))
  ;; chain-end : index of the first token of the path -> index of its last token
  (define (chain-end i)
    (let loop ([j i])
      (define next (at (add1 j)))
      (cond [(not (and next (adjacent? (at j) next))) j]
            [(member-tok? next) (loop (add1 j))]
            [(member (tok-type next) '("(" "["))
             ;; through its closing bracket, nested ones counted
             (let close ([k (+ j 2)] [depth 1])
               (define t (at k))
               (cond [(not t) (problem next (format "this `~a` is not closed" (tok-text next)))]
                     [(member (tok-type t) '("(" "[" "{")) (close (add1 k) (add1 depth))]
                     [(member (tok-type t) '(")" "]" "}")) (if (= depth 1) (loop k) (close (add1 k) (sub1 depth)))]
                     [else (close (add1 k) depth)]))]
            [else j])))
  (define readings
    (let loop ([i 0] [acc '()])
      (define t (at i))
      (define m (at (add1 i)))
      (define before (at (sub1 i)))
      (cond [(not t) (reverse acc)]
            [(and (word? t) (member (tok-text t) aliases) m (member-tok? m) (adjacent? t m)
                  (not (and before (adjacent? before t) (or (member-tok? before) (member (tok-type before) '(":" SYMBOL))))))
             (define end (chain-end (add1 i)))
             (define from (add1 (tok-start m)))
             (define to (tok-end (at end)))
             (loop (add1 end) (cons (reading (tok-text t) from to) acc))]
            [else (loop (add1 i) acc)])))
  (scan sources readings))

;; path-words : a FHIRPath -> (Listof string)   the names it walks, what stands in brackets left out
(define (path-words path)
  (define outside
    (let loop ([cs (string->list path)] [depth 0] [acc '()])
      (cond [(null? cs) (list->string (reverse acc))]
            [(memv (car cs) '(#\( #\[ #\{)) (loop (cdr cs) (add1 depth) acc)]
            [(memv (car cs) '(#\) #\] #\})) (loop (cdr cs) (max 0 (sub1 depth)) acc)]
            [(zero? depth) (loop (cdr cs) depth (cons (car cs) acc))]
            [else (loop (cdr cs) depth acc)])))
  (regexp-match* #px"[A-Za-z][A-Za-z0-9_]*" outside))

(define (column-names paths)
  (for/fold ([acc '()] #:result (reverse acc)) ([p (in-list (remove-duplicates paths))])
    (define stem (let ([ws (path-words p)]) (if (null? ws) "value" (string-join ws "_"))))
    (define taken (map cdr acc))
    (define name
      (if (member stem taken)
          (for/first ([k (in-naturals 2)] #:unless (member (format "~a_~a" stem k) taken)) (format "~a_~a" stem k))
          stem))
    (cons (cons p name) acc)))

(define (rewritten text from to s table-of column-of)
  ;; each change as (start end replacement), in the order of the text
  (define changes
    (sort (append
           (for/list ([src (in-list (scan-sources s))])
             (list (source-from src) (source-to src)
                   (if (source-named? src) (table-of (source-alias src)) (format "~a AS ~a" (table-of (source-alias src)) (source-alias src)))))
           (for/list ([r (in-list (scan-readings s))])
             (list (reading-from r) (reading-to r) (format "\"~a\"" (column-of (reading-alias r) (substring text (reading-from r) (reading-to r)))))))
          < #:key car))
  (let loop ([at from] [changes changes] [acc '()])
    (cond [(null? changes) (string-append* (reverse (cons (substring text at to) acc)))]
          [else (define c (car changes))
                (loop (cadr c) (cdr changes) (list* (caddr c) (substring text at (car c)) acc))])))

(module+ test
  (require rackunit)
  (define (scanned text)
    (scan-sql (vector->list (tokenize text)) (lambda (t message) (raise-user-error 'scan "~a: ~a" (tok-text t) message))))
  (define (paths text) (for/list ([r (in-list (scan-readings (scanned text)))]) (list (reading-alias r) (substring text (reading-from r) (reading-to r)))))
  (define (rewrite text)
    (define s (scanned text))
    (define names (column-names (map cadr (paths text))))
    (rewritten text 0 (string-length text) s (lambda (alias) (string-append "t_" alias)) (lambda (alias path) (cdr (assoc path names)))))
  (test-case "sources: the resources of a type under an alias"
    (define s (scan-sources (scanned "SELECT * FROM fhir.Patient p JOIN fhir.Observation AS o ON 1 = 1 LEFT JOIN fhir.Encounter WHERE x")))
    (check-equal? (map source-alias s) '("p" "o" "Encounter"))
    (check-equal? (map source-type s) '("Patient" "Observation" "Encounter"))
    (check-equal? (map source-named? s) '(#t #t #f))
    ;; somebody's own names are left alone
    (check-equal? (scan-sources (scanned "SELECT a.fhir.Patient, fhir . Patient, :fhir FROM t")) '()))
  (test-case "readings: an alias and the path directly after it"
    (check-equal? (paths "SELECT p.id, p.name.where(use = 'official').family.first(), o.value.ofType(Quantity).value, p . id, x.p.id, p.* FROM fhir.Patient p, fhir.Observation o WHERE p.birthDate < :p")
                  '(("p" "id") ("p" "name.where(use = 'official').family.first()") ("o" "value.ofType(Quantity).value") ("p" "birthDate")))
    (check-equal? (paths "SELECT t.id FROM t") '()))
  (test-case "a column's name is what its path walks"
    (check-equal? (column-names '("id" "name.family.first()" "name.where(use = 'official').family.first()" "name.family.first()" "getResourceKey()" "name.family[0]" "(1)"))
                  '(("id" . "id") ("name.family.first()" . "name_family_first") ("name.where(use = 'official').family.first()" . "name_where_family_first")
                    ("getResourceKey()" . "getResourceKey") ("name.family[0]" . "name_family") ("(1)" . "value"))))
  (test-case "the SQL that selects from the tables"
    (check-equal? (rewrite "SELECT p.id, p.name.family.first() AS family FROM fhir.Patient p WHERE p.gender = 'female'")
                  "SELECT p.\"id\", p.\"name_family_first\" AS family FROM t_p p WHERE p.\"gender\" = 'female'")
    (check-equal? (rewrite "SELECT Patient.id FROM fhir.Patient") "SELECT Patient.\"id\" FROM t_Patient AS Patient")
    (check-equal? (rewrite "SELECT 1") "SELECT 1"))
  (test-case "what is wrong is said at its token"
    (check-exn #rx"two tables are called `p`" (lambda () (scanned "SELECT 1 FROM fhir.Patient p, fhir.Observation p")))
    (check-exn #rx"nothing is read of it here" (lambda () (scanned "SELECT fhir.Patient.id FROM t")))
    (check-exn #rx"not closed" (lambda () (scanned "SELECT p.name.where( FROM fhir.Patient p")))))
