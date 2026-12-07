#lang racket/base

;;; grammar-test.rkt — the grammar's definitions held to one another (no tool beyond Racket):
;;;
;;;   parser/SqlOnFhir.g4, the ANTLR grammar kept in the repository, is what parser/antlr.rkt makes
;;;     from parser/grammar.rkt (the brag grammar) and parser/lexical.rkt (the tokens);
;;;   LANGUAGE.md's lexical rules are lexical.rkt's, line for line;
;;;   the tokenizer the parser uses (parser/lexer.rkt, written by hand) gives lexical.rkt's tokens —
;;;     the same types and texts at the same places, and where a text holds what is no token, the
;;;     same place — over every text of tests/grammar-corpus.rkt;
;;;   a sentence derived from grammar.rkt's rules is a sentence the brag parser reads.
;;;
;;; tests/antlr-test.rkt asks ANTLR itself the same questions, where the tool is at hand.

(require rackunit racket/list racket/string racket/file racket/runtime-path
         "../parser/antlr.rkt" "../parser/lexical.rkt" "grammar-corpus.rkt"
         (only-in "../parser/lexer.rkt" keywords))

(define-runtime-path document "../LANGUAGE.md")

(test-case "SqlOnFhir.g4 is what the two definitions make (racket parser/antlr.rkt writes it)"
  (check-equal? (file->string antlr-file) (antlr-grammar-text)))

(test-case "the lexical rules LANGUAGE.md prints are parser/lexical.rkt's"
  (define lines (file->lines document))
  (define from (member "```antlr" lines))
  (check-true (pair? from) "LANGUAGE.md has an ```antlr block")
  (define block (for/list ([l (in-list (cdr from))] #:break (equal? l "```")) l))
  (check-equal? block (lexer-rules-text)))

(test-case "the keywords are one list: the tokenizer's and the lexical rules'"
  (check-equal? keywords keyword-names)
  (check-equal? (for/list ([r (in-list rules)] #:when (and (symbol? (rule-name r)) (member (symbol->string (rule-name r)) keywords)))
                  (symbol->string (rule-name r)))
                keywords))

(test-case "the hand-written tokenizer gives the tokens the lexical rules define"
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

(test-case "what the grammar derives, the parser reads; a changed sentence is mostly refused"
  (for ([text (in-list grown)]) (check-true (string? (brag-skeleton text)) text))
  (for ([text (in-list decompiled)]) (check-true (string? (brag-skeleton text)) text))
  (define read (count brag-skeleton mutants))
  (printf "  sentences: ~a derived from the grammar, all read; ~a changed in one token, ~a still read\n" (length grown) (length mutants) read)
  (check-true (< read (quotient (length mutants) 2))))
