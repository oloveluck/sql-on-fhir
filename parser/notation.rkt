#lang racket/base

;;; notation.rkt — one grammar, written three ways, and each way read back.
;;;
;;; The language's grammar is kept in three notations:
;;;   brag      parser/grammar.rkt, which a parser can be built from (the tests build it and hold
;;;             the hand-written parser in use, parse.rkt, to it)
;;;   EBNF      LANGUAGE.md, section 4: the same rules as a person reads them (brag's notation
;;;             without its `/` cuts)
;;;   ANTLR 4   parser/SqlOnFhir.g4, for tools that are not written in Racket
;;; They are meant to be ONE grammar. So there is one abstract form of a grammar here (a Grammar),
;;; a reader and a writer for each notation, and the three texts are held to be the same Grammar
;;; (tests/grammar-test.rkt): each reader undoes its writer, each kept text is what its writer
;;; writes for what its reader reads, and the Grammars read from the three are equal.
;;;
;;; The one thing a notation says that the others cannot is brag's cut, `/`: a token the text
;;; must hold and the parse tree leaves out. A cut changes no sentence of the language, only the
;;; tree (the one parse.rkt makes and compile.rkt is handed); `uncut` drops them, and equality between notations is of the
;;; uncut grammars.
;;;
;;; Data definitions.
;;; A Grammar is a (Listof Prod), the first its start rule.
;;; A Prod is (prod name Expr): name a string as brag writes it (`sof-file`).
;;; An Expr is one of
;;;   symbol                  a token by its name: WORD, SELECT
;;;   string                  a token by its own text: "(" — a punctuation mark
;;;   (list 'rule name)       another rule
;;;   (list 'seq Expr ...)    each in turn (two or more; no seq directly inside a seq)
;;;   (list 'alt Expr ...)    one of them (two or more; no alt directly inside an alt)
;;;   (list 'opt Expr)  (list 'star Expr)  (list 'plus Expr)     at most one, any number, one or more
;;;   (list 'cut Expr)        brag alone: required in the text, left out of the tree
;;; Brackets that only group are not kept: a reader gives the expression inside them, a writer
;;; puts them where the notation needs them.

(require racket/list racket/string)

(provide (struct-out prod)
         read-brag write-brag
         read-antlr-parser write-antlr-parser
         uncut camel decamel
         rule-lines)

(struct prod (name expr) #:transparent)

;; ---- names --------------------------------------------------------------------------------------
;; camel : string -> string   sof-file -> sofFile (ANTLR allows no hyphen in a name)
(define (camel name)
  (define parts (string-split name "-"))
  (apply string-append (car parts)
         (for/list ([p (in-list (cdr parts))]) (string-append (string-upcase (substring p 0 1)) (substring p 1)))))
;; decamel : string -> string   sofFile -> sof-file: the inverse, for names in lower case and hyphens
(define (decamel name)
  (list->string
   (append* (for/list ([c (in-string name)])
              (if (char-upper-case? c) (list #\- (char-downcase c)) (list c))))))

;; ---- reading ------------------------------------------------------------------------------------
;; A Lexeme is a string: a name, a quoted token with its quotes, or one of ( ) [ ] | * + ? /

;; lexemes : string notation -> (Listof Lexeme)
(define (lexemes body notation)
  (define rx (if (eq? notation 'brag)
                 #px"\"[^\"]*\"|[A-Za-z][A-Za-z0-9_-]*|[()\\[\\]|*+/]"
                 #px"'(?:\\\\.|[^'\\\\])*'|[A-Za-z][A-Za-z0-9_]*|[()|*+?]"))
  (define found (regexp-match* rx body))
  (unless (equal? (regexp-replace* #px"\\s+" (apply string-append found) "") (regexp-replace* #px"\\s+" body ""))
    (error 'read-grammar "a rule holds text that is no part of the ~a notation: ~a" notation body))
  found)

;; atom-of : Lexeme notation -> Expr   a name or a quoted token
(define (atom-of lexeme notation)
  (cond [(regexp-match #rx"^\"(.*)\"$" lexeme) => cadr]
        [(regexp-match #rx"^'(.*)'$" lexeme) => (lambda (m) (regexp-replace* #rx"\\\\(.)" (cadr m) "\\1"))]
        [(regexp-match? #px"^[A-Z][A-Z0-9_]*$" lexeme) (string->symbol lexeme)]
        [else (list 'rule (if (eq? notation 'brag) lexeme (decamel lexeme)))]))

;; joined : symbol (Listof Expr) -> Expr   a seq or an alt of the expressions: one alone is itself,
;; one of the same kind inside is spliced in
(define (joined kind es)
  (define flat (append* (for/list ([e (in-list es)]) (if (and (pair? e) (eq? (car e) kind)) (cdr e) (list e)))))
  (if (null? (cdr flat)) (car flat) (cons kind flat)))

;; read-expr : (Listof Lexeme) notation -> Expr   a rule's body
(define (read-expr ls notation)
  ;; each reader answers (values Expr rest)
  (define (alternatives ls closer)
    (let loop ([ls ls] [acc '()])
      (define-values (e rest) (sequence ls))
      (cond [(and (pair? rest) (equal? (car rest) "|")) (loop (cdr rest) (cons e acc))]
            [(if closer (and (pair? rest) (equal? (car rest) closer)) (null? rest))
             (values (joined 'alt (reverse (cons e acc))) (if closer (cdr rest) rest))]
            [else (error 'read-grammar "unexpected `~a` in a rule" (if (pair? rest) (car rest) "the end"))])))
  (define (sequence ls)
    (let loop ([ls ls] [acc '()])
      (cond [(or (null? ls) (member (car ls) '("|" ")" "]")))
             (when (null? acc) (error 'read-grammar "an empty alternative in a rule"))
             (values (joined 'seq (reverse acc)) ls)]
            [else (define-values (e rest) (item ls)) (loop rest (cons e acc))])))
  (define (item ls)
    (cond [(equal? (car ls) "/") (define-values (e rest) (item (cdr ls))) (values (list 'cut e) rest)]
          [else
           (define-values (e rest)
             (cond [(equal? (car ls) "(") (alternatives (cdr ls) ")")]
                   [(equal? (car ls) "[") (define-values (inner rest) (alternatives (cdr ls) "]")) (values (list 'opt inner) rest)]
                   [else (values (atom-of (car ls) notation) (cdr ls))]))
           (let loop ([e e] [rest rest])
             (cond [(and (pair? rest) (equal? (car rest) "*")) (loop (list 'star e) (cdr rest))]
                   [(and (pair? rest) (equal? (car rest) "+")) (loop (list 'plus e) (cdr rest))]
                   [(and (pair? rest) (equal? (car rest) "?")) (loop (list 'opt e) (cdr rest))]
                   [else (values e rest)]))]))
  (define-values (e _rest) (alternatives ls #f))
  e)

;; rule-lines : string -> (Listof string)   the lines of a text that state a rule, `name : body`
;; (a comment, a `#lang` line and an empty line state none)
(define (rule-lines text)
  (for/list ([l (in-list (string-split text "\n"))] #:when (regexp-match? #px"^[A-Za-z][A-Za-z0-9_-]*\\s*:" l)) l))

;; read-brag : string -> Grammar   the rules of a text in brag's notation — parser/grammar.rkt, or
;; LANGUAGE.md's block, which is that notation with no cut
(define (read-brag text)
  (for/list ([l (in-list (rule-lines text))])
    (define m (regexp-match #px"^([a-z][a-z0-9-]*)\\s*:\\s*(.*?)\\s*$" l))
    (unless m (error 'read-brag "not a rule: ~a" l))
    (prod (cadr m) (read-expr (lexemes (caddr m) 'brag) 'brag))))

;; read-antlr-parser : string -> Grammar   the parser rules of an ANTLR grammar's text (the rules
;; whose names begin in lower case, each `name : body ;` on a line); the first ends with EOF,
;; which is how ANTLR says "the whole text" and is no part of the rule
(define (read-antlr-parser text)
  (define lines (for/list ([l (in-list (rule-lines text))] #:when (regexp-match? #px"^[a-z]" l)) l))
  (for/list ([l (in-list lines)] [i (in-naturals)])
    (define m (regexp-match #px"^([a-z][A-Za-z0-9]*)\\s*:\\s*(.*?)\\s*;\\s*$" l))
    (unless m (error 'read-antlr-parser "not a rule: ~a" l))
    (define ls (lexemes (caddr m) 'antlr))
    (define body
      (cond [(zero? i)
             (unless (and (pair? ls) (equal? (last ls) "EOF")) (error 'read-antlr-parser "the first rule does not end with EOF: ~a" l))
             (drop-right ls 1)]
            [else ls]))
    (prod (decamel (cadr m)) (read-expr body 'antlr))))

;; ---- writing ------------------------------------------------------------------------------------
;; write-expr : Expr notation -> string
(define (write-expr e notation)
  (define brag? (eq? notation 'brag))
  ;; unit : Expr -> string   the expression as one thing a `*`, `+`, `?` or `/` may follow or precede
  (define (unit e)
    (define s (write-expr e notation))
    (if (and (pair? e) (or (memq (car e) '(seq alt star plus cut)) (and (eq? (car e) 'opt) (not brag?))))
        (string-append "(" s ")")
        s))
  (cond [(symbol? e) (symbol->string e)]
        [(string? e) (if brag? (string-append "\"" e "\"") (string-append "'" (regexp-replace* #rx"['\\\\]" e "\\\\&") "'"))]
        [else
         (case (car e)
           [(rule) (if brag? (cadr e) (camel (cadr e)))]
           [(seq) (string-join (for/list ([x (in-list (cdr e))]) (if (and (pair? x) (eq? (car x) 'alt)) (unit x) (write-expr x notation))) " ")]
           [(alt) (string-join (for/list ([x (in-list (cdr e))]) (write-expr x notation)) " | ")]
           [(opt) (if brag? (string-append "[" (write-expr (cadr e) notation) "]") (string-append (unit (cadr e)) "?"))]
           [(star) (string-append (unit (cadr e)) "*")]
           [(plus) (string-append (unit (cadr e)) "+")]
           [(cut) (if brag?
                      (string-append "/" (unit (cadr e)))
                      (error 'write-antlr-parser "ANTLR has no cut: write the grammar `uncut`"))]
           [else (error 'write-expr "not an expression of a grammar: ~s" e)])]))

;; padded : Grammar (string -> string) -> (string -> string)   a rule's name set in the column the
;; longest name of the grammar fills
(define (padded g shown)
  (define width (apply max (map (lambda (p) (string-length (shown (prod-name p)))) g)))
  (lambda (name) (string-append (shown name) (make-string (- width (string-length (shown name))) #\space))))

;; write-brag : Grammar -> (Listof string)   the rules as parser/grammar.rkt holds them, a line each
(define (write-brag g)
  (define name (padded g values))
  (for/list ([p (in-list g)]) (format "~a : ~a" (name (prod-name p)) (write-expr (prod-expr p) 'brag))))

;; write-antlr-parser : Grammar -> (Listof string)   the rules as an ANTLR grammar holds them; the
;; grammar is uncut, and the first rule is given its EOF
(define (write-antlr-parser g)
  (define name (padded g camel))
  (for/list ([p (in-list g)] [i (in-naturals)])
    (format "~a : ~a~a ;" (name (prod-name p)) (write-expr (prod-expr p) 'antlr) (if (zero? i) " EOF" ""))))

;; ---- cuts ---------------------------------------------------------------------------------------
;; uncut : Grammar -> Grammar   the same language with nothing left out of the tree
(define (uncut g)
  (define (plain e)
    (cond [(not (pair? e)) e]
          [(eq? (car e) 'cut) (plain (cadr e))]
          [(eq? (car e) 'rule) e]
          [else (cons (car e) (map plain (cdr e)))]))
  (for/list ([p (in-list g)]) (prod (prod-name p) (plain (prod-expr p)))))

;; ---- tests --------------------------------------------------------------------------------------
(module+ test
  (require rackunit)
  (check-equal? (camel "sof-file") "sofFile")
  (check-equal? (decamel "sofFile") "sof-file")
  (check-equal? (decamel (camel "a-b-c")) "a-b-c")
  ;; a rule in each notation is the same expression
  (define g (read-brag "sof-file : (view /\";\")* [view]\nview : /CREATE [name] (WORD | BACKTICK)+ | /\"(\" view /\")\"\nname : [NOT] WORD\n"))
  (check-equal? g
                (list (prod "sof-file" '(seq (star (seq (rule "view") (cut ";"))) (opt (rule "view"))))
                      (prod "view" '(alt (seq (cut CREATE) (opt (rule "name")) (plus (alt WORD BACKTICK)))
                                         (seq (cut "(") (rule "view") (cut ")"))))
                      (prod "name" '(seq (opt NOT) WORD))))
  (check-equal? (write-brag g)
                '("sof-file : (view /\";\")* [view]" "view     : /CREATE [name] (WORD | BACKTICK)+ | /\"(\" view /\")\"" "name     : [NOT] WORD"))
  (check-equal? (write-antlr-parser (uncut g))
                '("sofFile : (view ';')* view? EOF ;" "view    : CREATE name? (WORD | BACKTICK)+ | '(' view ')' ;" "name    : NOT? WORD ;"))
  (check-equal? (read-antlr-parser (string-join (write-antlr-parser (uncut g)) "\n")) (uncut g))
  (check-equal? (read-brag (string-join (write-brag g) "\n")) g)
  ;; brackets that only group are not kept; a postfix on a postfix, and an optional group, are
  ;; written with the brackets the notation needs
  (check-equal? (read-brag "a : ((WORD)) (WORD WORD)") (list (prod "a" '(seq WORD WORD WORD))))
  (check-equal? (write-antlr-parser (list (prod "a" '(opt (seq WORD (star (opt WORD)))))))
                '("a : (WORD (WORD?)*)? EOF ;"))
  (check-equal? (write-brag (list (prod "a" '(opt (seq WORD (star (opt WORD)))))))
                '("a : [WORD [WORD]*]"))
  (check-equal? (write-antlr-parser (list (prod "a" "'"))) '("a : '\\'' EOF ;"))
  (check-equal? (read-antlr-parser "a : '\\'' EOF ;") (list (prod "a" "'")))
  ;; what a notation cannot say is refused, not dropped
  (check-exn #rx"ANTLR has no cut" (lambda () (write-antlr-parser g)))
  (check-exn #rx"no part of the brag notation" (lambda () (read-brag "a : WORD? WORD")))
  (check-exn #rx"does not end with EOF" (lambda () (read-antlr-parser "a : WORD ;"))))
