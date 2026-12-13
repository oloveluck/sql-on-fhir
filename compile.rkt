#lang racket/base

;;; compile.rkt — the SQL on FHIR source language to ViewDefinitions (LANGUAGE.md, "What it means").
;;;
;;;   text -> tokens (parser/lexer.rkt) -> tree (parser/parse.rkt) -> ViewDefinition JSON
;;;
;;; Both steps before this module are written by hand. The grammar they read is published as a
;;; brag grammar (parser/grammar.rkt), in LANGUAGE.md and as an ANTLR file (parser/SqlOnFhir.g4);
;;; the tests hold those to the parser, and none of them is loaded to read a text.
;;;
;;; The ViewDefinition is the intermediate form: what the standard defines, what the engine runs
;;; and what other tools read. This module only translates, and checks what is its own to check —
;;; the text's syntax, that every path is FHIRPath, and the few things the grammar cannot say (a
;;; column's name, where a UNION ALL group may stand). Whether the result is a ViewDefinition by
;;; the IG's definition is definition.rkt's `read-view` (sof.rkt asks both).
;;;
;;; Data definitions.
;;; A Tree is a rule's tree: (rule-name part …), each part a Tree or a Tok (parser/lexer.rkt); the
;;;   tokens the grammar cuts (`/`) are not in it, so where a tree BEGINS is asked of the parser's
;;;   table (`start-of`), not of its parts.
;;; A Compiled is (compiled view loc): a ViewDefinition as JSON and where its statement begins.
;;; A problem of the text is raised as an `exn:fail:diagnostic` (fhir/diagnostic) at its token.

(require racket/contract racket/list racket/match racket/string
         "parser/lexer.rkt" "parser/parse.rkt" "library.rkt" "sources.rkt"
         (only-in "sql-text.rkt" sql-parameters sql-words reading-statement?)
         (only-in fhir/diagnostic diagnostic diagnostic? diagnostic-loc diagnostic-message loc loc? loc-position
                  exn:fail:diagnostic exn:fail:diagnostic? exn:fail:diagnostic-diagnostic)
         (only-in fhirpath/parser/parse parse-fhirpath))

(provide
 (struct-out compiled)
 (contract-out
  ;; compile-sof : text [source] -> (Listof Compiled)   every statement of the text as the resource
  ;; it states, with where it begins — and before a statement's Library the ViewDefinitions derived
  ;; for the resources its SQL reads; raises an exn:fail:diagnostic at the first problem.
  ;; #:canonical is where a resource of the file that another reads, and states no url, is said to
  ;; be; #:tables the tables known besides the file's own (a name -> its canonical).
  [compile-sof (->* (string?) (any/c #:canonical string? #:tables (hash/c string? string?)) (listof compiled?))]
  ;; sof->resources : text [source] -> (Listof JSON)   the resources, in the text's order
  [sof->resources (->* (string?) (any/c #:canonical string? #:tables (hash/c string? string?)) (listof hash?))]
  ;; sof->views : text [source] -> (Listof ViewDefinition-JSON)   the ViewDefinitions among them
  [sof->views (->* (string?) (any/c) (listof hash?))]
  ;; compiled-resource : Compiled -> JSON   (`compiled-view` under the name that fits every statement)
  [compiled-resource (-> compiled? hash?)]
  ;; default-canonical : the base a file's resources are said to be at when nothing says otherwise
  [default-canonical string?]
  ;; constant-types : the primitive types a constant may be declared as (DECLARE name type = value)
  [constant-types (listof string?)]
  ;; statement-owned : the elements a view's statement writes itself, which WITH (…) therefore may not
  [statement-owned (listof symbol?)]
  ;; library-owned : the same of a CREATE QUERY or CREATE SQL VIEW statement
  [library-owned (listof symbol?)]))

(struct compiled (view loc) #:transparent)
(define (compiled-resource c) (compiled-view c))
(define default-canonical "http://example.org")

;; ---- text -> tree -------------------------------------------------------------------------------
;; parse : text source -> (values Tree starts toks)   the text's tree, where each of its trees begins
;; (parser/parse.rkt's Parsed); raises a positioned lex or parse diagnostic
(define (parse text source)
  (define toks (tokenize text source))
  (define answer (parse-tokens toks))
  (cond
    [(refused? answer)
     (define-values (message at) (refusal-message toks answer))
     (raise-problem (with-hint (diagnostic 'sql-on-fhir 'parse 'error message (tok-loc at)) toks))]
    [else (values (parsed-tree answer) (parsed-starts answer) toks)]))

;; with-hint : diagnostic (Vectorof Tok) -> diagnostic   a parse error at a word that is a keyword in
;; lower case says so: the commonest mistake of someone who knows SQL
(define (with-hint d toks)
  (define at (and (diagnostic-loc d) (loc-position (diagnostic-loc d))))
  (define t (and at (for/first ([t (in-vector toks)] #:when (= (add1 (tok-start t)) at)) t)))
  (define first-word (and (positive? (vector-length toks)) (vector-ref toks 0)))
  (define (lower-keyword? t) (and t (eq? (tok-type t) 'WORD) (keyword-word? (string-upcase (tok-text t)))))
  (define culprit (cond [(lower-keyword? t) t]
                        [(lower-keyword? first-word) first-word]
                        [else (for/first ([x (in-vector toks)] #:when (lower-keyword? x)) x)]))
  (if (and culprit (or (eq? culprit t) (eq? culprit first-word)))
      (struct-copy diagnostic d
                   [message (format "~a (keywords are written in capitals: `~a`; in lower case `~a` is read as part of a path)"
                                    (diagnostic-message d) (string-upcase (tok-text culprit)) (tok-text culprit))])
      d))

;; ---- problems -----------------------------------------------------------------------------------
(define current-source (make-parameter #f))
;; tok-loc : Tok -> loc
(define (tok-loc t)
  (loc (current-source) (tok-line t) (add1 (tok-column t)) (add1 (tok-start t)) (- (tok-end t) (tok-start t))))
(define (raise-problem d)
  (raise (exn:fail:diagnostic (diagnostic-message d) (current-continuation-marks) d)))
;; problem : Tok format value … -> raises a compile diagnostic at the token
(define (problem t fmt . args)
  (raise-problem (diagnostic 'sql-on-fhir 'compile 'error (apply format fmt args) (tok-loc t))))

;; sub : rule-name (Listof (or/c Tree Tok)) -> Tree | #f   the first part that is that rule's tree
(define (sub name parts)
  (findf (lambda (p) (and (pair? p) (eq? (car p) name))) parts))

;; leaves : Tree -> (Listof Tok)   its tokens, in order
(define (leaves tree)
  (cond [(tok? tree) (list tree)]
        [(pair? tree) (append-map leaves (cdr tree))]
        [else '()]))

;; current-starts : the parser's table for the text being compiled (Tree -> its first Tok)
(define current-starts (make-parameter #f))
;; start-of : Tree -> Tok   the token the tree begins at, cut or kept
(define (start-of tree) (hash-ref (current-starts) tree))

;; ---- tree -> ViewDefinitions --------------------------------------------------------------------
;; A Draft is a statement before the file's other statements have had their say:
;;   (view-draft tree json)                      a view: its ViewDefinition
;;   (library-draft tree n artifact bodies)      a query or SQL view: its Artifact without the
;;                                               dependencies and SQL that reading the file decides,
;;                                               its number in the file, and its Bodies
;; A Body is (body dialect sql toks at): the dialect (#f the default), the SQL as written, the
;;   tokens of a bare text (#f for one in quotes: it is taken as it stands), where it begins.
(struct view-draft (tree json) #:transparent)
(struct library-draft (tree n artifact bodies) #:transparent)
(struct body (dialect sql toks at) #:transparent)

(define (compile-sof text [source #f] #:canonical [base default-canonical] #:tables [known (hash)])
  (parameterize ([current-source (cond [(path? source) (path->string source)] [else source])])
    (define-values (tree starts toks) (parse text (current-source)))
    (parameterize ([current-starts starts])
      (define drafts
        (for/list ([s (in-list (cdr tree))] [n (in-naturals 1)])
          (case (car s)
            [(view) (view-draft s (view-of s toks))]
            [else (library-draft-of s n text)])))
      (linked drafts base known text))))

(define (sof->resources text [source #f] #:canonical [base default-canonical] #:tables [known (hash)])
  (map compiled-view (compile-sof text source #:canonical base #:tables known)))
(define (sof->views text [source #f])
  (filter (lambda (r) (equal? (hash-ref r 'resourceType #f) "ViewDefinition")) (sof->resources text source)))

;; statement-owned : the elements the statement itself writes
(define statement-owned '(resourceType name resource constant select where))

;; view-of : (view …) toks -> ViewDefinition JSON
(define (view-of tree toks)
  (define (part name) (sub name (cdr tree)))
  (define header (part 'header))
  (define query (part 'query))
  (define name (and header (sub 'name (cdr header))))
  (define elements (if (and header (sub 'elements (cdr header))) (elements-of (sub 'elements (cdr header))) '()))
  (define constants (if (part 'declare) (map constant-of (cdr (part 'declare))) '()))
  (match-define (list 'query query-parts ...) query)
  (define items (sub 'items query-parts))
  (define resource (findf tok? query-parts))
  (define conditions (sub 'conditions query-parts))
  (define-values (columns selects unions) (if items (items-of items toks) (values '() '() '())))
  (define select
    (append (if (pair? columns) (list (hasheq 'column columns)) '())
            selects
            (if (pair? unions) (list (hasheq 'unionAll unions)) '())))
  (for/fold ([v (hasheq 'resourceType "ViewDefinition" 'resource (tok-text resource))])
            ([kv (in-list (append elements
                                  (if name (list (cons 'name (name-of name))) '())
                                  (if (pair? constants) (list (cons 'constant constants)) '())
                                  (if (pair? select) (list (cons 'select select)) '())
                                  (if conditions (list (cons 'where (map (lambda (c) (condition-of c toks)) (cdr conditions)))) '())))])
    (hash-set v (car kv) (cdr kv))))

;; name-of : (name Tok) -> string   a word, or a name in backticks (any name: a keyword, say)
(define (name-of tree)
  (define t (cadr tree))
  (if (eq? (tok-type t) 'BACKTICK)
      (or (backtick-value (tok-text t)) (problem t "the name ~a holds an escape there is none of" (tok-text t)))
      (tok-text t)))

;; text-of : Tok -> string   a 'STRING token's string
(define (text-of t)
  (or (string-value (tok-text t))
      (problem t "the string ~a holds an escape there is none of: \\' \\\" \\` \\\\ \\/ \\f \\n \\r \\t \\uXXXX are the escapes" (tok-text t))))

;; ---- WITH ( … ): the view's other elements, as JSON -----------------------------------------------
;; elements-of : (elements (element WORD value) …) [owned] -> (Listof (cons symbol jsexpr))
;; `owned` says, for each element the statement writes itself, how it is written
(define view-owned
  '((name . "CREATE VIEW <name>") (resource . "FROM <Resource>") (constant . "DECLARE") (select . "SELECT")
    (where . "WHERE") (resourceType . "every view is a ViewDefinition")))
(define (elements-of tree [owned view-owned])
  (for/fold ([acc '()] #:result (reverse acc)) ([o (in-list (cdr tree))])
    (match-define (list 'element key value) o)
    (define k (string->symbol (tok-text key)))
    (cond [(assq k owned)
           => (lambda (how) (problem key "`~a` is not written in WITH (…): the statement itself says it (~a)" k (cdr how)))])
    (when (assq k acc) (problem key "`~a` is given twice" k))
    (cons (cons k (value-of value)) acc)))

;; value-of : (value …) -> jsexpr   JSON, a string in either kind of quotes
(define (value-of tree)
  (match tree
    [(list 'value (? tok? t))
     (case (tok-type t)
       [(STRING QUOTED) (text-of t)]
       [(NUMBER) (number-value (tok-text t))]
       [else (match (tok-text t)
               ["true" #t] ["false" #f] ["null" 'null]
               [w (problem t "`~a` is no value: a string is written in quotes ('~a'); true, false and null are the bare words" w w)])])]
    [(list 'value (? tok? sign) (? tok? n))
     (unless (equal? (tok-text sign) "-") (problem sign "`~a` is no value" (tok-text sign)))
     (- (number-value (tok-text n)))]
    [(list 'value (list 'array values ...)) (map value-of values)]
    [(list 'value (list 'object members ...))
     (for/fold ([h (hasheq)]) ([m (in-list members)])
       (match-define (list 'member key value) m)
       (hash-set h (string->symbol (if (eq? (tok-type key) 'WORD) (tok-text key) (text-of key))) (value-of value)))]))

;; ---- DECLARE: constants -------------------------------------------------------------------------
;; constant-types : the primitive types the IG's definition gives a constant's value
;; (tests/language-test.rkt holds the list to the definition)
(define constant-types
  '("base64Binary" "boolean" "canonical" "code" "date" "dateTime" "decimal" "id" "instant" "integer"
    "integer64" "oid" "string" "positiveInt" "time" "unsignedInt" "uri" "url" "uuid"))
(define (value-key type) (string->symbol (string-append "value" (string-upcase (substring type 0 1)) (substring type 1))))

;; constant-of : (constant (name …) [type-WORD] (literal …)) -> {name, value<Type>}
;; Without a type the literal says it: a string is a string, digits an integer, a number with a
;; fraction a decimal, true and false booleans, @… a date, a dateTime or a time.
(define (constant-of tree)
  (match-define (list 'constant name rest ...) tree)
  (define type (findf tok? rest))
  (define literal (sub 'literal rest))
  (when (and type (not (member (tok-text type) constant-types)))
    (problem type "`~a` is no type a constant takes: ~a" (tok-text type) (string-join constant-types ", ")))
  (define-values (inferred value)
    (match literal
      [(list 'literal (? tok? t))
       (case (tok-type t)
         [(STRING) (values "string" (text-of t))]
         [(NUMBER) (values (if (exact-integer? (number-value (tok-text t))) "integer" "decimal") (number-value (tok-text t)))]
         [(ATLIT) (define text (tok-text t))
                  (cond [(regexp-match? #rx"^@T" text) (values "time" (substring text 2))]
                        [(regexp-match? #rx"T" text) (values "dateTime" (substring text 1))]
                        [else (values "date" (substring text 1))])]
         [else (match (tok-text t)
                 ["true" (values "boolean" #t)] ["false" (values "boolean" #f)]
                 [w (problem t "`~a` is no value: a string is written in quotes ('~a')" w w)])])]
      [(list 'literal (? tok? sign) (? tok? n))
       (unless (equal? (tok-text sign) "-") (problem sign "`~a` is no value" (tok-text sign)))
       (define v (- (number-value (tok-text n))))
       (values (if (exact-integer? v) "integer" "decimal") v)]))
  (hasheq 'name (name-of name) (value-key (if type (tok-text type) inferred)) value))

;; ---- SELECT: the items of a select --------------------------------------------------------------
;; items-of : (items (item …) …) toks -> (values columns selects unions)
;; The items in the order written are the columns of the table in that order:
;;   the columns that come first are the select's own `column`;
;;   after them, a (SELECT …) is a nested select, and a further run of columns is a nested select
;;   of those columns alone;
;;   a (SELECT … UNION ALL SELECT …) group is the select's `unionAll`, and comes last.
(define (items-of tree toks)
  (define items (map cadr (cdr tree)))
  (define (column? i) (eq? (car i) 'column))
  (define-values (own rest) (splitf-at items column?))
  (define-values (selects unions)
    (let loop ([rest rest] [selects '()])
      (cond
        [(null? rest) (values (reverse selects) '())]
        [(column? (car rest))
         (define-values (run more) (splitf-at rest column?))
         (loop more (cons (hasheq 'column (map (lambda (c) (column-of c toks)) run)) selects))]
        [(eq? (caar rest) 'nested) (loop (cdr rest) (cons (select-of (cadar rest) toks) selects))]
        [(pair? (cdr rest))
         (problem (start-of (cadr rest))
                  "a UNION ALL group comes last in its SELECT: write what follows before it, or wrap the group as (SELECT (… UNION ALL …))")]
        [else (values (reverse selects) (map (lambda (s) (select-of s toks)) (cdar rest)))])))
  (values (map (lambda (c) (column-of c toks)) own) selects unions))

;; select-of : (select [items] [source]) toks -> a select element
(define (select-of tree toks)
  (define items (sub 'items (cdr tree)))
  (define source (sub 'source (cdr tree)))
  (define-values (columns selects unions) (if items (items-of items toks) (values '() '() '())))
  (define iteration
    (match source
      [#f '()]
      [(list 'source (list 'each path)) (list (cons 'forEach (path-of path toks)))]
      [(list 'source (list 'each path _or _null)) (list (cons 'forEachOrNull (path-of path toks)))]
      [(list 'source (list 'repeat paths ...)) (list (cons 'repeat (map (lambda (p) (path-of p toks)) paths)))]))
  (for/fold ([h (hasheq)]) ([kv (in-list (append iteration
                                                  (if (pair? columns) (list (cons 'column columns)) '())
                                                  (if (pair? selects) (list (cons 'select selects)) '())
                                                  (if (pair? unions) (list (cons 'unionAll unions)) '())))])
    (hash-set h (car kv) (cdr kv))))

;; column-of : (column path [name] option …) toks -> a column
;; Without AS the path is one element's name, and that is the column's name.
(define (column-of tree toks)
  (match-define (list 'column path rest ...) tree)
  (define name (sub 'name rest))
  (define text (path-of path toks))
  (define column-name
    (cond [name (name-of name)]
          [(match path [(list 'path (list 'ptok (? tok? t))) (eq? (tok-type t) 'WORD)] [_ #f]) text]
          [else (problem (start-of path) "this column needs a name: write `~a AS <name>`" text)]))
  (for/fold ([c (hasheq 'path text 'name column-name)]) ([o (in-list rest)] #:unless (eq? (car o) 'name))
    (define-values (key value)
      (match o
        [(list 'type parts ...)
         (values 'type
                 (if (eq? (tok-type (car parts)) 'STRING)
                     (text-of (car parts))
                     (begin (for ([p (in-list parts)] #:when (and (eq? (tok-type p) 'MEMBER) (not (regexp-match? #rx"^[.]" (tok-text p)))))
                              (problem p "`~a` is no part of a type's name: write a type as `dateTime`, `Observation.referenceRange` or a url in quotes" (tok-text p)))
                            (apply string-append (map tok-text parts)))))]
        [(list 'collection _) (values 'collection #t)]
        [(list 'collection _not _) (values 'collection #f)]
        [(list 'description t) (values 'description (text-of t))]
        [(list 'tag n v) (values 'tag (append (hash-ref c 'tag '()) (list (hasheq 'name (text-of n) 'value (text-of v)))))]))
    (when (and (hash-has-key? c key) (not (eq? key 'tag)))
      (problem (start-of o) "this column says its ~a twice" (if (eq? key 'collection) "COLLECTION" (string-upcase (symbol->string key)))))
    (hash-set c key value)))

;; condition-of : (condition path [description]) toks -> a where
(define (condition-of tree toks)
  (match tree
    [(list 'condition path) (hasheq 'path (path-of path toks))]
    [(list 'condition path (list 'description t)) (hasheq 'path (path-of path toks) 'description (text-of t))]))

;; ---- paths --------------------------------------------------------------------------------------
;; path-of : (path …) toks -> string   the path as written, from its first token to its last
;; (comments are no part of it, a line break is one space); in double quotes, the text between them
;; as it is. It is FHIRPath, or the problem is said at the path.
(define (path-of tree toks)
  (define ts (leaves tree))
  (define text
    (match tree
      [(list 'path (? tok? quoted)) (quoted-value (tok-text quoted))]
      [_ (path-text toks (tok-index (car ts)) (tok-index (last ts)))]))
  (with-handlers ([exn:fail:diagnostic?
                   (lambda (e) (problem (car ts) "the path ~s is not FHIRPath: ~a" text
                                        (diagnostic-message (exn:fail:diagnostic-diagnostic e))))])
    (parse-fhirpath text))
  text)

;; ---- CREATE QUERY, CREATE SQL VIEW: a Library of SQL -------------------------------------------------
;; What the IG's package states of such a Library — its type, its profile, the content type of
;; SQL, the kind of a dependency, the readable copy of the text — is library.rkt's, read from the
;; generated modules; here a statement becomes that module's Artifact.
(define library-owned '(resourceType type name parameter relatedArtifact content))
(define (owned-by kind)
  (define create (if (eq? kind 'query) "CREATE QUERY" "CREATE SQL VIEW"))
  `((name . ,(string-append create " <name>"))
    (parameter . ,(if (eq? kind 'query) "CREATE QUERY name (parameter type, …)" "a SQL view takes no parameters"))
    (relatedArtifact . "USING table = 'canonical', or a table the SQL names")
    (content . "AS <the SQL>")
    (type . ,(string-append "every " create " statement is a Library of that type"))
    (resourceType . "the statement is a Library")))

;; library-draft-of : (sql-query …) | (sql-view …), its number in the file, the text -> Draft
(define (library-draft-of tree n text)
  (define kind (if (eq? (car tree) 'sql-query) 'query 'view))
  (define (part name) (sub name (cdr tree)))
  (define name (and (part 'name) (name-of (part 'name))))
  (define elements (if (part 'elements) (elements-of (part 'elements) (owned-by kind)) '()))
  (define params
    (for/fold ([acc '()] #:result (reverse acc)) ([p (in-list (if (part 'parameters) (cdr (part 'parameters)) '()))])
      (match-define (list 'parameter nm type doc ...) p)
      (define pname (name-of nm))
      (unless (sql-name? pname) (problem (cadr nm) "`~a` is no name a parameter takes: the SQL writes it `:name` — letters, digits and _, starting with a letter" pname))
      (when (findf (lambda (q) (equal? (param-name q) pname)) acc) (problem (cadr nm) "the parameter `~a` is declared twice" pname))
      (unless (member (tok-text type) parameter-types)
        (problem type "`~a` is no type of a parameter: ~a" (tok-text type) (string-join parameter-types ", ")))
      (cons (param pname (tok-text type) (and (pair? doc) (text-of (car doc)))) acc)))
  (define deps
    (for/fold ([acc '()] #:result (reverse acc)) ([d (in-list (if (part 'using) (cdr (part 'using)) '()))])
      (match-define (list 'dependency nm canonical doc ...) d)
      (define label (name-of nm))
      (unless (sql-name? label) (problem (cadr nm) "`~a` is no name a table takes in SQL: letters, digits and _, starting with a letter" label))
      (when (findf (lambda (q) (equal? (dep-label q) label)) acc) (problem (cadr nm) "the table `~a` is given twice" label))
      (when (equal? (text-of canonical) "") (problem canonical "a table is named by the canonical of its ViewDefinition or SQL view"))
      (cons (dep label (text-of canonical) (and (pair? doc) (text-of (car doc)))) acc)))
  (define bodies
    (for/fold ([acc '()] #:result (reverse acc)) ([b (in-list (cdr (part 'bodies)))])
      (define-values (dialect-tok sql)
        (match b [(list 'sql _ ...) (values #f b)] [(list 'dialect d sql) (values d sql)]))
      (define dialect (and dialect-tok (text-of dialect-tok)))
      (when dialect
        (unless (regexp-match? #px"^[A-Za-z0-9_.+-]+$" dialect) (problem dialect-tok "~s names no dialect of SQL (~a, …)" dialect (string-join (take known-dialects 3) ", ")))
        (when (findf (lambda (o) (equal? (body-dialect o) dialect)) acc) (problem dialect-tok "the SQL for ~a is given twice" dialect)))
      (define ts (leaves sql))
      (define written
        (match sql
          [(list 'sql (? (lambda (t) (and (tok? t) (eq? (tok-type t) 'QUOTED))) q)) (body dialect (quoted-value (tok-text q)) #f q)]
          [_ (body dialect (substring text (tok-start (car ts)) (tok-end (last ts))) ts (car ts))]))
      (unless (reading-statement? (body-sql written))
        (problem (body-at written) "the SQL is not one statement that reads: it begins SELECT, WITH or VALUES, and nothing follows a `;`"))
      (for ([p (in-list (sql-parameters (body-sql written)))])
        (unless (findf (lambda (q) (equal? (param-name q) p)) params)
          (problem (body-at written)
                   (if (eq? kind 'query)
                       "the SQL reads `:~a`, which is no parameter of the query: declare it — CREATE QUERY ~a (~a string)"
                       "the SQL reads `:~a`: a SQL view takes no parameters (a query does: CREATE QUERY ~a (~a string))")
                   p (or name "name") p)))
      (cons written acc)))
  (library-draft tree n
                 (artifact kind name (for/fold ([h (hasheq)]) ([kv (in-list elements)]) (hash-set h (car kv) (cdr kv))) params deps '())
                 bodies))

;; ---- the file as a whole: which statement reads which --------------------------------------------
;; linked : (Listof Draft) base known text -> (Listof Compiled)
;; A table a statement's SQL names without saying where it is (USING) is found for it:
;;   - `fhir.<Type> alias` is the resources of a type; a ViewDefinition is derived for it, with a
;;     column for each path the SQL reads of the alias (sources.rkt), and stands before the Library;
;;   - the name of a view or SQL view of the same file is that statement;
;;   - a name among the tables the caller knows (#:tables) is that table.
;; A statement another reads is said to be at <base>/<Type>/<name> unless it says its own url.
(define (linked drafts base known text)
  ;; the file's tables: a view's or a SQL view's name -> its draft (the first of a name)
  (define own
    (for/fold ([h (hash)]) ([d (in-list drafts)])
      (define name
        (cond [(view-draft? d) (hash-ref (view-draft-json d) 'name #f)]
              [(eq? (artifact-kind (library-draft-artifact d)) 'view) (artifact-name (library-draft-artifact d))]
              [else #f]))
      (if (and name (sql-name? name) (not (hash-has-key? h name))) (hash-set h name d) h)))
  (define (said-url d)
    (if (view-draft? d) (hash-ref (view-draft-json d) 'url #f) (hash-ref (artifact-elements (library-draft-artifact d)) 'url #f)))
  (define (url-of name d)
    (let ([said (said-url d)])
      (if (string? said) said (format "~a/~a/~a" base (if (view-draft? d) "ViewDefinition" "Library") name))))
  ;; each library's statement, finished: its derived views, its Artifact, the file tables it reads
  (define finished
    (for/hasheq ([d (in-list drafts)] #:when (library-draft? d))
      (values d (finish d own url-of base known text))))
  (define read-by-another
    (for*/fold ([h (hasheq)]) ([f (in-hash-values finished)] [name (in-list (caddr f))])
      (hash-set h (hash-ref own name) name)))
  (append*
   (for/list ([d (in-list drafts)])
     (define at (tok-loc (start-of (if (view-draft? d) (view-draft-tree d) (library-draft-tree d)))))
     (define name (hash-ref read-by-another d #f))
     (cond
       [(view-draft? d)
        (define json (view-draft-json d))
        (list (compiled (if (and name (not (said-url d))) (hash-set json 'url (url-of name d)) json) at))]
       [else
        (match-define (list views a _) (hash-ref finished d))
        (define a* (if (and name (not (said-url d)))
                       (struct-copy artifact a [elements (hash-set (artifact-elements a) 'url (url-of name d))])
                       a))
        (append (for/list ([v (in-list views)]) (compiled v at))
                (list (compiled (artifact->library a*) at)))]))))

;; finish : library Draft, the file's tables, … -> (list derived-views Artifact names-of-file-tables-read)
(define (finish d own url-of base known text)
  (define a (library-draft-artifact d))
  (define bodies (library-draft-bodies d))
  (define said (map dep-label (artifact-deps a)))
  ;; ---- the resources the SQL reads as tables ----
  (define scans
    (for/list ([b (in-list bodies)])
      (if (body-toks b) (scan-sql (body-toks b) (lambda (t message) (problem t "~a" message))) (scan '() '()))))
  ;; one table to an alias, whichever of the statement's texts names it
  (define sources
    (for*/fold ([acc '()] #:result (reverse acc)) ([s (in-list scans)] [src (in-list (scan-sources s))])
      (define earlier (findf (lambda (o) (equal? (source-alias o) (source-alias src))) acc))
      (cond [(not earlier) (cons src acc)]
            [(equal? (source-type earlier) (source-type src)) acc]
            [else (problem (source-tok src) "`~a` is ~a.~a in one of the statement's texts and ~a.~a in another"
                           (source-alias src) schema-word (source-type earlier) schema-word (source-type src))])))
  (define stem
    (let ([name (artifact-name a)])
      (if name
          (let ([plain (regexp-replace* #px"[^A-Za-z0-9_]" name "_")]) (if (regexp-match? #px"^[A-Za-z]" plain) plain (string-append "q_" plain)))
          (format "q~a" (library-draft-n d)))))
  (define (table-of alias) (format "~a_~a" stem alias))
  (define columns                       ; alias -> (Listof (cons path name)), in the order read
    (for/hash ([src (in-list sources)])
      (define alias (source-alias src))
      (define paths
        (for*/list ([b (in-list bodies)] [s (in-value (list-ref scans (index-of bodies b eq?)))] [r (in-list (scan-readings s))]
                    #:when (equal? (reading-alias r) alias))
          (define path (substring text (reading-from r) (reading-to r)))
          (with-handlers ([exn:fail:diagnostic?
                           (lambda (e) (problem (source-tok src) "`~a.~a` reads ~s, which is not FHIRPath: ~a" alias path path
                                                (diagnostic-message (exn:fail:diagnostic-diagnostic e))))])
            (parse-fhirpath path))
          path))
      (values alias (column-names paths))))
  (for ([src (in-list sources)])
    (define label (table-of (source-alias src)))
    ;; (a table the caller knows under that name gives way: it may be this very view, compiled before)
    (when (or (member label said) (hash-has-key? own label))
      (problem (source-tok src) "the table of `~a` would be named `~a`, which names another table here: give it another alias" (source-alias src) label)))
  (define status (let ([s (hash-ref (artifact-elements a) 'status #f)]) (if (string? s) s (hash-ref (default-elements (artifact-kind a)) 'status))))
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
  (define contents
    (for/list ([b (in-list bodies)] [s (in-list scans)])
      (content (body-dialect b)
               (if (and (body-toks b) (pair? (scan-sources s)))
                   (rewritten text (tok-start (car (body-toks b))) (tok-end (last (body-toks b))) s table-of
                              (lambda (alias path) (cdr (assoc path (hash-ref columns alias)))))
                   (body-sql b)))))
  ;; ---- the tables the SQL names besides ----
  (define aliases (map source-alias sources))
  (define words (remove-duplicates (append-map (lambda (b) (sql-words (body-sql b))) bodies)))
  (define-values (found own-read)
    (for/fold ([found '()] [own-read '()] #:result (values (reverse found) (reverse own-read)))
              ([w (in-list words)]
               #:unless (or (member w said) (member w aliases) (equal? w (artifact-name a))))
      (cond [(hash-ref own w #f) => (lambda (other) (values (cons (dep w (url-of w other) #f) found) (cons w own-read)))]
            [(hash-ref known w #f) => (lambda (canonical) (values (cons (dep w canonical #f) found) own-read))]
            [else (values found own-read)])))
  (list views
        (struct-copy artifact a
                     [deps (append (artifact-deps a)
                                   (for/list ([v (in-list views)]) (dep (hash-ref v 'name) (hash-ref v 'url) #f))
                                   found)]
                     [contents contents])
        own-read))

(module+ test
  (require rackunit (only-in fhir/diagnostic loc-line loc-column))
  (define (one text) (car (sof->views text)))
  ;; the smallest view: a bare query
  (check-equal? (one "SELECT id, gender FROM Patient")
                (hasheq 'resourceType "ViewDefinition" 'resource "Patient"
                        'select (list (hasheq 'column (list (hasheq 'path "id" 'name "id") (hasheq 'path "gender" 'name "gender"))))))
  ;; a name, the view's other elements, constants, conditions
  (check-equal? (one (string-append
                      "CREATE VIEW bp WITH (status = 'active', fhirVersion = ['4.0', \"5.0\"], experimental = true,\n"
                      "                     contact = [{name: 'A', telecom: [{system: 'url', value: 'http://x'}]}])\n"
                      "AS DECLARE loinc = 'http://loinc.org', top integer = 3, since date = '2020-01-01', at = @2024-01-31T09:00:00Z, r = -1.5\n"
                      "SELECT getResourceKey() AS id FROM Observation\n"
                      "WHERE code.coding.exists(system = %loinc) DESCRIPTION 'coded in LOINC' AND status = 'final'"))
                (hasheq 'resourceType "ViewDefinition" 'name "bp" 'status "active" 'fhirVersion '("4.0" "5.0") 'experimental #t
                        'contact (list (hasheq 'name "A" 'telecom (list (hasheq 'system "url" 'value "http://x"))))
                        'resource "Observation"
                        'constant (list (hasheq 'name "loinc" 'valueString "http://loinc.org") (hasheq 'name "top" 'valueInteger 3)
                                        (hasheq 'name "since" 'valueDate "2020-01-01") (hasheq 'name "at" 'valueDateTime "2024-01-31T09:00:00Z")
                                        (hasheq 'name "r" 'valueDecimal -1.5))
                        'select (list (hasheq 'column (list (hasheq 'path "getResourceKey()" 'name "id"))))
                        'where (list (hasheq 'path "code.coding.exists(system = %loinc)" 'description "coded in LOINC")
                                     (hasheq 'path "status = 'final'"))))
  ;; the items of a select, in the order written: own columns, nested selects, a run of columns
  ;; after one, the UNION ALL group last
  (define (selects text) (hash-ref (one text) 'select))
  (define (col p [n p]) (hasheq 'path p 'name n))
  (check-equal? (selects "SELECT id, (SELECT family FROM name), gender FROM Patient")
                (list (hasheq 'column (list (col "id")))
                      (hasheq 'forEach "name" 'column (list (col "family")))
                      (hasheq 'column (list (col "gender")))))
  (check-equal? (selects "SELECT (SELECT id, (SELECT system, value FROM telecom OR NULL), (SELECT use), x FROM contact) FROM Patient")
                (list (hasheq 'forEach "contact" 'column (list (col "id"))
                              'select (list (hasheq 'forEachOrNull "telecom" 'column (list (col "system") (col "value")))
                                            (hasheq 'column (list (col "use")))
                                            (hasheq 'column (list (col "x")))))))
  (check-equal? (selects "SELECT id, (SELECT linkId FROM REPEAT item, answer.item) FROM QuestionnaireResponse")
                (list (hasheq 'column (list (col "id"))) (hasheq 'repeat '("item" "answer.item") 'column (list (col "linkId")))))
  (check-equal? (selects "SELECT id, (SELECT value FROM telecom UNION ALL SELECT value FROM contact.telecom) FROM Patient")
                (list (hasheq 'column (list (col "id")))
                      (hasheq 'unionAll (list (hasheq 'forEach "telecom" 'column (list (col "value")))
                                              (hasheq 'forEach "contact.telecom" 'column (list (col "value")))))))
  (check-equal? (selects "SELECT (SELECT id, (SELECT a UNION ALL SELECT a)) FROM Patient")
                (list (hasheq 'column (list (col "id")) 'unionAll (list (hasheq 'column (list (col "a"))) (hasheq 'column (list (col "a")))))))
  (check-equal? (selects "SELECT (SELECT FROM name) FROM Patient") (list (hasheq 'forEach "name")))
  ;; a column: AS (FHIRPath's own `as` stays in the path), a name in backticks, its options
  (check-equal? (selects (string-append "SELECT value as Quantity AS `ALL` TYPE Quantity,\n"
                                        "  name.given AS given COLLECTION DESCRIPTION 'every given name' TAG 'ansi/type' = 'VARCHAR' TAG 'k' = 'v',\n"
                                        "  id NOT COLLECTION TYPE 'http://hl7.org/fhir/StructureDefinition/id' FROM Observation"))
                (list (hasheq 'column (list (hasheq 'path "value as Quantity" 'name "ALL" 'type "Quantity")
                                            (hasheq 'path "name.given" 'name "given" 'collection #t 'description "every given name"
                                                    'tag (list (hasheq 'name "ansi/type" 'value "VARCHAR") (hasheq 'name "k" 'value "v")))
                                            (hasheq 'path "id" 'name "id" 'collection #f 'type "http://hl7.org/fhir/StructureDefinition/id")))))
  ;; a path: as written, comments out, a line break one space; in double quotes, as it is
  (check-equal? (selects "SELECT name.where(use = 'official') -- the legal name\n   .family.first() AS family, \"gender\" AS g FROM Patient")
                (list (hasheq 'column (list (col "name.where(use = 'official') .family.first()" "family") (col "gender" "g")))))
  ;; several statements
  (check-equal? (map (lambda (v) (hash-ref v 'resource)) (sof->views "SELECT id FROM Patient;\n\nCREATE VIEW o AS SELECT id FROM Observation;"))
                '("Patient" "Observation"))
  (check-equal? (sof->views "  -- nothing\n") '())
  ;; where each statement begins
  (check-equal? (map (lambda (c) (loc-line (compiled-loc c))) (compile-sof "SELECT id FROM Patient;\n\nCREATE VIEW o AS SELECT id FROM Observation")) '(1 3))
  ;; ---- problems, each at its place --------------------------------------------------------------
  (define (refusal text)
    (with-handlers ([exn:fail:diagnostic? (lambda (e) (define d (exn:fail:diagnostic-diagnostic e))
                                            (format "~a:~a: ~a" (loc-line (diagnostic-loc d)) (loc-column (diagnostic-loc d)) (diagnostic-message d)))])
      (sof->views text) #f))
  (check-equal? (refusal "SELECT id FROM") "1:11: the statement ends after `FROM`")
  (check-equal? (refusal "SELECT id,\n  name.family\nFROM Patient") "2:3: this column needs a name: write `name.family AS <name>`")
  (check-equal? (refusal "SELECT id, name. AS n FROM Patient") "1:12: the path \"name.\" is not FHIRPath: the expression ends after `.`")
  (check-equal? (refusal "select id from Patient")
                "1:1: unexpected word `select` (keywords are written in capitals: `SELECT`; in lower case `select` is read as part of a path)")
  (check-equal? (refusal "SELECT id FROM Patient where active")
                "1:24: unexpected word `where` (keywords are written in capitals: `WHERE`; in lower case `where` is read as part of a path)")
  (check-equal? (refusal "SELECT (SELECT a UNION ALL SELECT a), id FROM Patient")
                "1:39: a UNION ALL group comes last in its SELECT: write what follows before it, or wrap the group as (SELECT (… UNION ALL …))")
  (check-equal? (refusal "DECLARE n int = 3 SELECT id FROM Patient")
                (string-append "1:11: `int` is no type a constant takes: " (string-join constant-types ", ")))
  (check-equal? (refusal "CREATE VIEW v WITH (resource = 'Patient') AS SELECT id FROM Patient")
                "1:21: `resource` is not written in WITH (…): the statement itself says it (FROM <Resource>)")
  (check-equal? (refusal "CREATE VIEW v WITH (status = active) AS SELECT id FROM Patient")
                "1:30: `active` is no value: a string is written in quotes ('active'); true, false and null are the bare words")
  (check-equal? (refusal "SELECT id TYPE id TYPE string FROM Patient") "1:19: this column says its TYPE twice")
  ;; a problem said at a select that holds no token the tree keeps
  (check-equal? (refusal "SELECT (SELECT UNION ALL SELECT), (SELECT) FROM Patient")
                "1:35: a UNION ALL group comes last in its SELECT: write what follows before it, or wrap the group as (SELECT (… UNION ALL …))")
  (check-equal? (refusal "SELECT id FROM Patient.name") "1:23: unexpected member `.name`"))

(module+ test
  ;; ---- queries and SQL views ----
  (define (artifacts text) (for/list ([r (in-list (sof->resources text))] #:when (sql-library? r)) (library->artifact r)))
  (define (problem-of text)
    (with-handlers ([exn:fail:diagnostic? (lambda (e) (define d (exn:fail:diagnostic-diagnostic e))
                                            (list (loc-line (diagnostic-loc d)) (loc-column (diagnostic-loc d)) (diagnostic-message d)))])
      (sof->resources text) #f))
  (test-case "a query: its name, parameters, tables, elements and SQL, as the Library the IG defines"
    (define q (car (artifacts "CREATE QUERY bp (who string 'the patient', since date)\n  WITH (title = 'BP', status = 'active')\n  USING t = 'http://x/ViewDefinition/t' 'a table'\nAS\nSELECT a,\n  b -- the second\nFROM t WHERE p = :who AND d >= :since")))
    (check-equal? q (artifact 'query "bp" (hasheq 'title "BP" 'status "active")
                              (list (param "who" "string" "the patient") (param "since" "date" #f))
                              (list (dep "t" "http://x/ViewDefinition/t" "a table"))
                              (list (content #f "SELECT a,\n  b -- the second\nFROM t WHERE p = :who AND d >= :since"))))
    ;; a statement that says little is still a SQLQuery by the IG's profile: its type, the profile claimed, a draft
    (define plain (car (sof->resources "CREATE QUERY AS SELECT 1")))
    (check-equal? (hash-ref plain 'status) "draft")
    (check-equal? (library-kind plain) 'query)
    (check-false (hash-has-key? plain 'name))
    (check-equal? (hash-ref (car (sof->resources "CREATE QUERY WITH (status = null, meta = null) AS SELECT 1")) 'status #f) #f))
  (test-case "the SQL is the text as written: to its last token, or between quotes as it is"
    (check-equal? (map content-sql (artifact-contents (car (artifacts "CREATE QUERY AS SELECT 'a;b'  ,  1 -- after\n; SELECT id FROM Patient"))))
                  '("SELECT 'a;b'  ,  1"))
    (check-equal? (artifact-contents (car (artifacts "CREATE SQL VIEW v AS \"-- first\nSELECT \\\"a b\\\", '\\\\' FROM t;\" DIALECT 'postgresql' AS SELECT 2")))
                  (list (content #f "-- first\nSELECT \"a b\", '\\' FROM t;") (content "postgresql" "SELECT 2"))))
  (test-case "a table the SQL names is found: a statement of the file, a table the caller knows"
    (define text "CREATE VIEW patients AS SELECT id FROM Patient;\nCREATE VIEW unused AS SELECT id FROM Patient;\nCREATE SQL VIEW women WITH (url = 'http://w') AS SELECT id FROM patients;\nCREATE QUERY q USING patients = 'http://elsewhere' AS SELECT * FROM women JOIN patients USING (id) JOIN labs USING (id)")
    (define rs (sof->resources text #:canonical "http://clinic.example" #:tables (hash "labs" "http://labs/ViewDefinition/labs")))
    ;; a view another statement reads is said to be somewhere; one nothing reads is as it was written
    (check-equal? (map (lambda (r) (hash-ref r 'url #f)) rs) '("http://clinic.example/ViewDefinition/patients" #f "http://w" #f))
    (check-equal? (artifact-deps (library->artifact (caddr rs))) (list (dep "patients" "http://clinic.example/ViewDefinition/patients" #f)))
    ;; what USING says is not looked for; the rest in the order the SQL names it
    (check-equal? (artifact-deps (library->artifact (cadddr rs)))
                  (list (dep "patients" "http://elsewhere" #f) (dep "women" "http://w" #f) (dep "labs" "http://labs/ViewDefinition/labs" #f)))
    ;; a statement does not read itself, and a query is no table
    (check-equal? (artifact-deps (car (artifacts "CREATE SQL VIEW v AS SELECT 1 AS v; CREATE QUERY q AS SELECT 1; CREATE QUERY r AS SELECT * FROM q"))) '()))
  (test-case "resources as tables: a ViewDefinition derived for each, and SQL over them"
    (define rs (sof->resources "CREATE QUERY sexes WITH (status = 'active') AS\nSELECT p.gender, count(*) AS n, max(p.name.family.first()) AS last\nFROM fhir.Patient p LEFT JOIN fhir.Encounter e ON e.subject.getReferenceKey(Patient) = p.getResourceKey()\nWHERE p.gender IS NOT NULL GROUP BY p.gender"))
    (check-equal? (map (lambda (r) (hash-ref r 'resourceType)) rs) '("ViewDefinition" "ViewDefinition" "Library"))
    (check-equal? (car rs)
                  (hasheq 'resourceType "ViewDefinition" 'name "sexes_p" 'url "http://example.org/ViewDefinition/sexes_p" 'status "active" 'resource "Patient"
                          'select (list (hasheq 'column (list (hasheq 'path "gender" 'name "gender") (hasheq 'path "name.family.first()" 'name "name_family_first")
                                                              (hasheq 'path "getResourceKey()" 'name "getResourceKey"))))))
    (define a (library->artifact (caddr rs)))
    (check-equal? (map dep-label (artifact-deps a)) '("sexes_p" "sexes_e"))
    (check-equal? (content-sql (car (artifact-contents a)))
                  "SELECT p.\"gender\", count(*) AS n, max(p.\"name_family_first\") AS last\nFROM sexes_p p LEFT JOIN sexes_e e ON e.\"subject_getReferenceKey\" = p.\"getResourceKey\"\nWHERE p.\"gender\" IS NOT NULL GROUP BY p.\"gender\"")
    ;; a table nothing is read of has its rows; a statement with no name is known by its number
    (define counted (sof->resources "SELECT id FROM Patient; CREATE QUERY AS SELECT count(*) FROM fhir.Observation"))
    (check-equal? (hash-ref (cadr counted) 'name) "q2_Observation")
    (check-equal? (hash-ref (cadr counted) 'select) (list (hasheq 'column (list (hasheq 'path "getResourceKey()" 'name "id")))))
    (check-equal? (content-sql (car (artifact-contents (library->artifact (caddr counted))))) "SELECT count(*) FROM q2_Observation AS Observation")
    ;; SQL in quotes is taken as it stands
    (check-equal? (length (sof->resources "CREATE QUERY AS \"SELECT p.id FROM fhir.Patient p\"")) 1))
  (test-case "what is wrong is said where it is"
    (check-equal? (problem-of "CREATE QUERY q AS\nSELECT * FROM t WHERE a = :since")
                  '(2 1 "the SQL reads `:since`, which is no parameter of the query: declare it — CREATE QUERY q (since string)"))
    (check-equal? (problem-of "CREATE SQL VIEW v AS SELECT :a") '(1 22 "the SQL reads `:a`: a SQL view takes no parameters (a query does: CREATE QUERY v (a string))"))
    (check-equal? (problem-of "CREATE QUERY q (a text) AS SELECT :a") '(1 19 "`text` is no type of a parameter: string, integer, date, dateTime, boolean, decimal"))
    (check-equal? (problem-of "CREATE QUERY q (a string, a date) AS SELECT :a") '(1 27 "the parameter `a` is declared twice"))
    (check-equal? (problem-of "CREATE QUERY q USING `my table` = 'http://x' AS SELECT 1") '(1 22 "`my table` is no name a table takes in SQL: letters, digits and _, starting with a letter"))
    (check-equal? (problem-of "CREATE QUERY q AS SELECT 1 DIALECT 'duckdb' AS SELECT 2 DIALECT 'duckdb' AS SELECT 3") '(1 65 "the SQL for duckdb is given twice"))
    (check-equal? (problem-of "CREATE QUERY q AS DROP TABLE t") '(1 19 "the SQL is not one statement that reads: it begins SELECT, WITH or VALUES, and nothing follows a `;`"))
    (check-equal? (problem-of "CREATE QUERY q WITH (parameter = []) AS SELECT 1")
                  '(1 22 "`parameter` is not written in WITH (…): the statement itself says it (CREATE QUERY name (parameter type, …))"))
    (check-equal? (car (problem-of "CREATE QUERY q AS SELECT p.id FROM fhir.Patient p JOIN fhir.Patient p ON 1 = 1")) 1)
    (check-equal? (caddr (problem-of "CREATE VIEW q_p AS SELECT id FROM Patient; CREATE QUERY q AS SELECT p.id FROM fhir.Patient p"))
                  "the table of `p` would be named `q_p`, which names another table here: give it another alias")))
