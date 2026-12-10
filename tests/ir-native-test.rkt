#lang racket/base

;;; ir-native-test.rkt — the string operations the row pass `refkey` writes (ir/catalogue.rkt) held to
;;; the regular expressions they replace, over EVERY string of up to six characters of an alphabet
;;; that holds what the expressions turn on: the type's letters, a slash, a line break, a return, the
;;; anchors `$` and `^`, a letter that is not ASCII (597,871 strings); and the operations as FHIRPath
;;; calls them (one string or none; several, or one that is no string, the same errors).

(require rackunit racket/list
         (only-in fhirpath/regex regex-matches? regex-replace)
         (only-in fhir/ir/catalogue implementation)
         (only-in sql-on-fhir/ir/catalogue reference-of? reference-id)
         (only-in fhirpath/ir/catalogue implementation-of))

(define alphabet (list #\P #\a #\/ #\newline #\x #\é #\return #\$ #\^))
(define (strings n) (if (zero? n) '("") (for*/list ([s (in-list (strings (sub1 n)))] [c (in-list alphabet)]) (string-append s (string c)))))
(define all (append* (for/list ([n (in-range 7)]) (strings n))))
(check-equal? (length all) 597871)
(check-equal? (for/list ([s (in-list all)] #:unless (equal? (reference-of? s "Pa") (regex-matches? s "^Pa/[^/]+$" #f))) s) '())
(check-equal? (for/list ([s (in-list all)] #:unless (equal? (reference-id s) (regex-replace s "^[^/]+/" "" #f))) s) '())

;; as FHIRPath calls them: the same answers and the same errors as fp.matches and fp.replaceMatches
(define (outcome thunk) (with-handlers ([exn:fail? exn-message]) (thunk)))
(define of? (implementation 'ir-tree 'sof.reference-of?))
(define id (implementation 'ir-tree 'sof.reference-id))
(define matches (implementation-of 'fp.matches))
(define replace (implementation-of 'fp.replaceMatches))
(for ([coll (in-list (list '() '("Patient/1") '("Group/1") '("a" "b") '(1) '("/x") '("Patient/")))])
  (check-equal? (outcome (lambda () (of? #f coll '("Patient")))) (outcome (lambda () (matches #f coll (quote ("^Patient/[^/]+$"))))) (format "~s" coll))
  (check-equal? (outcome (lambda () (id #f coll))) (outcome (lambda () (replace #f coll (quote ("^[^/]+/")) (quote ("")))))  (format "~s" coll)))
