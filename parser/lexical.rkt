#lang racket/base

;;; lexical.rkt — the lexical grammar of the SQL on FHIR source language: THE DEFINITION of its
;;; tokens, as data.
;;;
;;; grammar.rkt (brag) publishes how tokens make a statement; this module defines what a token is.
;;; Each token is a regular expression, and a text is cut into tokens as ANTLR cuts one: at each
;;; place the rule that matches the LONGEST text wins, the EARLIER rule when two match the same
;;; text; the text a `skip` rule matches (white space, comments) is no token; a place where no rule
;;; matches is an error. From this one table come
;;;   - `reference-tokens`, the tokens of a text by that definition (lexer.rkt, the tokenizer the
;;;     parser uses, is held to it: tests/grammar-test.rkt);
;;;   - the lexer rules of SqlOnFhir.g4 (antlr.rkt), which ANTLR itself reads the same way;
;;;   - the lexical rules LANGUAGE.md prints.
;;;
;;; Data definitions.
;;; A Re (regular expression) is one of
;;;   string                  that text
;;;   symbol                  the fragment of that name
;;;   (list 'any Item ...)    one character of the set
;;;   (list 'not Item ...)    one character that is not of the set (no item: any character)
;;;   (list 'seq Re ...)      each in turn
;;;   (list 'alt Re ...)      one of them
;;;   (list 'star Re)  (list 'plus Re)  (list 'opt Re)     any number, one or more, at most one
;;; An Item is a character, (cons low high) every character from low to high, or 'white-space
;;; (a character with Unicode's White_Space property).
;;; A Rule is (rule name re kind): kind is 'keyword, 'token, 'mark (a punctuation mark, named by
;;; its own text in a grammar), 'skip, or 'error (text that begins like a token and is none).

(require racket/list racket/string)

(provide (struct-out rule) fragments rules keyword-names
         reference-tokens match-end
         re->antlr lexer-rules-text
         antlr->re read-lexer-rules)

(struct rule (name re kind) #:transparent)

;; ---- the definition ---------------------------------------------------------------------------------
(define keyword-names
  '("CREATE" "VIEW" "WITH" "AS" "DECLARE" "SELECT" "FROM" "REPEAT" "OR" "NULL" "UNION" "ALL"
    "WHERE" "AND" "TYPE" "COLLECTION" "NOT" "DESCRIPTION" "TAG"
    "QUERY" "SQL" "USING" "DIALECT"))

;; fragments : (Listof (cons symbol Re))   parts of tokens, no tokens themselves
(define fragments
  `((DIGIT . (any (#\0 . #\9)))
    (LETTER . (any (#\A . #\Z) (#\a . #\z) #\_))
    (NAME . (seq LETTER (star (alt LETTER DIGIT))))
    ;; what a comment holds before it ends: no `*/`
    (COMMENT_TEXT . (star (alt (not #\*) (seq (plus "*") (not #\* #\/)))))))

;; quoted : char -> Re   text between two of the mark; a backslash keeps the character after it
(define (quoted mark)
  `(seq ,(string mark) (star (alt (seq "\\" (not)) (not ,mark #\\))) ,(string mark)))

;; rules : (Listof Rule)   in order: where two match the same text, the earlier is the token
(define rules
  (append
   (for/list ([m (in-list '("(" ")" "[" "]" "{" "}" "," ":" ";"))]) (rule m m 'mark))
   (for/list ([k (in-list keyword-names)]) (rule (string->symbol k) k 'keyword))
   (list
    (rule 'WORD 'NAME 'token)
    ;; a `.` or a `%` and the word directly after it: an element or a constant of that name,
    ;; never a keyword (`code.TYPE`, `%NULL`)
    (rule 'MEMBER '(seq (any #\. #\%) NAME) 'token)
    (rule 'NUMBER '(seq (plus DIGIT) (opt (seq "." (plus DIGIT))) (opt (seq (any #\e #\E) (opt (any #\+ #\-)) (plus DIGIT)))) 'token)
    (rule 'STRING (quoted #\') 'token)
    (rule 'QUOTED (quoted #\") 'token)
    (rule 'BACKTICK (quoted #\`) 'token)
    ;; a FHIRPath date, dateTime or time literal
    (rule 'ATLIT '(seq "@" (any (#\0 . #\9) #\T) (star (any (#\0 . #\9) #\T #\: #\. #\+ #\- #\Z))) 'token)
    (rule 'EQ "=" 'token)
    (rule 'SYMBOL '(any #\. #\+ #\- #\* #\/ #\| #\& #\~ #\! #\< #\> #\$ #\% #\^ #\?) 'token)
    (rule 'WS '(plus (any white-space)) 'skip)
    (rule 'LINE_COMMENT '(seq (alt "--" "//") (star (not #\newline))) 'skip)
    (rule 'BLOCK_COMMENT '(seq "/*" COMMENT_TEXT (plus "*") "/") 'skip)
    ;; a comment that never ends is no comment and no path: `a /* b` is an error, not `a / * b`
    (rule 'UNCLOSED_COMMENT '(seq "/*" COMMENT_TEXT (star "*")) 'error))))

;; ---- matching ---------------------------------------------------------------------------------------
;; in-item? : char Item -> boolean
(define (in-item? c item)
  (cond [(char? item) (char=? c item)]
        [(pair? item) (char<=? (car item) c (cdr item))]
        [(eq? item 'white-space) (char-whitespace? c)]
        [else #f]))

;; ends : Re string natural -> (Listof natural)   every place a match of the expression that begins
;; at `i` may end, each once
(define (ends re text i)
  (define n (string-length text))
  (cond
    [(string? re) (let ([j (+ i (string-length re))]) (if (and (<= j n) (string=? (substring text i j) re)) (list j) '()))]
    [(symbol? re) (ends (cdr (assq re fragments)) text i)]
    [else
     (case (car re)
       [(any) (if (and (< i n) (ormap (lambda (item) (in-item? (string-ref text i) item)) (cdr re))) (list (add1 i)) '())]
       [(not) (if (and (< i n) (not (ormap (lambda (item) (in-item? (string-ref text i) item)) (cdr re)))) (list (add1 i)) '())]
       [(seq) (for/fold ([at (list i)]) ([r (in-list (cdr re))])
                (remove-duplicates (append-map (lambda (j) (ends r text j)) at)))]
       [(alt) (remove-duplicates (append-map (lambda (r) (ends r text i)) (cdr re)))]
       [(opt) (remove-duplicates (cons i (ends (cadr re) text i)))]
       [(plus) (ends `(seq ,(cadr re) (star ,(cadr re))) text i)]
       [(star)
        ;; every place reached by matching the expression again and again (a match of no text
        ;; reaches nothing new)
        (let loop ([seen (list i)] [frontier (list i)])
          (define next (remove-duplicates
                        (for*/list ([j (in-list frontier)] [k (in-list (ends (cadr re) text j))] #:unless (memv k seen)) k)))
          (if (null? next) seen (loop (append next seen) next)))]
       [else (error 'ends "not a regular expression: ~s" re)])]))

;; match-end : Re string natural -> natural | #f   where the longest match beginning at `i` ends
(define (match-end re text i)
  (define es (ends re text i))
  (and (pair? es) (let ([m (apply max es)]) (and (> m i) m))))

;; reference-tokens : string -> (Listof (list type text start))   the tokens of a text by the
;; definition; a place where no rule matches, or an error rule does, ends the list with
;; (list 'error "" start). `type` is as lexer.rkt names it: a keyword's or token's symbol, a
;; mark's own text.
(define (reference-tokens text)
  (define n (string-length text))
  (let loop ([i 0] [acc '()])
    (cond
      [(>= i n) (reverse acc)]
      [else
       ;; the longest match, the earliest rule among equals
       (define-values (best end)
         (for/fold ([best #f] [end i]) ([r (in-list rules)])
           (define e (match-end (rule-re r) text i))
           (if (and e (> e end)) (values r e) (values best end))))
       (cond [(or (not best) (eq? (rule-kind best) 'error)) (reverse (cons (list 'error "" i) acc))]
             [(eq? (rule-kind best) 'skip) (loop end acc)]
             [else (loop end (cons (list (rule-name best) (substring text i end) i) acc))])])))

;; ---- as ANTLR writes it -----------------------------------------------------------------------------
;; literal : string -> string   'text', as an ANTLR grammar quotes it
(define (literal s)
  (string-append "'" (regexp-replace* #rx"['\\\\]" s "\\\\&") "'"))

;; set-text : (Listof Item) -> string   the inside of [ … ]
(define (set-text items)
  (define (char-text c)
    (case c
      [(#\newline) "\\n"] [(#\return) "\\r"] [(#\tab) "\\t"]
      [(#\\ #\] #\-) (string #\\ c)]
      [else (string c)]))
  (apply string-append
         (for/list ([item (in-list items)])
           (cond [(char? item) (char-text item)]
                 [(pair? item) (string-append (char-text (car item)) "-" (char-text (cdr item)))]
                 [else "\\p{White_Space}"]))))

;; re->antlr : Re -> string
(define (re->antlr re)
  ;; atom : Re -> string   the expression as one unit (in brackets when it is several)
  (define (atom r)
    (define s (re->antlr r))
    (if (and (pair? r) (memq (car r) '(seq alt))) (string-append "(" s ")") s))
  (cond [(string? re) (literal re)]
        [(symbol? re) (symbol->string re)]
        [else
         (case (car re)
           [(any) (string-append "[" (set-text (cdr re)) "]")]
           [(not) (if (null? (cdr re)) "." (string-append "~[" (set-text (cdr re)) "]"))]
           [(seq) (string-join (for/list ([r (in-list (cdr re))]) (if (and (pair? r) (eq? (car r) 'alt)) (atom r) (re->antlr r))) " ")]
           [(alt) (string-join (map re->antlr (cdr re)) " | ")]
           [(star) (string-append (atom (cadr re)) "*")]
           [(plus) (string-append (atom (cadr re)) "+")]
           [(opt) (string-append (atom (cadr re)) "?")]
           [else (error 're->antlr "not a regular expression: ~s" re)])]))

;; lexer-rules-text : -> (Listof string)   the lexer rules as an ANTLR grammar's lines: keywords,
;; tokens, what is skipped, the error rule, the fragments. The marks are not listed: a grammar
;; names them by their own text.
(define (lexer-rules-text)
  (define width (apply max (map (lambda (r) (string-length (format "~a" (rule-name r)))) (filter (lambda (r) (not (eq? (rule-kind r) 'mark))) rules))))
  (define (line name body [tail ""])
    (format "~a : ~a~a ;" (string-append name (make-string (max 0 (- width (string-length name))) #\space)) body tail))
  (append
   (for/list ([r (in-list rules)] #:when (eq? (rule-kind r) 'keyword)) (line (symbol->string (rule-name r)) (re->antlr (rule-re r))))
   (list "")
   (for/list ([r (in-list rules)] #:when (eq? (rule-kind r) 'token)) (line (symbol->string (rule-name r)) (re->antlr (rule-re r))))
   (list "")
   (for/list ([r (in-list rules)] #:when (eq? (rule-kind r) 'skip)) (line (symbol->string (rule-name r)) (re->antlr (rule-re r)) " -> skip"))
   (for/list ([r (in-list rules)] #:when (eq? (rule-kind r) 'error)) (line (symbol->string (rule-name r)) (re->antlr (rule-re r))))
   (list "")
   (for/list ([f (in-list fragments)]) (string-append "fragment " (line (symbol->string (car f)) (re->antlr (cdr f)))))))

;; ---- read back from ANTLR's notation -----------------------------------------------------------------
;; The rules are written for ANTLR by `re->antlr`; these read that notation back, so that the
;; lexer rules of SqlOnFhir.g4 can be held to be THESE rules and not only a text made from them.

;; set-items : string -> (Listof Item)   the inside of [ … ], as `set-text` writes it
(define (set-items text)
  (define n (string-length text))
  ;; one : natural -> (values char next)   the character at `i`, an escape read as what it stands for
  (define (one i)
    (cond [(and (char=? (string-ref text i) #\\) (< (add1 i) n))
           (values (case (string-ref text (add1 i)) [(#\n) #\newline] [(#\r) #\return] [(#\t) #\tab] [else (string-ref text (add1 i))])
                   (+ i 2))]
          [else (values (string-ref text i) (add1 i))]))
  (let loop ([i 0] [acc '()])
    (cond [(>= i n) (reverse acc)]
          [(regexp-match? #rx"^\\\\p{White_Space}" text i) (loop (+ i (string-length "\\p{White_Space}")) (cons 'white-space acc))]
          [else
           (define-values (c j) (one i))
           (cond [(and (< (add1 j) n) (char=? (string-ref text j) #\-))
                  (define-values (high k) (one (add1 j)))
                  (loop k (cons (cons c high) acc))]
                 [else (loop j (cons c acc))])])))

;; antlr->re : string -> Re   an ANTLR lexer rule's body as the regular expression it writes.
;; Brackets that only group are not kept; a seq inside a seq, and an alt inside an alt, are one.
(define (antlr->re text)
  ;; every character of the text is part of a lexeme or white space between two
  (define lexemes
    (for/list ([l (in-list (regexp-match* #px"'(?:\\\\.|[^'\\\\])*'|~?\\[(?:\\\\.|[^\\]\\\\])*\\]|[A-Z_][A-Z0-9_]*|[().|*+?]|\\s+|." text))]
               #:unless (regexp-match? #px"^\\s+$" l))
      (unless (regexp-match? #px"^(?:'.*'|~?\\[.*\\]|[A-Z_][A-Z0-9_]*|[().|*+?])$" l)
        (error 'antlr->re "`~a` is no part of a lexer rule: ~a" l text))
      l))
  (define (joined kind es)
    (define flat (append* (for/list ([e (in-list es)]) (if (and (pair? e) (eq? (car e) kind)) (cdr e) (list e)))))
    (if (null? (cdr flat)) (car flat) (cons kind flat)))
  (define (atom l)
    (cond [(regexp-match #rx"^'(.*)'$" l) => (lambda (m) (regexp-replace* #rx"\\\\(.)" (cadr m) "\\1"))]
          [(regexp-match #rx"^~\\[(.*)\\]$" l) => (lambda (m) (cons 'not (set-items (cadr m))))]
          [(regexp-match #rx"^\\[(.*)\\]$" l) => (lambda (m) (cons 'any (set-items (cadr m))))]
          [(equal? l ".") (list 'not)]
          [else (string->symbol l)]))
  (define (alternatives ls closer)
    (let loop ([ls ls] [acc '()])
      (define-values (e rest) (sequence ls))
      (cond [(and (pair? rest) (equal? (car rest) "|")) (loop (cdr rest) (cons e acc))]
            [(if closer (and (pair? rest) (equal? (car rest) closer)) (null? rest))
             (values (joined 'alt (reverse (cons e acc))) (if closer (cdr rest) rest))]
            [else (error 'antlr->re "unexpected `~a` in ~a" (if (pair? rest) (car rest) "the end") text)])))
  (define (sequence ls)
    (let loop ([ls ls] [acc '()])
      (cond [(or (null? ls) (member (car ls) '("|" ")")))
             (when (null? acc) (error 'antlr->re "an empty alternative in ~a" text))
             (values (joined 'seq (reverse acc)) ls)]
            [else
             (define-values (e rest)
               (if (equal? (car ls) "(") (alternatives (cdr ls) ")") (values (atom (car ls)) (cdr ls))))
             (let post ([e e] [rest rest])
               (cond [(and (pair? rest) (equal? (car rest) "*")) (post (list 'star e) (cdr rest))]
                     [(and (pair? rest) (equal? (car rest) "+")) (post (list 'plus e) (cdr rest))]
                     [(and (pair? rest) (equal? (car rest) "?")) (post (list 'opt e) (cdr rest))]
                     [else (loop rest (cons e acc))]))])))
  (define-values (e _rest) (alternatives lexemes #f))
  e)

;; read-lexer-rules : (Listof string) -> (values (Listof Rule) (Listof (cons symbol Re)))
;; the lexer rules and the fragments an ANTLR grammar's lines state, in order (a line that states
;; neither is passed over). A rule that is `-> skip` is 'skip; one whose text is its own name a
;; 'keyword; any other a 'token — that a token is an error's, and which marks there are, is told
;; by the parser rules that use them or do not (antlr.rkt `read-antlr-grammar`).
(define (read-lexer-rules lines)
  (for/fold ([rules '()] [fragments '()] #:result (values (reverse rules) (reverse fragments)))
            ([l (in-list lines)])
    (define m (regexp-match #px"^(fragment\\s+)?([A-Z_][A-Z0-9_]*)\\s*:\\s*(.*?)(\\s*->\\s*skip)?\\s*;\\s*$" l))
    (cond [(not m) (values rules fragments)]
          [else
           (define name (string->symbol (caddr m)))
           (define re (antlr->re (cadddr m)))
           (cond [(cadr m) (values rules (cons (cons name re) fragments))]
                 [else (values (cons (rule name re (cond [(list-ref m 4) 'skip] [(equal? re (caddr m)) 'keyword] [else 'token])) rules)
                               fragments)])])))

;; ---- tests ------------------------------------------------------------------------------------------
(module+ test
  (require rackunit)
  (define (types s) (map car (reference-tokens s)))
  (define (texts s) (map cadr (reference-tokens s)))
  ;; the longest match; the earlier rule among equals (a keyword before a word of the same letters)
  (check-equal? (types "SELECT gender FROM Patient") '(SELECT WORD FROM WORD))
  (check-equal? (types "SELECTED select") '(WORD WORD))
  (check-equal? (types "a.TYPE %NULL a . TYPE") '(WORD MEMBER MEMBER WORD SYMBOL TYPE))
  (check-equal? (texts "a.TYPE %NULL") '("a" ".TYPE" "%NULL"))
  (check-equal? (types "1 2.5 1e-7 1.x .5 1e") '(NUMBER NUMBER NUMBER NUMBER MEMBER SYMBOL NUMBER NUMBER WORD))
  (check-equal? (types "'it\\'s' \"a \\\" b\" `TYPE` @2024-01-31T09:00:00Z @T09:00 =") '(STRING QUOTED BACKTICK ATLIT ATLIT EQ))
  (check-equal? (types "name.where(use = 'official')[0], {}: ;")
                '(WORD MEMBER "(" WORD EQ STRING ")" "[" NUMBER "]" "," "{" "}" ":" ";"))
  ;; comments and white space are no tokens; a comment's end is its first `*/`
  (check-equal? (texts "a -- one\n b // two\n /* three\n four */ c /**/ d /***/ e /* * / */ f") '("a" "b" "c" "d" "e" "f"))
  (check-equal? (texts "a - b / c -") '("a" "-" "b" "/" "c" "-"))
  ;; no token: a string or a comment that does not end, a character of no rule
  (check-equal? (reference-tokens "a 'b") '((WORD "a" 0) (error "" 2)))
  (check-equal? (reference-tokens "a /* b") '((WORD "a" 0) (error "" 2)))
  (check-equal? (reference-tokens "a # b") '((WORD "a" 0) (error "" 2)))
  (check-equal? (reference-tokens "@x") '((error "" 0)))
  ;; as ANTLR writes the expressions
  (check-equal? (re->antlr (rule-re (findf (lambda (r) (eq? (rule-name r) 'STRING)) rules))) "'\\'' ('\\\\' . | ~['\\\\])* '\\''")
  (check-equal? (re->antlr (rule-re (findf (lambda (r) (eq? (rule-name r) 'NUMBER)) rules))) "DIGIT+ ('.' DIGIT+)? ([eE] [+\\-]? DIGIT+)?")
  (check-equal? (re->antlr '(plus (any white-space))) "[\\p{White_Space}]+")
  (check-equal? (re->antlr (cdr (assq 'COMMENT_TEXT fragments))) "(~[*] | '*'+ ~[*/])*")
  ;; … and read back: every rule and fragment is the expression it was written from
  (for ([r (in-list rules)]) (check-equal? (antlr->re (re->antlr (rule-re r))) (rule-re r) (format "~a" (rule-name r))))
  (for ([f (in-list fragments)]) (check-equal? (antlr->re (re->antlr (cdr f))) (cdr f) (format "~a" (car f))))
  (check-equal? (antlr->re "[\\p{White_Space}a-c\\-\\]\\\\\\n]+") '(plus (any white-space (#\a . #\c) #\- #\] #\\ #\newline)))
  (check-equal? (antlr->re "('a' | 'b') . ~[x]? 'it\\'s'") '(seq (alt "a" "b") (not) (opt (not #\x)) "it's"))
  (check-exn #rx"is no part of a lexer rule" (lambda () (antlr->re "'a' {skip}")))
  ;; the rules' lines read back are the rules: the same names, expressions and order; a mark has
  ;; no line, and an error rule reads as a token until the parser rules say nothing uses it
  (let-values ([(read-rules read-fragments) (read-lexer-rules (lexer-rules-text))])
    (check-equal? read-fragments fragments)
    (check-equal? read-rules
                  (for/list ([r (in-list rules)] #:unless (eq? (rule-kind r) 'mark))
                    (if (eq? (rule-kind r) 'error) (rule (rule-name r) (rule-re r) 'token) r)))))
