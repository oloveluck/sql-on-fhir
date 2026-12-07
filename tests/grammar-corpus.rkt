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
         (only-in "../parser/antlr.rkt" rule-trees camel)
         (only-in "../decompile.rkt" view->sof))

(provide documented decompiled grown mutants token-soups char-soups
         hand-tokens brag-skeleton)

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

;; brag-skeleton : text -> string | #f   the text's parse by parser/grammar.rkt as the rules' names
;; nested, `(sofFile(view(query(items(item(column(path(ptok))))))))`; #f where the grammar refuses
;; the tokens. The text must lex.
(define (brag-skeleton text)
  (define toks (vector->list (tokenize text)))
  (define (next!) (if (null? toks) (void) (begin0 (let ([t (car toks)]) (token (tok-type t) (tok-text t))) (set! toks (cdr toks)))))
  (define tree (with-handlers ([exn:fail? (lambda (_) #f)]) (g:parse-to-datum next!)))
  (and tree
       (let walk ([t tree])
         (string-append "(" (camel (symbol->string (car t)))
                        (apply string-append (for/list ([c (in-list (cdr t))] #:when (pair? c)) (walk c)))
                        ")"))))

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

;; alternatives : (Listof Node) -> (Listof (Listof Node))   a body cut at its `|`s
(define (alternatives ns)
  (let loop ([ns ns] [current '()] [acc '()])
    (cond [(null? ns) (reverse (cons (reverse current) acc))]
          [(equal? (car ns) "|") (loop (cdr ns) '() (cons (reverse current) acc))]
          [else (loop (cdr ns) (cons (car ns) current) acc)])))

;; sentence : -> (Listof string)   a derivation of the grammar's first rule, as token texts. Past
;; `limit` levels a choice takes what ends soonest: no repetition, nothing optional, the first
;; alternative that names no rule.
(define (sentence [limit 9])
  (define rules (for/hash ([r (in-list (rule-trees))]) (values (car r) (cdr r))))
  (define (rule-name? n) (and (string? n) (hash-has-key? rules n)))
  (define (names-rule? ns) (for/or ([n (in-list ns)]) (or (rule-name? n) (and (pair? n) (names-rule? (filter (lambda (x) (not (symbol? x))) n))))))
  (define (body ns depth)
    (define alts (alternatives ns))
    (define alt (if (> depth limit) (or (findf (lambda (a) (not (names-rule? a))) alts) (car alts)) (pick alts)))
    (append* (for/list ([n (in-list alt)]) (node n depth))))
  (define (node n depth)
    (cond [(rule-name? n) (body (hash-ref rules n) (add1 depth))]
          [(string? n) (cond [(regexp-match #rx"^'(.*)'$" n) => (lambda (m) (list (cadr m)))]
                             [(hash-ref samples n #f) => (lambda (texts) (list (pick texts)))]
                             [else (list n)])]
          [(eq? (car n) 'group) (body (cdr n) depth)]
          [(eq? (car n) 'optional) (if (or (> depth limit) (zero? (random 2))) '() (body (cdr n) depth))]
          [else
           (define least (if (equal? (caddr n) "+") 1 0))
           (define times (if (> depth limit) least (+ least (random 3))))
           (append* (for/list ([_ (in-range times)]) (node (cadr n) depth)))]))
  (body (hash-ref rules "sofFile") 0))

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
