#lang racket/base

;;; antlr-test.rkt — parser/SqlOnFhir.g4 given to ANTLR itself.
;;;
;;; Run where the environment variable SQL_ON_FHIR_ANTLR names ANTLR 4's complete jar
;;; (antlr-4.13.2-complete.jar) and `java` and `javac` are on the PATH; otherwise it says so and
;;; checks nothing. It asks three things:
;;;
;;;   the tool reads the grammar with no error and no warning;
;;;   ANTLR's lexer gives, for every text of tests/grammar-corpus.rkt, the tokens parser/lexical.rkt
;;;     defines, and stops being able to at the same place;
;;;   ANTLR's parser and the parser in use (parser/parse.rkt, written by hand) read the same texts
;;;     and refuse the same texts; where they read one, they nest the rules the same way; where
;;;     they refuse one, it is at the same token.
;;;
;;; tests/antlr/Check.java only runs the generated lexer and parser and prints; the comparing is here.

(require rackunit racket/list racket/string racket/file racket/port racket/system racket/runtime-path
         "../parser/antlr.rkt" "../parser/lexical.rkt" "grammar-corpus.rkt")

(define-runtime-path bridge "antlr/Check.java")

(define jar (getenv "SQL_ON_FHIR_ANTLR"))
(define java (find-executable-path "java"))
(define javac (find-executable-path "javac"))

;; run : path string … -> (values exit-code output)   a program run with no JVM chatter, its two
;; outputs as one text
(define (run program . args)
  (define out (open-output-string))
  (define code
    (parameterize ([current-output-port out] [current-error-port out]
                   [current-environment-variables (environment-variables-copy (current-environment-variables))])
      (putenv "JAVA_TOOL_OPTIONS" "")
      (apply system*/exit-code program args)))
  (values code (string-join (filter (lambda (l) (not (regexp-match? #rx"^Picked up " l))) (string-split (get-output-string out) "\n")) "\n")))

;; An Asked is what ANTLR said of one text: (asked lex-error syntax-errors refused-at tree tokens):
;; refused-at the offset of the token its first syntax error is at, 'end, or #f; the tokens as
;; (list type start end)
(struct asked (lex-error syntax-errors refused-at tree tokens))

;; ask : (Listof string) -> (Listof Asked)   ANTLR's lexer and parser over the texts
(define (ask texts)
  (define work (make-temporary-file "sof-antlr-~a" 'directory))
  (dynamic-wind
   void
   (lambda ()
     (define sources (build-path work "texts"))
     (make-directory sources)
     (copy-file antlr-file (build-path work "SqlOnFhir.g4"))
     (copy-file bridge (build-path work "Check.java"))
     (for ([text (in-list texts)] [n (in-naturals)])
       (display-to-file text (build-path sources (format "~a.sof" n))))
     (parameterize ([current-directory work])
       (define-values (tool-code tool-said) (run java "-jar" jar "-Werror" "SqlOnFhir.g4"))
       (check-equal? (list tool-code tool-said) (list 0 "") "ANTLR reads the grammar with no error and no warning")
       (define-values (javac-code javac-said)
         (apply run javac "-cp" jar "-d" "classes" (for/list ([f (in-list (directory-list work))] #:when (regexp-match? #rx"[.]java$" (path->string f))) (path->string f))))
       (check-equal? javac-code 0 javac-said)
       (define-values (code said) (run java "-cp" (format "~a:classes" jar) "Check" "texts" (number->string (length texts))))
       (check-equal? code 0 (if (> (string-length said) 2000) (substring said 0 2000) said))
       (for/list ([line (in-list (string-split said "\n"))])
         (define m (regexp-match #px"^\\d+ (\\S+) (\\d+) (\\S+) (\\S*) \\|(.*)$" line))
         (asked (and (not (equal? (cadr m) "-")) (string->number (cadr m)))
                (string->number (caddr m))
                (cond [(equal? (cadddr m) "-") #f] [(equal? (cadddr m) "end") 'end] [else (string->number (cadddr m))])
                (list-ref m 4)
                (for/list ([t (in-list (string-split (list-ref m 5)))])
                  (define parts (regexp-match #px"^(.*):(\\d+):(\\d+)$" t))
                  (list (cadr parts) (string->number (caddr parts)) (add1 (string->number (cadddr parts)))))))))
   (lambda () (delete-directory/files work))))

;; antlr-tokens : Asked -> (Listof (list type start end))   as `reference` below: the tokens before
;; the first text no rule takes, then where that is. An UNCLOSED_COMMENT is such text: the rule
;; exists so that a comment with no end is one thing, and no rule of the parser takes it.
(define (antlr-tokens a)
  (define unclosed (for/first ([t (in-list (asked-tokens a))] #:when (equal? (car t) "UNCLOSED_COMMENT")) (cadr t)))
  (define stop (cond [(and unclosed (asked-lex-error a)) (min unclosed (asked-lex-error a))] [else (or unclosed (asked-lex-error a))]))
  (append (for/list ([t (in-list (asked-tokens a))] #:when (or (not stop) (< (cadr t) stop))) t)
          (if stop (list (list "error" stop stop)) '())))

;; reference : text -> (Listof (list type start end))   lexical.rkt's tokens in the same form
(define (reference text)
  (for/list ([t (in-list (reference-tokens text))])
    (list (if (symbol? (car t)) (symbol->string (car t)) (car t)) (caddr t) (+ (caddr t) (string-length (cadr t))))))

(cond
  [(not (and jar (file-exists? jar) java javac))
   (printf "  ANTLR: not asked (set SQL_ON_FHIR_ANTLR to antlr-4.13.2-complete.jar, with java and javac on the PATH)\n")]
  [else
   (define groups (list (cons "documented" documented) (cons "decompiled" decompiled) (cons "grown" grown)
                        (cons "mutants" mutants) (cons "token soups" token-soups) (cons "character soups" char-soups)))
   (define texts (append* (map cdr groups)))
   (define answers (ask texts))
   (test-case "ANTLR answered for every text"
     (check-equal? (length answers) (length texts)))
   (define same-tokens
     (for/sum ([text (in-list texts)] [a (in-list answers)])
       (define same? (equal? (antlr-tokens a) (reference text)))
       (test-case "ANTLR's lexer gives the tokens the lexical rules define"
         (check-true same? (format "~s: ANTLR ~s, the rules ~s" text (antlr-tokens a) (reference text))))
       (if same? 1 0)))
   ;; refused-at : text -> an offset | 'end | #f   where the parser in use refuses the text
   (define (refused-at text)
     (define outcome (hand-outcome text))
     (and (pair? outcome) (eq? (car outcome) 'refused)
          (let ([reference (reference text)])
            (if (= (cadr outcome) (length reference)) 'end (cadr (list-ref reference (cadr outcome)))))))
   (define-values (lexed read same-tree same-place)
     (for/fold ([lexed 0] [read 0] [same 0] [same-place 0]) ([text (in-list texts)] [a (in-list answers)])
       (cond
         [(equal? (car (last (cons '("x") (reference text)))) "error") (values lexed read same same-place)]
         [else
          (define ours (hand-skeleton text))
          (define theirs (and (zero? (asked-syntax-errors a)) (asked-tree a)))
          (define place (refused-at text))
          (test-case "ANTLR's parser and the parser in use read the same texts the same way, and refuse the same texts at the same token"
            (check-equal? (and theirs #t) (and ours #t) (format "~s" text))
            (when (and ours theirs) (check-equal? theirs ours (format "~s" text)))
            (check-equal? (asked-refused-at a) place (format "~s" text)))
          (values (add1 lexed) (if ours (add1 read) read) (if (and ours (equal? ours theirs)) (add1 same) same)
                  (if (and place (equal? place (asked-refused-at a))) (add1 same-place) same-place))])))
   (printf "  ANTLR: ~a texts, the same tokens on ~a; of the ~a that are tokens throughout, the parser in use reads ~a (ANTLR's nests the rules the same way in ~a) and refuses ~a (ANTLR's at the same token in ~a)\n"
           (length texts) same-tokens lexed read same-tree (- lexed read) same-place)
   ;; LANGUAGE.md, section 10, says these numbers
   (check-equal? (list (length texts) same-tokens lexed read same-tree (- lexed read) same-place) '(8556 8556 7085 2147 2147 4938 4938))
   (check-true (> lexed 6000))
   (check-true (> read 1800))])
