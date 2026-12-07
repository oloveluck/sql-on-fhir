#lang racket/base

;;; grammar-test.rkt — the grammar is ONE grammar, whichever way it is written, and the parser
;;; in use reads exactly it.
;;;
;;; What runs is written by hand, for speed: the tokenizer (parser/lexer.rkt) and the parser
;;; (parser/parse.rkt). The grammar is PUBLISHED in three notations (parser/notation.rkt) — brag
;;; (parser/grammar.rkt), EBNF (LANGUAGE.md, section 4) and ANTLR 4 (parser/SqlOnFhir.g4) — and
;;; its tokens as data (parser/lexical.rkt), as the ANTLR file's lexer rules and as LANGUAGE.md's
;;; section 3.4. Held here, with no tool beyond Racket:
;;;
;;;   1. each notation's reader undoes its writer — on the grammar itself, and on grammars and
;;;      token rules made at random, so that a transformation is known to lose nothing;
;;;   2. each kept text is exactly what its writer writes for what its reader reads (nothing in
;;;      a file is beyond its notation's reach, and nothing is laid out by hand);
;;;   3. the three texts are the same Grammar, cuts aside (a cut is brag's word for a token the
;;;      tree leaves out: it changes no sentence); the ANTLR file's lexer rules, read back, are
;;;      lexical.rkt's rules, and so are the lines LANGUAGE.md prints;
;;;   4. each is a transformation of each: from any one text the other two are written, and are
;;;      the kept ones;
;;;   5. THE PARSER IN USE IS THE PUBLISHED GRAMMAR'S: for every text of the corpus, and for
;;;      every sequence of up to three tokens, the parser brag builds from parser/grammar.rkt
;;;      gives the tree the hand-written parser gives, token for token, or refuses at the token
;;;      it refuses at; and the brag grammar written from the ANTLR file, built as a parser,
;;;      reads and refuses the same texts and nests the rules the same way;
;;;   6. THE TOKENIZER IN USE IS THE PUBLISHED TOKENS': it gives lexical.rkt's tokens over every
;;;      text of tests/grammar-corpus.rkt, and over EVERY text of up to five characters of an
;;;      alphabet that holds each kind of character the rules tell apart.
;;;
;;; tests/antlr-test.rkt asks ANTLR itself, where the tool is at hand.

(require rackunit racket/list racket/string racket/file racket/runtime-path
         "../parser/notation.rkt" "../parser/antlr.rkt" "../parser/lexical.rkt" "grammar-corpus.rkt"
         (only-in "../parser/lexer.rkt" keywords))

(define-runtime-path document "../LANGUAGE.md")

;; block : string -> (Listof string)   the lines of the document's fenced block of that kind
(define (block tag)
  (define from (member (string-append "```" tag) (file->lines document)))
  (unless from (error 'block "LANGUAGE.md has no ```~a block" tag))
  (for/list ([l (in-list (cdr from))] #:break (equal? l "```")) l))

(define brag-text (file->string grammar-file))
(define antlr-text (file->string antlr-file))
(define ebnf-lines (block "ebnf"))

(define grammar (read-brag brag-text))                               ; with its cuts
(define from-ebnf (read-brag (string-join ebnf-lines "\n")))
(define-values (from-antlr antlr-rules antlr-fragments) (read-antlr-grammar antlr-text))

;; without-marks : (Listof Rule) -> (Listof Rule) ; marks : (Listof Rule) -> (Listof string), sorted
(define (without-marks rs) (filter (lambda (r) (not (eq? (rule-kind r) 'mark))) rs))
(define (marks rs) (sort (for/list ([r (in-list rs)] #:when (eq? (rule-kind r) 'mark)) (rule-name r)) string<?))
;; antlr-parser-lines : string -> (Listof string)   an ANTLR text's parser rules, as written
(define (antlr-parser-lines text) (filter (lambda (l) (regexp-match? #rx"^[a-z]" l)) (rule-lines text)))

;; ---- 1. a reader undoes its writer ----------------------------------------------------------------
(test-case "each notation reads back what it writes: the grammar itself"
  (check-equal? (read-brag (string-join (write-brag grammar) "\n")) grammar)
  (check-equal? (read-brag (string-join (write-brag (uncut grammar)) "\n")) (uncut grammar))
  (check-equal? (read-antlr-parser (string-join (write-antlr-parser (uncut grammar)) "\n")) (uncut grammar))
  (let-values ([(read-rules read-fragments) (read-lexer-rules (lexer-rules-text))])
    (check-equal? read-fragments fragments)
    (check-equal? (map rule-name read-rules) (map rule-name (without-marks rules)))
    (check-equal? (map rule-re read-rules) (map rule-re (without-marks rules)))))

;; random-expr : natural boolean -> Expr   an expression as a reader gives one (no seq in a seq, no
;; alt in an alt); with cuts when asked
(define tokens '(WORD NUMBER STRING SELECT FROM AS))
(define (random-expr depth cuts?)
  (define (leaf)
    (define e (case (random 3)
                [(0) (list-ref tokens (random (length tokens)))]
                [(1) (list-ref '("(" ")" "," ";" "'" "\\") (random 6))]
                [else (list 'rule (list-ref '("a" "b-c" "sof-file") (random 3)))]))
    (if (and cuts? (not (pair? e)) (zero? (random 3))) (list 'cut e) e))
  (define (not-a kind) (let loop () (define e (random-expr (sub1 depth) cuts?)) (if (and (pair? e) (eq? (car e) kind)) (loop) e)))
  (if (zero? depth)
      (leaf)
      (case (random 7)
        [(0 1) (cons 'seq (for/list ([_ (in-range (+ 2 (random 2)))]) (not-a 'seq)))]
        [(2) (cons 'alt (for/list ([_ (in-range (+ 2 (random 2)))]) (not-a 'alt)))]
        [(3) (list 'opt (random-expr (sub1 depth) cuts?))]
        [(4) (list 'star (random-expr (sub1 depth) cuts?))]
        [(5) (list 'plus (random-expr (sub1 depth) cuts?))]
        [else (leaf)])))
(define (random-grammar cuts?)
  (for/list ([name (in-list (take '("sof-file" "a" "b-c") (add1 (random 3))))]) (prod name (random-expr (random 5) cuts?))))

(test-case "each notation reads back what it writes: 2,000 grammars made at random"
  (random-seed 20261208)
  (for ([_ (in-range 2000)])
    (define with-cuts (random-grammar #t))
    (define plain (uncut with-cuts))
    (check-equal? (read-brag (string-join (write-brag with-cuts) "\n")) with-cuts)
    (check-equal? (read-antlr-parser (string-join (write-antlr-parser plain) "\n")) plain)
    ;; … and through both: brag -> ANTLR -> brag is the grammar, uncut
    (check-equal? (read-brag (string-join (write-brag (read-antlr-parser (string-join (write-antlr-parser plain) "\n"))) "\n")) plain)))

;; random-re : natural -> Re   a token's expression as the reader gives one
(define (random-re depth)
  (define (item) (case (random 4)
                   [(0) (list-ref (list #\a #\Z #\0 #\\ #\] #\- #\' #\newline #\tab #\space #\^) (random 11))]
                   [(1) (cons #\a #\f)]
                   [(2) (cons #\0 #\9)]
                   [else 'white-space]))
  (define (leaf) (case (random 5)
                   [(0) (list-ref '("a" "--" "'" "\\" "/*" "it's") (random 6))]
                   [(1) (list-ref '(DIGIT LETTER NAME) (random 3))]
                   [(2) (cons 'any (for/list ([_ (in-range (add1 (random 3)))]) (item)))]
                   [(3) (cons 'not (for/list ([_ (in-range (random 3))]) (item)))]
                   [else "x"]))
  (define (not-a kind) (let loop () (define e (random-re (sub1 depth))) (if (and (pair? e) (eq? (car e) kind)) (loop) e)))
  (if (zero? depth)
      (leaf)
      (case (random 6)
        [(0 1) (cons 'seq (for/list ([_ (in-range (+ 2 (random 2)))]) (not-a 'seq)))]
        [(2) (cons 'alt (for/list ([_ (in-range (+ 2 (random 2)))]) (not-a 'alt)))]
        [(3) (list 'opt (random-re (sub1 depth)))]
        [(4) (list 'star (random-re (sub1 depth)))]
        [else (list 'plus (random-re (sub1 depth)))])))

(test-case "a token's rule reads back from ANTLR's notation: 2,000 made at random"
  (random-seed 20261209)
  (for ([_ (in-range 2000)])
    (define re (random-re (random 5)))
    (check-equal? (antlr->re (re->antlr re)) re (re->antlr re))))

;; ---- 2. each kept text is what its writer writes ---------------------------------------------------
(test-case "parser/grammar.rkt, LANGUAGE.md and SqlOnFhir.g4 are each written as their notation's writer writes"
  (check-equal? (rule-lines brag-text) (write-brag grammar))
  (check-equal? ebnf-lines (write-brag from-ebnf))
  (check-equal? (antlr-parser-lines antlr-text) (write-antlr-parser from-antlr))
  (check-equal? antlr-text (antlr-grammar-text) "racket parser/antlr.rkt writes the file")
  (check-true (> (length grammar) 30)))

;; ---- 3. the three texts are one grammar ------------------------------------------------------------
(test-case "the three texts state the same Grammar; only brag has cuts"
  (check-equal? from-ebnf (uncut grammar) "LANGUAGE.md, section 4")
  (check-equal? from-antlr (uncut grammar) "SqlOnFhir.g4")
  (check-equal? from-ebnf from-antlr)
  (check-equal? (uncut from-ebnf) from-ebnf "the document writes no cut")
  (check-false (equal? grammar (uncut grammar)) "the brag grammar has cuts: they are what `uncut` is for"))

(test-case "the tokens are one definition: lexical.rkt, the ANTLR file's lexer rules, LANGUAGE.md's section 3.4"
  (check-equal? (without-marks antlr-rules) (without-marks rules) "names, expressions, order and kind")
  (check-equal? (marks antlr-rules) (marks rules) "the marks are the tokens the parser rules name by their own text")
  (check-equal? antlr-fragments fragments)
  (check-equal? (block "antlr") (lexer-rules-text))
  (let-values ([(document-rules document-fragments) (read-lexer-rules (block "antlr"))])
    (check-equal? document-fragments fragments)
    (check-equal? (map rule-re document-rules) (map rule-re (without-marks rules))))
  ;; the keywords are one list
  (check-equal? keywords keyword-names)
  (check-equal? (for/list ([r (in-list rules)] #:when (eq? (rule-kind r) 'keyword)) (symbol->string (rule-name r))) keywords)
  ;; a mark is matched by no other rule, so its place among the rules decides nothing
  (for* ([m (in-list (marks rules))] [r (in-list (without-marks rules))])
    (check-false (match-end (rule-re r) m 0) (format "~a also matches the mark ~a" (rule-name r) m))))

;; ---- 4. from any one, the other two ----------------------------------------------------------------
(test-case "each text is a transformation of each: from one, the other two are written as kept"
  ;; from brag
  (check-equal? (write-brag (uncut (read-brag brag-text))) ebnf-lines)
  (check-equal? (write-antlr-parser (uncut (read-brag brag-text))) (antlr-parser-lines antlr-text))
  ;; from the document
  (check-equal? (write-antlr-parser from-ebnf) (antlr-parser-lines antlr-text))
  (check-equal? (write-brag from-ebnf) (write-brag (uncut grammar)))
  ;; from the ANTLR file
  (check-equal? (write-brag from-antlr) ebnf-lines)
  (check-equal? (write-brag from-antlr) (write-brag (uncut grammar)))
  ;; … and the ANTLR file's lexer rules written again are the lines it holds
  (define held (member "CREATE           : 'CREATE' ;" (string-split antlr-text "\n")))
  (check-equal? held (lexer-rules-text)))

;; ---- 5. the parser in use is the published grammar's -------------------------------------------------
(define (lexes? text) (not (eq? (car (last (cons '(x) (hand-tokens text)))) 'error)))
(define (refused? outcome) (and (pair? outcome) (eq? (car outcome) 'refused)))

(test-case "the hand-written parser and the parser brag builds from grammar.rkt: the same tree, token for token, or refused at the same token — the corpus"
  (define texts (filter lexes? (append documented decompiled grown mutants token-soups char-soups)))
  (define-values (read refused)
    (for/fold ([read 0] [refused 0]) ([text (in-list texts)])
      (define ours (hand-outcome text))
      (define published (brag-outcome text))
      (unless (equal? ours published)
        (check-equal? (if (refused? ours) ours 'a-tree) (if (refused? published) published 'a-tree) text)
        (check-equal? ours published text))
      (if (refused? ours) (values read (add1 refused)) (values (add1 read) refused))))
  (printf "  the parser in use and the published grammar's: ~a texts, the same tree on ~a, refused at the same token on ~a\n"
          (length texts) read refused)
  ;; LANGUAGE.md, section 10, says these numbers
  (check-equal? (list (length texts) read refused) '(7085 2147 4938)))

(test-case "the hand-written parser and the parser brag builds from grammar.rkt: every sequence of up to three tokens"
  ;; one token of each kind: every keyword, every mark, and a word, a member, a number, a string,
  ;; quoted text, a quoted name, a date literal, a symbol and `=`
  (define kinds (append keywords '("(" ")" "[" "]" "{" "}" "," ":" ";") '("w" ".m" "1" "'s'" "\"q\"" "`b`" "@T10:00" "+" "=")))
  (define-values (texts read)
    (let each ([tokens '()] [left 3])
      (define text (string-join (reverse tokens) " "))
      (define ours (hand-outcome text))
      (define published (brag-outcome text))
      (unless (equal? ours published) (check-equal? ours published text))
      (for/fold ([texts 1] [read (if (refused? ours) 0 1)]) ([k (in-list (if (zero? left) '() kinds))])
        (define-values (more more-read) (each (cons k tokens) (sub1 left)))
        (values (+ texts more) (+ read more-read)))))
  (printf "  every sequence of up to three tokens of ~a kinds (~a texts): the same outcome (~a are statements)\n" (length kinds) texts read)
  (check-equal? texts (for/sum ([n (in-range 0 4)]) (expt (length kinds) n)))
  (check-equal? read 2 "nothing, and SELECT FROM <Resource>"))

;; parser-from : (Listof string) -> (text -> string | #f)   a brag parser built from rule lines, as a
;; function from a text to its skeleton (grammar-corpus.rkt), or #f where it refuses the tokens
(define (parser-from lines)
  (define dir (make-temporary-file "sof-grammar-~a" 'directory))
  (define file (build-path dir "from-antlr.rkt"))
  (display-to-file (string-append "#lang brag\n" (string-join lines "\n") "\n") file)
  (define parse-to-datum (dynamic-require file 'parse-to-datum))
  (delete-directory/files dir)
  (lambda (text)
    (define tree (with-handlers ([exn:fail? (lambda (_) #f)]) (parse-to-datum (brag-tokens text))))
    (and tree (skeleton-of tree))))

(test-case "the brag grammar written from SqlOnFhir.g4, built as a parser, is the parser in use: the same texts, the same nesting"
  (define rebuilt (parser-from (write-brag from-antlr)))
  (define (every n l) (for/list ([x (in-list l)] [i (in-naturals)] #:when (zero? (modulo i n))) x))
  (define texts (filter lexes? (append documented decompiled (every 6 grown) (every 6 mutants) (every 10 token-soups))))
  (define-values (read refused)
    (for/fold ([read 0] [refused 0]) ([text (in-list texts)])
      (define ours (hand-skeleton text))
      (check-equal? (rebuilt text) ours text)
      (if ours (values (add1 read) refused) (values read (add1 refused)))))
  (printf "  the parser rebuilt from the ANTLR file: ~a texts, ~a read with the rules nested as the parser in use nests them, ~a refused by both\n"
          (length texts) read refused)
  (check-true (> read 400))
  (check-true (> refused 300)))

;; ---- 6. the tokenizer in use gives the published tokens -------------------------------------------------
(test-case "the hand-written tokenizer gives the tokens the lexical rules define: the corpus"
  (define groups (list (cons "documented" documented) (cons "decompiled" decompiled) (cons "grown" grown)
                       (cons "mutants" mutants) (cons "token soups" token-soups) (cons "character soups" char-soups)))
  (define-values (texts refused)
    (for*/fold ([n 0] [refused 0]) ([g (in-list groups)] [text (in-list (cdr g))])
      (define reference (reference-tokens text))
      (check-equal? (hand-tokens text) reference (format "~a: ~s" (car g) text))
      (values (add1 n) (if (and (pair? reference) (eq? (car (last reference)) 'error)) (add1 refused) refused))))
  (printf "  tokens: ~a texts, the tokenizer and the lexical rules agree on each (~a hold text that is no token, at the same place)\n" texts refused)
  (check-true (> texts 8000))
  (check-true (> refused 1000) "the character soups ask about text that is no token"))

(test-case "the hand-written tokenizer gives the tokens the lexical rules define: every short text"
  ;; one character of each kind the rules tell apart: a letter, a digit, the two marks a member
  ;; begins with, each quote, the backslash, `@`, the characters of comments, `e` (an exponent),
  ;; a space, a line break, a mark, and a character of no rule
  (define alphabet (string->list "a1.%'\\@/*-e \n(#"))
  (define count
    (for/sum ([length (in-range 0 6)])
      (let each ([text '()] [left length])
        (cond [(zero? left)
               (define s (list->string text))
               (unless (equal? (hand-tokens s) (reference-tokens s))
                 (check-equal? (hand-tokens s) (reference-tokens s) (format "~s" s)))
               1]
              [else (for/sum ([c (in-list alphabet)]) (each (cons c text) (sub1 left)))]))))
  (printf "  tokens: every text of up to five characters of ~a kinds of character (~a texts): the same tokens\n" (length alphabet) count)
  (check-equal? count (for/sum ([n (in-range 0 6)]) (expt (length alphabet) n))))

(test-case "what the grammar derives, the parser reads; a changed sentence is mostly refused"
  (for ([text (in-list grown)]) (check-true (string? (hand-skeleton text)) text))
  (for ([text (in-list decompiled)]) (check-true (string? (hand-skeleton text)) text))
  (define read (count hand-skeleton mutants))
  (printf "  sentences: ~a derived from the grammar, all read; ~a changed in one token, ~a still read\n" (length grown) (length mutants) read)
  (check-true (< read (quotient (length mutants) 2))))
