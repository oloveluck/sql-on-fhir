#lang racket/base

;;; antlr.rkt — the language's grammar as an ANTLR 4 grammar file (SqlOnFhir.g4), made from its
;;; two definitions: grammar.rkt (brag: how tokens make a statement) and lexical.rkt (what a token
;;; is). The file is generated, never edited: `racket parser/antlr.rkt` writes it, and
;;; tests/grammar-test.rkt fails when the file kept is not what the definitions say.
;;;
;;; A brag rule becomes an ANTLR parser rule by notation alone:
;;;   - a `/` before a token (brag: required in the text, left out of the tree) is dropped;
;;;   - `[x]` (optional) is written `x?`, or `(…)?` when x is several things;
;;;   - a token in double quotes is written in single quotes;
;;;   - a rule's name is written without its hyphens (sof-file -> sofFile), as ANTLR needs;
;;;   - the first rule, the whole file, ends at EOF.
;;; Nothing else differs: the two grammars have the same rules, in the same order, over the same
;;; tokens.

(require racket/list racket/string racket/runtime-path racket/file
         "lexical.rkt")

(provide grammar-rules rule-trees camel rule->antlr antlr-grammar-text antlr-reserved grammar-file antlr-file)

(define-runtime-path grammar-file "grammar.rkt")
(define-runtime-path antlr-file "SqlOnFhir.g4")

;; antlr-reserved : the words an ANTLR grammar file keeps for itself; no rule may take one as its name
;; (a rule named `options` is read as the start of an options block)
(define antlr-reserved
  '("import" "fragment" "lexer" "parser" "grammar" "returns" "locals" "throws" "catch" "finally"
    "mode" "options" "tokens" "channels" "rule"))

;; grammar-rules : -> (Listof (cons name body))   grammar.rkt's rules as written: each `name : body`
(define (grammar-rules)
  (for/list ([l (in-list (file->lines grammar-file))]
             #:when (regexp-match? #px"^[a-z][a-z-]*\\s*:" l))
    (define m (regexp-match #px"^([a-z][a-z-]*)\\s*:\\s*(.*?)\\s*$" l))
    (cons (cadr m) (caddr m))))

;; A Piece of a brag rule's body is a string: a name, a quoted token, or one of ( ) [ ] | * + /
;; pieces : body -> (Listof Piece)
(define (pieces body)
  (regexp-match* #px"\"[^\"]*\"|[A-Za-z][A-Za-z-]*|[()\\[\\]|*+/]" body))

;; camel : name -> name   sof-file -> sofFile
(define (camel name)
  (define parts (string-split name "-"))
  (apply string-append (car parts)
         (for/list ([p (in-list (cdr parts))]) (string-append (string-upcase (substring p 0 1)) (substring p 1)))))

;; A Node of a rule body is a string (a name or a token as ANTLR writes it), (list 'group Node …),
;; (list 'optional Node …), (list 'repeat Node "*"|"+") or "|".
;; nodes : (Listof Piece) -> (Listof Node)   the body as a tree, cuts dropped
(define (nodes ps)
  ;; read : (Listof Piece) closer -> (values (Listof Node) rest)
  (define (read ps closer)
    (let loop ([ps ps] [acc '()])
      (cond
        [(null? ps) (values (reverse acc) '())]
        [(equal? (car ps) closer) (values (reverse acc) (cdr ps))]
        [(equal? (car ps) "/") (loop (cdr ps) acc)]
        [(member (car ps) '("*" "+")) (loop (cdr ps) (cons (list 'repeat (car acc) (car ps)) (cdr acc)))]
        [(equal? (car ps) "(") (let-values ([(inner rest) (read (cdr ps) ")")]) (loop rest (cons (cons 'group inner) acc)))]
        [(equal? (car ps) "[") (let-values ([(inner rest) (read (cdr ps) "]")]) (loop rest (cons (cons 'optional inner) acc)))]
        [(equal? (car ps) "|") (loop (cdr ps) (cons "|" acc))]
        [(regexp-match? #rx"^\"" (car ps)) (loop (cdr ps) (cons (string-append "'" (substring (car ps) 1 (sub1 (string-length (car ps)))) "'") acc))]
        [(regexp-match? #px"^[a-z]" (car ps)) (loop (cdr ps) (cons (camel (car ps)) acc))]
        [else (loop (cdr ps) (cons (car ps) acc))])))
  (define-values (tree _rest) (read ps #f))
  tree)

;; written : (Listof Node) -> string
(define (written ns)
  (define (one n)
    (cond [(string? n) n]
          [(eq? (car n) 'group) (string-append "(" (written (cdr n)) ")")]
          [(eq? (car n) 'optional)
           (if (and (= (length (cdr n)) 1) (string? (cadr n))) (string-append (cadr n) "?") (string-append "(" (written (cdr n)) ")?"))]
          [else (string-append (one (cadr n)) (caddr n))]))
  (string-join (map one ns) " "))

;; rule-trees : -> (Listof (cons name (Listof Node)))   every rule, by its ANTLR name, as a tree (what
;; a generator of sentences walks: tests/grammar-corpus.rkt)
(define (rule-trees)
  (for/list ([r (in-list (grammar-rules))]) (cons (camel (car r)) (nodes (pieces (cdr r))))))

;; rule->antlr : (cons name body) -> (cons name body)   a brag rule as an ANTLR parser rule
(define (rule->antlr r)
  (cons (camel (car r)) (written (nodes (pieces (cdr r))))))

;; antlr-grammar-text : -> string   the whole grammar file
(define (antlr-grammar-text)
  (define parser-rules (map rule->antlr (grammar-rules)))
  (define width (apply max (map (lambda (r) (string-length (car r))) parser-rules)))
  (define (pad name) (string-append name (make-string (- width (string-length name)) #\space)))
  (string-append
   (string-join
    (list
     "/*"
     " * SqlOnFhir.g4 — the SQL on FHIR source language (.sof files), as an ANTLR 4 grammar."
     " *"
     " * GENERATED, do not edit: `racket parser/antlr.rkt` writes it from the language's two"
     " * definitions — parser/grammar.rkt (the parser rules, a brag grammar) and"
     " * parser/lexical.rkt (the lexer rules) — and tests/grammar-test.rkt holds it to them."
     " * LANGUAGE.md says what a statement means."
     " *"
     " * Three things about the tokens:"
     " *  - the keywords are written in capitals; FHIRPath's own words are lower case, so a path"
     " *    and the clauses around it never meet;"
     " *  - MEMBER is a `.` or a `%` and the word directly after it (`code.TYPE`, `%NULL`): one"
     " *    token, so a word in that place is never a keyword;"
     " *  - UNCLOSED_COMMENT is text no rule of the parser takes: a comment that does not end is"
     " *    an error, not a `/` and a `*` of a path."
     " *"
     " * Five things the grammar leaves to the compiler (LANGUAGE.md, section 4): a column"
     " * without AS is one word; a union is the last item of its SELECT; a constant's type is one"
     " * of the primitive types; a bare word among WITH's values is true, false or null, and a"
     " * SYMBOL before a number is `-`; a MEMBER in a column's TYPE begins with `.`."
     " */"
     "grammar SqlOnFhir;"
     ""
     "// ---- parser rules: parser/grammar.rkt, rule for rule ----"
     "")
    "\n")
   "\n"
   (apply string-append
          (for/list ([r (in-list parser-rules)] [i (in-naturals)])
            (format "~a : ~a~a ;\n" (pad (car r)) (cdr r) (if (zero? i) " EOF" ""))))
   "\n// ---- lexer rules: parser/lexical.rkt. The longest match is the token; of two rules that\n"
   "// match the same text, the earlier. The marks ( ) [ ] { } , : ; are tokens by their own text.\n\n"
   (string-join (lexer-rules-text) "\n")
   "\n"))

(module+ main
  (display-to-file (antlr-grammar-text) antlr-file #:exists 'replace)
  (printf "wrote ~a\n" antlr-file))

(module+ test
  (require rackunit)
  (check-equal? (camel "sof-file") "sofFile")
  (check-equal? (rule->antlr '("sof-file" . "(view /\";\")* [view]")) '("sofFile" . "(view ';')* view?"))
  (check-equal? (rule->antlr '("array" . "/\"[\" [value (/\",\" value)*] /\"]\"")) '("array" . "'[' (value (',' value)*)? ']'"))
  (check-equal? (rule->antlr '("group" . "\"(\" inner* \")\" | \"[\" inner* \"]\" | \"{\" inner* \"}\""))
                '("group" . "'(' inner* ')' | '[' inner* ']' | '{' inner* '}'"))
  (check-equal? (rule->antlr '("union" . "/\"(\" select (/UNION /ALL select)+ /\")\"")) '("union" . "'(' select (UNION ALL select)+ ')'"))
  (check-equal? (rule->antlr '("collection" . "[NOT] COLLECTION")) '("collection" . "NOT? COLLECTION"))
  (check-true (pair? (grammar-rules)))
  (for ([r (in-list (map rule->antlr (grammar-rules)))])
    (check-false (member (car r) antlr-reserved) (format "the rule ~a is a word ANTLR keeps" (car r))))
  (check-equal? (car (car (grammar-rules))) "sof-file"))
