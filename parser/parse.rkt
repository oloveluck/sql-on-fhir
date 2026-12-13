#lang racket/base

;;; parse.rkt — THE PARSER of the SQL on FHIR source language: tokens to a tree, by recursive
;;; descent, written by hand.
;;;
;;; The grammar it reads is published three ways — parser/grammar.rkt (brag), LANGUAGE.md's
;;; section 4 (EBNF) and parser/SqlOnFhir.g4 (ANTLR 4) — and none of those is what runs: this
;;; module is. They are held to it (tests/grammar-test.rkt, tests/antlr-test.rkt): the parser brag
;;; builds from grammar.rkt gives, for every text of the corpus, the tree this one gives, token
;;; for token, or refuses at the token this one refuses at; ANTLR's parser nests the rules the
;;; same way and refuses the same texts.
;;;
;;; Each function below is one rule of the grammar, named as the rule is and headed by it as
;;; grammar.rkt writes it. The grammar needs no more than the next token to choose, and in three
;;; places the one after (`(` before SELECT, a constant's type before `=`, FROM before REPEAT), so
;;; the parser never goes back: it takes a token or refuses it, and the token it refuses is the
;;; first that no statement of the language could hold there.
;;;
;;; Data definitions.
;;; A Tree is (rule-name part …), each part a Tree or a Tok (parser/lexer.rkt). It is the tree
;;;   brag makes for the same rule: a token the grammar cuts (`/`) is not in it, and what a
;;;   bracket or a repetition groups is spliced in.
;;; A Parsed is (parsed tree starts): the tree of the rule `sof-file`, and for every Tree in it
;;;   (by identity) the token it begins at — a cut one too, which the tree itself cannot say.
;;; A Refused is (refused at): the index of the token that cannot stand where it does; the number
;;;   of tokens when the text ends where more is needed.

(require racket/contract racket/list "lexer.rkt")

(provide
 (struct-out parsed) (struct-out refused)
 (contract-out
  ;; parse-tokens : (Vectorof Tok) -> Parsed | Refused
  [parse-tokens (-> (vectorof tok?) (or/c parsed? refused?))]
  ;; refusal-message : (Vectorof Tok) Refused -> (values string Tok)   what is wrong, and the
  ;; token it is said at (the last one, when the text ends too soon)
  [refusal-message (-> (vectorof tok?) refused? (values string? tok?))]))

(struct parsed (tree starts) #:transparent)
(struct refused (at) #:transparent)

;; the tokens a path's part may be (the rule `ptok`), a bracket aside
(define path-tokens '(WORD MEMBER NUMBER STRING BACKTICK ATLIT SYMBOL EQ))
;; the tokens a SQL text's part may be (the rule `stok`): every token but `;`, which ends the
;; statement, and DIALECT, which begins another text of it
(define sql-tokens
  '(WORD MEMBER NUMBER STRING QUOTED BACKTICK ATLIT SYMBOL EQ "(" ")" "[" "]" "{" "}" "," ":"
    CREATE VIEW WITH AS DECLARE SELECT FROM REPEAT OR NULL UNION ALL WHERE AND TYPE COLLECTION NOT
    DESCRIPTION TAG QUERY SQL USING))
;; one-of? : a token's type | #f, (Listof type) -> boolean   (the rule `member` below takes that name)
(define (one-of? type types) (and (member type types) #t))
;; closer : an opening bracket -> its closing one
(define (closer open) (cdr (assoc open '(("(" . ")") ("[" . "]") ("{" . "}")))))

(define (parse-tokens toks)
  (define n (vector-length toks))
  (define starts (make-hasheq))
  (let/ec stop
    ;; ---- the cursor: the index of the next token ---------------------------------------------------
    (define i 0)
    ;; next : [how-far] -> a token's type | #f past the end
    (define (next [ahead 0]) (and (< (+ i ahead) n) (tok-type (vector-ref toks (+ i ahead)))))
    (define (at? . types) (one-of? (next) types))
    (define (refuse!) (stop (refused i)))
    ;; take! : type … -> Tok   the next token when it is of one of the types; refuses otherwise
    (define (take! . types)
      (if (one-of? (next) types) (begin0 (vector-ref toks i) (set! i (add1 i))) (refuse!)))
    ;; node : rule-name index (Listof (or/c Tree Tok #f)) -> Tree   the parts that are there
    (define (node name from parts)
      (define tree (cons name (filter values parts)))
      (hash-set! starts tree (vector-ref toks from))
      tree)
    ;; separated : (-> Tree) type -> (Listof Tree)   x (/sep x)*
    (define (separated one sep)
      (let loop ([acc (list (one))])
        (if (at? sep) (begin (take! sep) (loop (cons (one) acc))) (reverse acc))))

    ;; ---- the rules -----------------------------------------------------------------------------------
    ;; sof-file : ((view | sql-view | sql-query) /";")* [view | sql-view | sql-query]
    (define (sof-file)
      (let loop ([statements '()])
        (cond [(= i n) (cons 'sof-file (reverse statements))]
              [else (define s (statement))
                    (unless (= i n) (take! ";"))
                    (loop (cons s statements))])))
    ;; a statement is told by its first two tokens: CREATE QUERY, CREATE SQL, or a view
    (define (statement)
      (cond [(and (at? 'CREATE) (eq? (next 1) 'QUERY)) (sql-query)]
            [(and (at? 'CREATE) (eq? (next 1) 'SQL)) (sql-view)]
            [else (view)]))
    ;; sql-query : /CREATE /QUERY [name] [parameters] [elements] [using] bodies
    (define (sql-query)
      (define from i)
      (take! 'CREATE) (take! 'QUERY)
      (define nm (and (at? 'WORD 'BACKTICK) (name)))
      (define ps (and (at? "(") (parameters)))
      (define els (and (at? 'WITH) (elements)))
      (define us (and (at? 'USING) (using)))
      (node 'sql-query from (list nm ps els us (bodies))))
    ;; sql-view : /CREATE /SQL /VIEW [name] [elements] [using] bodies
    (define (sql-view)
      (define from i)
      (take! 'CREATE) (take! 'SQL) (take! 'VIEW)
      (define nm (and (at? 'WORD 'BACKTICK) (name)))
      (define els (and (at? 'WITH) (elements)))
      (define us (and (at? 'USING) (using)))
      (node 'sql-view from (list nm els us (bodies))))
    ;; parameters : /"(" parameter (/"," parameter)* /")"
    (define (parameters)
      (define from i)
      (take! "(")
      (define all (separated parameter ","))
      (take! ")")
      (node 'parameters from all))
    ;; parameter : name WORD [STRING]
    (define (parameter)
      (define from i)
      (define nm (name))
      (define type (take! 'WORD))
      (node 'parameter from (list nm type (and (at? 'STRING) (take! 'STRING)))))
    ;; using : /USING dependency (/"," dependency)*
    (define (using)
      (define from i)
      (take! 'USING)
      (node 'using from (separated dependency ",")))
    ;; dependency : name /EQ STRING [STRING]
    (define (dependency)
      (define from i)
      (define nm (name))
      (take! 'EQ)
      (define canonical (take! 'STRING))
      (node 'dependency from (list nm canonical (and (at? 'STRING) (take! 'STRING)))))
    ;; bodies : /AS sql dialect* | dialect+
    (define (bodies)
      (define from i)
      (define first (if (at? 'AS) (begin (take! 'AS) (sql)) (dialect)))
      (node 'bodies from (let loop ([acc (list first)]) (if (at? 'DIALECT) (loop (cons (dialect) acc)) (reverse acc)))))
    ;; dialect : /DIALECT STRING /AS sql
    (define (dialect)
      (define from i)
      (take! 'DIALECT)
      (define which (take! 'STRING))
      (take! 'AS)
      (node 'dialect from (list which (sql))))
    ;; sql : QUOTED | (SELECT | WITH | WORD) stok*
    (define (sql)
      (define from i)
      (node 'sql from
            (if (at? 'QUOTED)
                (list (take! 'QUOTED))
                (let loop ([acc (list (take! 'SELECT 'WITH 'WORD))])
                  (if (one-of? (next) sql-tokens) (loop (cons (stok) acc)) (reverse acc))))))
    ;; stok : any token but ";" and DIALECT
    (define (stok)
      (node 'stok i (list (apply take! sql-tokens))))
    ;; view : [header] [declare] query
    (define (view)
      (define from i)
      (define h (and (at? 'CREATE) (header)))
      (define d (and (at? 'DECLARE) (declare)))
      (node 'view from (list h d (query))))
    ;; header : /CREATE /VIEW [name] [elements] /AS
    (define (header)
      (define from i)
      (take! 'CREATE) (take! 'VIEW)
      (define nm (and (at? 'WORD 'BACKTICK) (name)))
      (define els (and (at? 'WITH) (elements)))
      (take! 'AS)
      (node 'header from (list nm els)))
    ;; name : WORD | BACKTICK
    (define (name)
      (node 'name i (list (take! 'WORD 'BACKTICK))))
    ;; elements : /WITH /"(" element (/"," element)* /")"
    (define (elements)
      (define from i)
      (take! 'WITH) (take! "(")
      (define all (separated element ","))
      (take! ")")
      (node 'elements from all))
    ;; element : WORD /EQ value
    (define (element)
      (define from i)
      (define key (take! 'WORD))
      (take! 'EQ)
      (node 'element from (list key (value))))
    ;; value : STRING | QUOTED | NUMBER | SYMBOL NUMBER | WORD | array | object
    (define (value)
      (define from i)
      (node 'value from
            (cond [(at? 'SYMBOL) (define sign (take! 'SYMBOL)) (list sign (take! 'NUMBER))]
                  [(at? "[") (list (array))]
                  [(at? "{") (list (object))]
                  [else (list (take! 'STRING 'QUOTED 'NUMBER 'WORD))])))
    ;; array : /"[" [value (/"," value)*] /"]"
    (define (array)
      (define from i)
      (take! "[")
      (define all (if (at? "]") '() (separated value ",")))
      (take! "]")
      (node 'array from all))
    ;; object : /"{" [member (/"," member)*] /"}"
    (define (object)
      (define from i)
      (take! "{")
      (define all (if (at? "}") '() (separated member ",")))
      (take! "}")
      (node 'object from all))
    ;; member : (WORD | STRING | QUOTED) /":" value
    (define (member)
      (define from i)
      (define key (take! 'WORD 'STRING 'QUOTED))
      (take! ":")
      (node 'member from (list key (value))))
    ;; declare : /DECLARE constant (/"," constant)*
    (define (declare)
      (define from i)
      (take! 'DECLARE)
      (node 'declare from (separated constant ",")))
    ;; constant : name [WORD] /EQ literal
    (define (constant)
      (define from i)
      (define nm (name))
      (define type (and (at? 'WORD) (take! 'WORD)))
      (take! 'EQ)
      (node 'constant from (list nm type (literal))))
    ;; literal : STRING | NUMBER | SYMBOL NUMBER | WORD | ATLIT
    (define (literal)
      (define from i)
      (node 'literal from
            (cond [(at? 'SYMBOL) (define sign (take! 'SYMBOL)) (list sign (take! 'NUMBER))]
                  [else (list (take! 'STRING 'NUMBER 'WORD 'ATLIT))])))
    ;; query : /SELECT [items] /FROM WORD [conditions]
    (define (query)
      (define from i)
      (take! 'SELECT)
      (define its (and (not (at? 'FROM)) (items)))
      (take! 'FROM)
      (define resource (take! 'WORD))
      (node 'query from (list its resource (and (at? 'WHERE) (conditions)))))
    ;; conditions : /WHERE condition (/AND condition)*
    (define (conditions)
      (define from i)
      (take! 'WHERE)
      (node 'conditions from (separated condition 'AND)))
    ;; condition : path [description]
    (define (condition)
      (define from i)
      (define p (path))
      (node 'condition from (list p (and (at? 'DESCRIPTION) (description)))))
    ;; items : item (/"," item)*
    (define (items)
      (node 'items i (separated item ",")))
    ;; item : column | nested | union       a `(` before SELECT begins a select, any other a path
    (define (item)
      (node 'item i (list (if (and (at? "(") (eq? (next 1) 'SELECT)) (nested-or-union) (column)))))
    ;; nested : /"(" select /")"
    ;; union  : /"(" select (/UNION /ALL select)+ /")"
    (define (nested-or-union)
      (define from i)
      (take! "(")
      (define selects
        (let loop ([acc (list (select))])
          (if (at? 'UNION) (begin (take! 'UNION) (take! 'ALL) (loop (cons (select) acc))) (reverse acc))))
      (take! ")")
      (node (if (null? (cdr selects)) 'nested 'union) from selects))
    ;; select : /SELECT [items] [source]
    (define (select)
      (define from i)
      (take! 'SELECT)
      (define its (and (not (at? 'FROM ")" 'UNION)) (items)))
      (node 'select from (list its (and (at? 'FROM) (source)))))
    ;; source : /FROM each | /FROM /REPEAT repeat
    (define (source)
      (define from i)
      (take! 'FROM)
      (node 'source from (list (if (at? 'REPEAT) (begin (take! 'REPEAT) (repeat)) (each)))))
    ;; each : path [OR NULL]
    (define (each)
      (define from i)
      (define p (path))
      (node 'each from (if (at? 'OR) (let ([or (take! 'OR)]) (list p or (take! 'NULL))) (list p))))
    ;; repeat : path (/"," path)*
    (define (repeat)
      (node 'repeat i (separated path ",")))
    ;; column : path [/AS name] (type | collection | description | tag)*
    (define (column)
      (define from i)
      (define p (path))
      (define nm (and (at? 'AS) (begin (take! 'AS) (name))))
      (define options
        (let loop ([acc '()])
          (cond [(at? 'TYPE) (loop (cons (type) acc))]
                [(at? 'NOT 'COLLECTION) (loop (cons (collection) acc))]
                [(at? 'DESCRIPTION) (loop (cons (description) acc))]
                [(at? 'TAG) (loop (cons (tag) acc))]
                [else (reverse acc)])))
      (node 'column from (list* p nm options)))
    ;; type : /TYPE (WORD MEMBER* | STRING)
    (define (type)
      (define from i)
      (take! 'TYPE)
      (node 'type from
            (if (at? 'STRING)
                (list (take! 'STRING))
                (let loop ([acc (list (take! 'WORD))])
                  (if (at? 'MEMBER) (loop (cons (take! 'MEMBER) acc)) (reverse acc))))))
    ;; collection : [NOT] COLLECTION
    (define (collection)
      (define from i)
      (define negation (and (at? 'NOT) (take! 'NOT)))
      (node 'collection from (list negation (take! 'COLLECTION))))
    ;; description : /DESCRIPTION STRING
    (define (description)
      (define from i)
      (take! 'DESCRIPTION)
      (node 'description from (list (take! 'STRING))))
    ;; tag : /TAG STRING /EQ STRING
    (define (tag)
      (define from i)
      (take! 'TAG)
      (define key (take! 'STRING))
      (take! 'EQ)
      (node 'tag from (list key (take! 'STRING))))
    ;; path : ptok+ | QUOTED
    (define (path)
      (define from i)
      (node 'path from
            (if (at? 'QUOTED)
                (list (take! 'QUOTED))
                (let loop ([acc (list (ptok))])
                  (if (or (memq (next) path-tokens) (at? "(" "[" "{")) (loop (cons (ptok) acc)) (reverse acc))))))
    ;; ptok : WORD | MEMBER | NUMBER | STRING | BACKTICK | ATLIT | SYMBOL | EQ | group
    (define (ptok)
      (node 'ptok i (list (if (at? "(" "[" "{") (group) (apply take! path-tokens)))))
    ;; group : "(" inner* ")" | "[" inner* "]" | "{" inner* "}"
    (define (group)
      (define from i)
      (define open (take! "(" "[" "{"))
      (define close (closer (tok-type open)))
      (define inners (let loop ([acc '()]) (if (at? close) (reverse acc) (loop (cons (inner) acc)))))
      (node 'group from (append (list open) inners (list (take! close)))))
    ;; inner : ptok | "," | ":"
    (define (inner)
      (node 'inner i (list (if (at? "," ":") (take! "," ":") (ptok)))))

    (parsed (sof-file) starts)))

;; refusal-message : toks Refused -> (values string Tok)
;; A token that cannot stand where it does is `unexpected`, with the kind of token it is unless
;; it is a keyword or a mark (which say it themselves); a text that ends where more is needed
;; `ends after` its last token.
(define (refusal-message toks r)
  (define at (refused-at r))
  (cond
    [(= at (vector-length toks))
     (define t (vector-ref toks (sub1 at)))
     (values (format "the statement ends after `~a`" (tok-text t)) t)]
    [else
     (define t (vector-ref toks at))
     (values (if (memq (tok-type t) '(WORD MEMBER NUMBER STRING QUOTED BACKTICK ATLIT SYMBOL EQ))
                 (format "unexpected ~a `~a`" (string-downcase (symbol->string (tok-type t))) (tok-text t))
                 (format "unexpected `~a`" (tok-text t)))
             t)]))

(module+ test
  (require rackunit)
  ;; shape : Tree -> datum   the tree with each token as its text
  (define (shape t) (cond [(tok? t) (tok-text t)] [else (cons (car t) (map shape (cdr t)))]))
  (define (tree text) (shape (parsed-tree (parse-tokens (tokenize text)))))
  (define (refusal text)
    (define toks (tokenize text))
    (define r (parse-tokens toks))
    (and (refused? r) (let-values ([(message t) (refusal-message toks r)]) (list message (tok-index t)))))
  ;; nothing, one statement, several; a last `;` or none
  (check-equal? (tree "") '(sof-file))
  (check-equal? (tree "SELECT id FROM Patient")
                '(sof-file (view (query (items (item (column (path (ptok "id"))))) "Patient"))))
  (check-equal? (tree "SELECT FROM A; SELECT FROM B;") '(sof-file (view (query "A")) (view (query "B"))))
  ;; what the grammar cuts is not in the tree; what it keeps is
  (check-equal? (tree "CREATE VIEW v WITH (status = 'draft', n = -1, l = [true, {a: \"b\"}]) AS DECLARE c integer = 3, `d` = @T10:00 SELECT FROM P WHERE a = 1 DESCRIPTION 'x' AND b")
                '(sof-file
                  (view (header (name "v")
                                (elements (element "status" (value "'draft'")) (element "n" (value "-" "1"))
                                          (element "l" (value (array (value "true") (value (object (member "a" (value "\"b\"")))))))))
                        (declare (constant (name "c") "integer" (literal "3")) (constant (name "`d`") (literal "@T10:00")))
                        (query "P" (conditions (condition (path (ptok "a") (ptok "=") (ptok "1")) (description "'x'"))
                                               (condition (path (ptok "b"))))))))
  ;; a `(` before SELECT is a select, one or several; any other is a path's
  (check-equal? (tree "SELECT (SELECT a FROM b OR NULL), (SELECT UNION ALL SELECT FROM REPEAT c, d), (e) AS f FROM P")
                '(sof-file
                  (view (query (items (item (nested (select (items (item (column (path (ptok "a"))))) (source (each (path (ptok "b")) "OR" "NULL")))))
                                      (item (union (select) (select (source (repeat (path (ptok "c")) (path (ptok "d")))))))
                                      (item (column (path (ptok (group "(" (inner (ptok "e")) ")"))) (name "f"))))
                               "P"))))
  ;; a column and what follows its path
  (check-equal? (tree "SELECT \"a b\" AS `n` TYPE x.y NOT COLLECTION TYPE 'u' COLLECTION TAG 'k' = 'v' FROM P")
                '(sof-file
                  (view (query (items (item (column (path "\"a b\"") (name "`n`") (type "x" ".y") (collection "NOT" "COLLECTION")
                                                    (type "'u'") (collection "COLLECTION") (tag "'k'" "'v'"))))
                               "P"))))
  ;; a path: its tokens, brackets nested, a comma and a colon inside them only
  (check-equal? (tree "SELECT a.b(1, 'c')[0] + {x: %y} AS z FROM P")
                '(sof-file
                  (view (query (items (item (column (path (ptok "a") (ptok ".b")
                                                          (ptok (group "(" (inner (ptok "1")) (inner ",") (inner (ptok "'c'")) ")"))
                                                          (ptok (group "[" (inner (ptok "0")) "]"))
                                                          (ptok "+")
                                                          (ptok (group "{" (inner (ptok "x")) (inner ":") (inner (ptok "%y")) "}")))
                                                    (name "z"))))
                               "P"))))
  ;; where each tree begins, a cut token too
  (let* ([toks (tokenize "CREATE VIEW v AS SELECT (SELECT) FROM P")]
         [p (parse-tokens toks)]
         [start (lambda (t) (tok-text (hash-ref (parsed-starts p) t)))])
    (define view (cadr (parsed-tree p)))
    (check-equal? (start view) "CREATE")
    (define query (caddr view))
    (check-equal? (start query) "SELECT")
    (define item (cadr (cadr query)))
    (check-equal? (shape item) '(item (nested (select))))
    (check-equal? (start item) "(")
    (check-equal? (tok-index (hash-ref (parsed-starts p) (cadr (cadr item)))) 6))
  ;; a query and a SQL view: told from a view by the token after CREATE; the SQL a flat run of tokens
  (check-equal? (tree "CREATE QUERY q (a string, `b` date 'when') WITH (status = 'active') USING t = 'http://x' 'a table', u = 'http://y' AS SELECT a AS b FROM t WHERE x = :a; CREATE SQL VIEW v AS select 1; SELECT FROM P")
                '(sof-file
                  (sql-query (name "q")
                             (parameters (parameter (name "a") "string") (parameter (name "`b`") "date" "'when'"))
                             (elements (element "status" (value "'active'")))
                             (using (dependency (name "t") "'http://x'" "'a table'") (dependency (name "u") "'http://y'"))
                             (bodies (sql "SELECT" (stok "a") (stok "AS") (stok "b") (stok "FROM") (stok "t") (stok "WHERE") (stok "x") (stok "=") (stok ":") (stok "a"))))
                  (sql-view (name "v") (bodies (sql "select" (stok "1"))))
                  (view (query "P"))))
  ;; SQL for all and SQL for one database; SQL in quotes; a dialect alone
  (check-equal? (tree "CREATE QUERY AS WITH r AS (SELECT 1) SELECT * FROM r DIALECT 'duckdb' AS \"SELECT 2;\"; CREATE SQL VIEW DIALECT 'x' AS VALUES (1)")
                '(sof-file
                  (sql-query (bodies (sql "WITH" (stok "r") (stok "AS") (stok "(") (stok "SELECT") (stok "1") (stok ")") (stok "SELECT") (stok "*") (stok "FROM") (stok "r"))
                                     (dialect "'duckdb'" (sql "\"SELECT 2;\""))))
                  (sql-view (bodies (dialect "'x'" (sql "VALUES" (stok "(") (stok "1") (stok ")")))))))
  (check-equal? (refusal "CREATE QUERY q AS") '("the statement ends after `AS`" 3))
  (check-equal? (refusal "CREATE QUERY q (a string) SELECT 1") '("unexpected `SELECT`" 7))
  (check-equal? (refusal "CREATE QUERY q (a) AS SELECT 1") '("unexpected `)`" 5))
  (check-equal? (refusal "CREATE SQL q AS SELECT 1") '("unexpected word `q`" 2))
  (check-equal? (refusal "CREATE SQL VIEW v (a string) AS SELECT 1") '("unexpected `(`" 4))
  (check-equal? (refusal "CREATE QUERY q AS (SELECT 1)") '("unexpected `(`" 4))
  (check-equal? (refusal "CREATE QUERY q AS \"SELECT 1\" FROM t") '("unexpected `FROM`" 5))
  (check-equal? (refusal "CREATE QUERY q USING t 'x' AS SELECT 1") '("unexpected string `'x'`" 5))
  (check-equal? (refusal "CREATE QUERY q AS SELECT 1 DIALECT AS SELECT 2") '("unexpected `AS`" 7))
  (check-equal? (refusal "CREATE TABLE t AS SELECT 1") '("unexpected word `TABLE`" 1))
  ;; refusals: the first token no statement could hold there, or the end
  (check-equal? (refusal "SELECT id FROM Patient") #f)
  (check-equal? (refusal "SELECT id FROM") '("the statement ends after `FROM`" 2))
  (check-equal? (refusal "select id from Patient") '("unexpected word `select`" 0))
  (check-equal? (refusal "SELECT id FROM Patient.name") '("unexpected member `.name`" 4))
  (check-equal? (refusal "SELECT id FROM Patient;;") '("unexpected `;`" 5))
  (check-equal? (refusal ";") '("unexpected `;`" 0))
  (check-equal? (refusal "SELECT a, FROM P") '("unexpected `FROM`" 3))
  (check-equal? (refusal "SELECT (a, (SELECT b)) FROM P") '("unexpected `SELECT`" 5))
  (check-equal? (refusal "SELECT (SELECT a UNION SELECT b) FROM P") '("unexpected `SELECT`" 5))
  (check-equal? (refusal "SELECT a[1) FROM P") '("unexpected `)`" 4))
  (check-equal? (refusal "SELECT a FROM b OR c") '("unexpected `OR`" 4))
  (check-equal? (refusal "SELECT (SELECT FROM b OR c) FROM P") '("unexpected word `c`" 6))
  (check-equal? (refusal "SELECT \"a\" b FROM P") '("unexpected word `b`" 2))
  (check-equal? (refusal "DECLARE a b c = 1 SELECT FROM P") '("unexpected word `c`" 3))
  (check-equal? (refusal "CREATE VIEW v WITH (a = ) AS SELECT FROM P") '("unexpected `)`" 7))
  (check-equal? (refusal "SELECT a TAG 'k' 'v' FROM P") '("unexpected string `'v'`" 4))
  (check-equal? (refusal "SELECT a TYPE FROM P") '("unexpected `FROM`" 3))
  (check-equal? (refusal "SELECT a NOT NULL FROM P") '("unexpected `NULL`" 3)))
