#lang racket/base

;;; sql-text.rkt — a SQL text read as far as this package must read one, and no further: where
;;; its comments, its quoted texts and its `:name` parameters are. SQL itself is the database's
;;; to parse; nothing here knows a SELECT from a JOIN.
;;;
;;; A Piece is (cons kind text), and the pieces of a text, joined, are the text:
;;;   'line     a `--` comment to the end of its line (the line break is not part of it)
;;;   'block    a `/* … */` comment (one that does not end runs to the end of the text)
;;;   'string   a text between single quotes ('' inside it is a quote)
;;;   'quoted   a name between double quotes or backticks
;;;   'param    `:name` — a parameter (`::` is a cast's mark, and what follows it is no parameter)
;;;   'other    everything else, in runs
;;;
;;; Pure.

(require racket/contract racket/list racket/string)

(provide (contract-out
          ;; sql-pieces : text -> (listof Piece)
          [sql-pieces (-> string? (listof (cons/c symbol? string?)))]
          ;; sql-comments : text -> (listof string)   each comment's own text, without its marks
          [sql-comments (-> string? (listof string?))]
          ;; sql-parameters : text -> (listof string)   the names written `:name`, each once, in
          ;; the order they first stand (the order a database numbers them in)
          [sql-parameters (-> string? (listof string?))]
          ;; reading-statement? : text -> boolean   one statement that begins SELECT, WITH or VALUES
          [reading-statement? (-> string? boolean?)]
          ;; sql-words : text -> (listof string)   the bare words of the text (outside comments and
          ;; quotes), in order
          [sql-words (-> string? (listof string?))]))

(define (name-start? c) (or (char-alphabetic? c) (char=? c #\_)))
(define (name-char? c) (or (char-alphabetic? c) (char-numeric? c) (char=? c #\_)))

;; sql-pieces : text -> (listof Piece)
(define (sql-pieces s)
  (define n (string-length s))
  (define (at i) (and (< i n) (string-ref s i)))
  ;; end-of-quote : start close -> index after the closing mark (a doubled mark is the mark itself)
  (define (end-of-quote i close)
    (let loop ([j (add1 i)])
      (cond [(>= j n) n]
            [(char=? (string-ref s j) close)
             (if (eqv? (at (add1 j)) close) (loop (+ j 2)) (add1 j))]
            [else (loop (add1 j))])))
  (let loop ([i 0] [start 0] [acc '()])
    (define (flush) (if (< start i) (cons (cons 'other (substring s start i)) acc) acc))
    (define (take kind j) (loop j j (cons (cons kind (substring s i j)) (flush))))
    (cond
      [(>= i n) (reverse (flush))]
      [else
       (define c (string-ref s i))
       (cond
         [(and (char=? c #\-) (eqv? (at (add1 i)) #\-))
          (take 'line (let end ([j i]) (if (or (>= j n) (char=? (string-ref s j) #\newline)) j (end (add1 j)))))]
         [(and (char=? c #\/) (eqv? (at (add1 i)) #\*))
          (take 'block (let end ([j (+ i 2)])
                         (cond [(>= j n) n]
                               [(and (char=? (string-ref s j) #\*) (eqv? (at (add1 j)) #\/)) (+ j 2)]
                               [else (end (add1 j))])))]
         [(char=? c #\') (take 'string (end-of-quote i #\'))]
         [(char=? c #\") (take 'quoted (end-of-quote i #\"))]
         [(char=? c #\`) (take 'quoted (end-of-quote i #\`))]
         [(and (char=? c #\:) (eqv? (at (add1 i)) #\:)) (loop (+ i 2) start acc)]
         [(and (char=? c #\:) (at (add1 i)) (name-start? (at (add1 i)))
               (not (and (> i 0) (char=? (string-ref s (sub1 i)) #\:))))
          (take 'param (let end ([j (add1 i)]) (if (and (< j n) (name-char? (string-ref s j))) (end (add1 j)) j)))]
         [else (loop (add1 i) start acc)])])))

(define (sql-comments s)
  (for/list ([p (in-list (sql-pieces s))] #:when (memq (car p) '(line block)))
    (define t (cdr p))
    (if (eq? (car p) 'line)
        (substring t 2)
        (substring t 2 (if (and (>= (string-length t) 4) (string-suffix? t "*/")) (- (string-length t) 2) (string-length t))))))

(define (sql-parameters s)
  (remove-duplicates
   (for/list ([p (in-list (sql-pieces s))] #:when (eq? (car p) 'param)) (substring (cdr p) 1))))

(define (sql-words s)
  (append* (for/list ([p (in-list (sql-pieces s))] #:when (eq? (car p) 'other))
             (regexp-match* #px"[A-Za-z_][A-Za-z0-9_]*" (cdr p)))))

;; reading-statement? : one statement (nothing but space and comments after a `;`), and it reads
(define (reading-statement? s)
  (define code (filter (lambda (p) (not (memq (car p) '(line block)))) (sql-pieces s)))
  (define text (string-append* (for/list ([p (in-list code)]) (if (eq? (car p) 'other) (cdr p) "x"))))
  (and (regexp-match? #px"^\\s*(?i:select|with|values)\\b" text)
       (not (regexp-match? #px";\\s*\\S" text))))

(module+ test
  (require rackunit)
  (define (joined s) (string-append* (map cdr (sql-pieces s))))
  (test-case "the pieces of a text are the text"
    (for ([s (list "" "SELECT 1" "SELECT 'it''s' -- a 'comment\nFROM t /* x */ WHERE a = :a AND b::int = :b AND c = ':no'"
                   "/* open" "'open" "SELECT \"a \"\"b\" , `c`, x::text, :p, :p" "a -- b")])
      (check-equal? (joined s) s)))
  (test-case "comments, parameters, words"
    (define s "/*\n@name: X\n*/\n-- @param: city string\nSELECT 'not :this', \"nor :this\" FROM t -- nor :that\nWHERE c = :city AND d::date >= :since AND e = :city")
    (check-equal? (sql-comments s) '("\n@name: X\n" " @param: city string" " nor :that"))
    (check-equal? (sql-parameters s) '("city" "since"))
    (check-equal? (sql-words "SELECT a.b, 'x y' FROM t1 -- c\nJOIN \"q r\" ON :p") '("SELECT" "a" "b" "FROM" "t1" "JOIN" "ON")))
  (test-case "one reading statement"
    (check-true (reading-statement? "SELECT 1"))
    (check-true (reading-statement? "-- a\n  with x AS (SELECT 1) SELECT * FROM x;\n-- done"))
    (check-true (reading-statement? "SELECT ';' ; "))
    (check-false (reading-statement? "SELECT 1; DROP TABLE t"))
    (check-false (reading-statement? "ATTACH 'x' AS y"))
    (check-false (reading-statement? "/* SELECT */ DELETE FROM t"))))
