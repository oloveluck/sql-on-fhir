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
         "notation.rkt" "lexical.rkt")

(provide brag-grammar antlr-grammar-text read-antlr-grammar antlr-reserved grammar-file antlr-file)

(define-runtime-path grammar-file "grammar.rkt")
(define-runtime-path antlr-file "SqlOnFhir.g4")

;; antlr-reserved : the words an ANTLR grammar file keeps for itself; no rule may take one as its name
;; (a rule named `options` is read as the start of an options block)
(define antlr-reserved
  '("import" "fragment" "lexer" "parser" "grammar" "returns" "locals" "throws" "catch" "finally"
    "mode" "options" "tokens" "channels" "rule"))

;; brag-grammar : -> Grammar   parser/grammar.rkt, read (notation.rkt)
(define (brag-grammar) (read-brag (file->string grammar-file)))

;; read-antlr-grammar : string -> (values Grammar (Listof Rule) (Listof (cons symbol Re)))
;; an ANTLR grammar's text read back into the two definitions it was made from: the parser rules
;; as a Grammar (uncut: ANTLR has no cut), and the lexer rules and fragments of lexical.rkt. What
;; the lexer rules' own lines do not say is told by the parser rules: a token no rule of the
;; parser names is text that is an error (UNCLOSED_COMMENT), and the marks are the tokens the
;; parser names by their own text.
(define (read-antlr-grammar text)
  (define g (read-antlr-parser text))
  (define-values (stated fragments) (read-lexer-rules (string-split text "\n")))
  ;; named : Expr -> (Listof (U symbol string))   the tokens an expression names
  (define (named e)
    (cond [(or (symbol? e) (string? e)) (list e)]
          [(eq? (car e) 'rule) '()]
          [else (append-map named (cdr e))]))
  (define used (remove-duplicates (append-map (lambda (p) (named (prod-expr p))) g)))
  (values g
          (append (for/list ([m (in-list (sort (filter string? used) string<?))]) (rule m m 'mark))
                  (for/list ([r (in-list stated)])
                    (if (and (eq? (rule-kind r) 'token) (not (memq (rule-name r) used)))
                        (rule (rule-name r) (rule-re r) 'error)
                        r)))
          fragments))

;; antlr-grammar-text : -> string   the whole grammar file
(define (antlr-grammar-text)
  (string-append
   (string-join
    (list
     "/*"
     " * SqlOnFhir.g4 — the SQL on FHIR source language (.sof files), as an ANTLR 4 grammar."
     " *"
     " * GENERATED, do not edit: `racket parser/antlr.rkt` writes it from the language's two"
     " * definitions — parser/grammar.rkt (the parser rules, a brag grammar) and"
     " * parser/lexical.rkt (the lexer rules) — and tests/grammar-test.rkt holds it to them."
     " * The tokenizer and the parser this package runs are written by hand (parser/lexer.rkt,"
     " * parser/parse.rkt); the tests hold them to this grammar: the same tokens, the same tree,"
     " * and a refused text refused at the same token. LANGUAGE.md says what a statement means."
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
   (string-join (write-antlr-parser (uncut (brag-grammar))) "\n")
   "\n"
   "\n// ---- lexer rules: parser/lexical.rkt. The longest match is the token; of two rules that\n"
   "// match the same text, the earlier. The marks ( ) [ ] { } , : ; are tokens by their own text.\n\n"
   (string-join (lexer-rules-text) "\n")
   "\n"))

(module+ main
  (display-to-file (antlr-grammar-text) antlr-file #:exists 'replace)
  (printf "wrote ~a\n" antlr-file))

(module+ test
  (require rackunit)
  (define g (brag-grammar))
  (check-equal? (prod-name (car g)) "sof-file")
  (for ([p (in-list g)])
    (check-false (member (camel (prod-name p)) antlr-reserved) (format "the rule ~a is a word ANTLR keeps" (prod-name p)))
    (check-equal? (decamel (camel (prod-name p))) (prod-name p)))
  ;; the file's text read back is the two definitions
  (define-values (parser-rules lexer-rules lexer-fragments) (read-antlr-grammar (antlr-grammar-text)))
  (check-equal? parser-rules (uncut g))
  (check-equal? lexer-fragments fragments)
  (define (marks rs) (sort (for/list ([r (in-list rs)] #:when (eq? (rule-kind r) 'mark)) (rule-name r)) string<?))
  (define (others rs) (filter (lambda (r) (not (eq? (rule-kind r) 'mark))) rs))
  (check-equal? (marks lexer-rules) (marks rules))
  (check-equal? (others lexer-rules) (others rules)))
