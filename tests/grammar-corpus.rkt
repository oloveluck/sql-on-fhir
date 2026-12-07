#lang racket/base

;;; grammar-corpus.rkt — the texts the grammar's definitions are held to one another over, and
;;; each definition's answer for a text in one compared form.
;;;
;;; The texts (all made with a fixed seed):
;;;   documented   LANGUAGE.md's statements, the refused ones too
;;;   decompiled   the shared suite's and the IG's views as `view->sof` writes them
;;;   grown        sentences derived at random from parser/grammar.rkt's own rules
;;;   mutants      each of those with one token removed, doubled, swapped with the next or replaced
;;;   token-soups  tokens in no order
;;;   char-soups   pieces of tokens in no order (what a lexer is asked, not a parser)
;;;
;;; The answers:
;;;   hand-tokens      the tokenizer the parser uses (parser/lexer.rkt)
;;;   (reference-tokens is parser/lexical.rkt's own)
;;;   brag-skeleton    the brag parser's tree as the rules' names, nested, or #f where it refuses

(require racket/list racket/string racket/file racket/runtime-path json
         (prefix-in g: "../parser/grammar.rkt")
         (only-in brag/support token)
         (only-in fhir/package read-package)
         (only-in fhir/diagnostic exn:fail:diagnostic? exn:fail:diagnostic-diagnostic diagnostic-loc loc-position)
         (only-in sql-on-fhir/target ig-package)
         (only-in "harness.rkt" suite-files)
         "../parser/lexer.rkt"
         (only-in "../parser/antlr.rkt" brag-grammar)
         (only-in "../parser/notation.rkt" prod-name prod-expr uncut camel)
         (only-in "../decompile.rkt" view->sof))

(provide documented decompiled grown mutants token-soups char-soups
         hand-tokens brag-skeleton skeleton-of brag-tokens)

(define-runtime-path document "../LANGUAGE.md")

;; ---- the answers ------------------------------------------------------------------------------------
;; hand-tokens : text -> (Listof (list type text start))   as lexical.rkt's reference-tokens
;; answers: a last (list 'error "" offset) where the text holds what is no token
(define (hand-tokens text)
  (with-handlers ([exn:fail:diagnostic?
                   (lambda (e)
                     (define at (sub1 (loc-position (diagnostic-loc (exn:fail:diagnostic-diagnostic e)))))
                     ;; the tokens before the mistake are the reference's to give: asked of the text
                     ;; up to it, the tokenizer gives them or stops earlier
                     (append (let ([before (hand-tokens (substring text 0 at))])
                               (if (and (pair? before) (eq? (car (last before)) 'error)) (drop-right before 1) before))
                             (list (list 'error "" at))))])
    (for/list ([t (in-vector (tokenize text))])
      (list (tok-type t) (tok-text t) (tok-start t)))))

;; brag-tokens : text -> (-> token)   the text's tokens as a brag parser takes them, one a call
(define (brag-tokens text)
  (define toks (vector->list (tokenize text)))
  (lambda () (if (null? toks) (void) (begin0 (let ([t (car toks)]) (token (tok-type t) (tok-text t))) (set! toks (cdr toks))))))

;; skeleton-of : datum -> string   a parse tree as the rules' names nested,
;; `(sofFile(view(query(items(item(column(path(ptok))))))))`: the tokens left out
(define (skeleton-of tree)
  (string-append "(" (camel (symbol->string (car tree)))
                 (apply string-append (for/list ([c (in-list (cdr tree))] #:when (pair? c)) (skeleton-of c)))
                 ")"))

;; brag-skeleton : text -> string | #f   the text's parse by parser/grammar.rkt as a skeleton; #f
;; where the grammar refuses the tokens. The text must lex.
(define (brag-skeleton text)
  (define tree (with-handlers ([exn:fail? (lambda (_) #f)]) (g:parse-to-datum (brag-tokens text))))
  (and tree (skeleton-of tree)))

;; ---- the texts --------------------------------------------------------------------------------------
;; documented : (Listof string)
(define documented
  (let loop ([lines (file->lines document)] [acc '()])
    (cond [(null? lines) (reverse acc)]
          [(regexp-match? #px"^```sof" (car lines))
           (define-values (body rest) (splitf-at (cdr lines) (lambda (l) (not (equal? l "```")))))
           (loop (if (pair? rest) (cdr rest) '()) (cons (string-join body "\n") acc))]
          [else (loop (cdr lines) acc)])))

;; decompiled : (Listof string)   every view of the suite and the IG that has a text
(define decompiled
  (let ()
    (define-values (_manifest _resources examples) (read-package ig-package))
    (define views
      (append (for*/list ([f (in-list (suite-files))] [t (in-list (hash-ref (call-with-input-file f read-json) 'tests '()))])
                (hash-ref t 'view))
              (for/list ([e (in-list examples)] #:when (equal? (hash-ref (cdr e) 'resourceType #f) "ViewDefinition")) (cdr e))))
    (for*/list ([v (in-list views)]
                [text (in-value (with-handlers ([exn:fail? (lambda (_) #f)]) (view->sof v)))]
                #:when text)
      text)))

;; samples : token type -> (Listof string)   texts of each kind of token; a keyword and a mark are
;; their own text
(define samples
  (hash "WORD" '("a" "name" "Patient" "true" "null" "x1" "_id" "select" "given")
        "MEMBER" '(".b" ".TYPE" "%NULL" ".given" "%c1")
        "NUMBER" '("1" "2.5" "3e2" "10")
        "STRING" '("'s'" "'it\\'s'" "''")
        "QUOTED" '("\"a.b\"" "\"x AS y\"")
        "BACKTICK" '("`n`" "`TYPE`")
        "ATLIT" '("@2020-01-01" "@T10:00" "@2020-01-01T10:00:00Z")
        "SYMBOL" '("+" "-" "|" "<" "." "*" "/" "&" "!" "~" "$" ">" "%" "^" "?")
        "EQ" '("=")))

(define (pick l) (list-ref l (random (length l))))

;; sentence : -> (Listof string)   a derivation of the grammar's first rule, as token texts. Past
;; `limit` levels a choice takes what ends soonest: no repetition, nothing optional, the first
;; alternative that names no rule.
(define (sentence [limit 9])
  (define g (uncut (brag-grammar)))
  (define rules (for/hash ([p (in-list g)]) (values (prod-name p) (prod-expr p))))
  (define (names-rule? e)
    (and (pair? e) (or (eq? (car e) 'rule) (ormap names-rule? (cdr e)))))
  (define (derive e depth)
    (cond [(string? e) (list e)]
          [(symbol? e) (list (cond [(hash-ref samples (symbol->string e) #f) => pick] [else (symbol->string e)]))]
          [else
           (case (car e)
             [(rule) (derive (hash-ref rules (cadr e)) (add1 depth))]
             [(seq) (append* (for/list ([x (in-list (cdr e))]) (derive x depth)))]
             [(alt) (derive (if (> depth limit) (or (findf (lambda (a) (not (names-rule? a))) (cdr e)) (cadr e)) (pick (cdr e))) depth)]
             [(opt) (if (or (> depth limit) (zero? (random 2))) '() (derive (cadr e) depth))]
             [else
              (define least (if (eq? (car e) 'plus) 1 0))
              (append* (for/list ([_ (in-range (if (> depth limit) least (+ least (random 3))))]) (derive (cadr e) depth)))])]))
  (derive (list 'rule (prod-name (car g))) 0))

(define (text-of tokens) (string-join tokens " "))

(random-seed 20261207)

;; grown : (Listof string)
(define grown (for/list ([_ (in-range 1500)]) (text-of (sentence))))

;; mutants : (Listof string)   two of each documented, decompiled and grown text that lexes
(define vocabulary (append keywords '("(" ")" "[" "]" "{" "}" "," ":" ";") (append* (hash-values samples))))
(define mutants
  (for*/list ([text (in-list (append documented decompiled grown))]
              [tokens (in-value (with-handlers ([exn:fail? (lambda (_) #f)]) (for/list ([t (in-vector (tokenize text))]) (tok-text t))))]
              #:when (and tokens (pair? tokens))
              [_ (in-range 2)])
    (define i (random (length tokens)))
    (define-values (before from) (split-at tokens i))
    (text-of
     (case (random 4)
       [(0) (append before (cdr from))]
       [(1) (append before (list (car from)) from)]
       [(2) (if (pair? (cdr from)) (append before (list (cadr from) (car from)) (cddr from)) (append before (cdr from)))]
       [else (append before (list (pick vocabulary)) (cdr from))]))))

;; token-soups : (Listof string)
(define token-soups
  (for/list ([_ (in-range 1000)]) (text-of (for/list ([_ (in-range (add1 (random 8)))]) (pick vocabulary)))))

;; char-soups : (Listof string)
(define pieces
  '("a" "B" "_" "1" "9" "." "%" "'" "\"" "`" "\\" "@" "T" ":" "/" "*" "-" " " "\n" "\t" "(" ")" "[" "]" "{" "}" ","
    ";" "=" "+" "e" "E" "#" "é" "SELECT" "AS" "TYPE" "<" ">" "!" "~" "?" "$" "^" "&" "|" "Z" " " "--" "//" "/*" "*/"
    "'x'" "\"y\"" "`z`" "\\'" "1.5" "2e" ".5" "@2020"))
(define char-soups
  (for/list ([_ (in-range 3000)]) (apply string-append (for/list ([_ (in-range (add1 (random 10)))]) (pick pieces)))))
