#lang racket/base

;;; ir-generate.rkt — ViewDefinitions grown at random, to hold the Core IR's route to the engine
;;; (Csmith's idea: programs no one wrote, run both ways; a difference shrunk before it is reported).
;;;
;;; `random-view type` grows a view of a resource type from a vocabulary of paths (`paths-for`):
;;; paths of the type and paths any resource or element has, getResourceKey/getReferenceKey, choice
;;; elements through ofType, constants (given and not), %rowIndex, paths that select several items
;;; (an error in a column that is no collection), wheres that hold, fail, or are no boolean, an
;;; element the type lacks (the static pass refuses it) — and every shape a select takes: columns,
;;; forEach, forEachOrNull and repeat, nested selects and unionAll at any depth, collection columns.
;;; Column names are kept apart (a union's branches share theirs), but now and then a name is used
;;; twice (the engine's refusal). `smaller` answers the views one step smaller (a select item, a
;;; column, a where, a constant removed; a nested select lifted; a path replaced by `id`): what
;;; fhir/ir/harness's `shrink` tries.

(require racket/list)

(provide random-view smaller view-types)

;; view-types : the resource types views are grown for (the material holds resources of each)
(define view-types '(Patient Observation Encounter Condition Procedure Questionnaire QuestionnaireResponse Organization))

;; ---- the vocabulary ------------------------------------------------------------------------------
(define any-paths
  '("id" "getResourceKey()" "meta.lastUpdated" "meta.profile" "text.status" "extension.url" "%rowIndex" "%a" "%b" "%c"
    "'x'" "1 + %rowIndex" "id.exists()" "language" "implicitRules" "contained.id" "meta.versionId"
    "extension.value.ofType(string)" "extension.where(url.contains('race')).extension.value.ofType(Coding).code"
    "children().count()" "identifier.value" "identifier.where(system.exists()).value.first()"))
(define type-paths
  (hasheq
   'Patient '("name" "name.family" "name.given" "name.where(use = 'official').given.first()" "gender" "birthDate"
              "telecom.value" "address.city" "deceased.ofType(boolean)" "deceased.ofType(dateTime)"
              "managingOrganization.getReferenceKey(Organization)" "managingOrganization.getReferenceKey()"
              "generalPractitioner.getReferenceKey(Practitioner)" "link.other.getReferenceKey(Patient)"
              "contact.name.family" "name.first().family" "active" "multipleBirth.ofType(integer)")
   'Observation '("status" "code.coding.code" "code.coding.first().code" "value.ofType(Quantity).value"
                  "value.ofType(Quantity).unit" "value.ofType(string)" "subject.getReferenceKey(Patient)"
                  "subject.getReferenceKey()" "effective.ofType(dateTime)" "effective.ofType(Period).start"
                  "component.code.coding.code" "category.coding.code" "hasMember.getReferenceKey(Observation)"
                  "interpretation.coding.code.first()" "referenceRange.low.value" "code.text" "issued")
   'Encounter '("status" "class.code" "period.start" "period.end" "subject.getReferenceKey(Patient)"
                "type.coding.code" "hospitalization.dischargeDisposition.coding.code" "serviceProvider.getReferenceKey()")
   'Condition '("code.coding.code" "onset.ofType(dateTime)" "clinicalStatus.coding.code.first()"
                "subject.getReferenceKey(Patient)" "verificationStatus.coding.code" "category.coding.code" "recordedDate")
   'Procedure '("status" "code.coding.code" "performed.ofType(Period).start" "performed.ofType(dateTime)"
                "subject.getReferenceKey()" "category.coding.code")
   'Questionnaire '("title" "status" "item.linkId" "item.text" "item.type" "url")
   'QuestionnaireResponse '("status" "questionnaire" "item.linkId" "item.answer.value.ofType(string)" "authored"
                            "subject.getReferenceKey(Patient)")
   'Organization '("name" "active" "type.coding.code" "address.city" "partOf.getReferenceKey(Organization)")))
;; element-vocab : what a forEach's items hold, by the iteration path that reached them: the paths of
;; their columns, and the paths a nested iteration may follow from them
(define element-vocab
  (hash "name" '(("family" "given" "use" "text" "period.start" "given.first()" "given.count()") ("given"))
        "telecom" '(("system" "value" "use" "rank") ())
        "address" '(("city" "line" "state" "postalCode" "use" "line.first()") ("line"))
        "name.given" '(("$this" "$this = 'Peter'" "$this.length()") ())
        "line" '(("$this" "$this.upper()") ())
        "given" '(("$this" "%rowIndex + 1") ())
        "contact" '(("name.family" "relationship.coding.code" "telecom.value" "gender") ("telecom" "relationship"))
        "relationship" '(("coding.code" "text") ("coding"))
        "identifier" '(("system" "value" "use" "type.coding.code") ("type.coding"))
        "type.coding" '(("system" "code" "display") ())
        "extension" '(("url" "value.ofType(string)" "value.ofType(Coding).code" "extension.url" "value.ofType(Coding)") ("extension"))
        "link" '(("other.getReferenceKey(Patient)" "type" "other.getReferenceKey()") ())
        "communication.language.coding" '(("system" "code" "display") ())
        "code.coding" '(("system" "code" "display" "version") ())
        "category.coding" '(("system" "code" "display") ())
        "coding" '(("system" "code" "display") ())
        "component" '(("code.coding.code" "value.ofType(Quantity).value" "value.ofType(string)" "code.coding.first().code"
                       "value.ofType(Quantity).unit" "code.text") ("code.coding"))
        "category" '(("coding.code" "text" "coding.system.first()") ("coding"))
        "referenceRange" '(("low.value" "high.value" "text" "low.unit") ())
        "interpretation" '(("coding.code" "text") ("coding"))
        "type" '(("coding.code" "text") ("coding"))
        "location" '(("location.getReferenceKey(Location)" "status" "location.display") ())
        "participant" '(("individual.getReferenceKey()" "type.coding.code" "period.start") ("type"))
        "evidence" '(("code.coding.code" "detail.getReferenceKey()") ())
        "note" '(("text" "time.ofType(dateTime)" "author.ofType(string)") ())
        "performer" '(("actor.getReferenceKey()" "function.coding.code") ())
        "item" '(("linkId" "text" "type" "answer.value.ofType(string)" "item.linkId" "answer.value.ofType(Coding).code" "required")
                 ("item" "answer"))
        "item.item" '(("linkId" "text") ("item"))
        "answer" '(("value.ofType(string)" "value.ofType(Coding).code" "item.linkId" "value.ofType(integer)") ("item"))
        "item.answer" '(("value.ofType(string)" "value.ofType(Coding).code" "item.linkId") ("item"))
        "code" '(("system" "code" "display") ())
        "contained" '(("id" "meta.versionId" "name" "status" "text.status") ())
        "extension.value" '(("value" "unit" "$this" "code") ())))
;; repeat-vocab : paths for a repeat's items, which may be of any type
(define repeat-vocab '("$this.id" "%rowIndex" "linkId" "extension.url" "children().count()" "$this.exists()" "url"))
;; error-paths : paths that raise: an element no type has, a constant not given, several items
(define error-paths '("nosuch" "%nope" "id | id" "children()" "1 / 0 = 1 and nosuchfn()"))
(define iteration-paths
  (hasheq
   'Patient '("name" "telecom" "address" "name.given" "contact" "identifier" "extension" "link" "communication.language.coding" "contained" "extension.value")
   'Observation '("code.coding" "component" "category" "category.coding" "referenceRange" "interpretation" "identifier" "extension" "contained")
   'Encounter '("type" "type.coding" "location" "participant" "identifier")
   'Condition '("code.coding" "category" "evidence" "note")
   'Procedure '("code.coding" "category.coding" "performer" "note")
   'Questionnaire '("item" "item.item" "code")
   'QuestionnaireResponse '("item" "item.answer" "item.item")
   'Organization '("address" "telecom" "type.coding" "identifier")))
(define repeat-paths '(("item") ("item" "answer.item") ("extension") ("contained") ("component") ("name") ("children()")))
(define where-paths
  '("id.exists()" "id.exists() and true" "meta.exists().not()" "identifier.exists()" "extension.exists()" "%a = 'x'"))
(define type-wheres
  (hasheq 'Patient '("active = true" "gender = 'female'" "name.exists()") 'Observation '("status = 'final'" "code.coding.exists()")
          'Encounter '("status.exists()") 'Condition '("code.coding.exists()") 'Procedure '("status = 'completed'")
          'Questionnaire '("item.exists()") 'QuestionnaireResponse '("item.exists()") 'Organization '("active = true")))
(define error-wheres '("1" "name.family" "nosuch.exists()" "{}"))
(define constants
  (list (hasheq 'name "a" 'valueString "x") (hasheq 'name "b" 'valueInteger 2) (hasheq 'name "c" 'valueBoolean #t)
        (hasheq 'name "d" 'valueDate "2020-01-01") (hasheq 'name "e" 'valueDecimal 1.5)))

(define (pick l) (list-ref l (random (length l))))
(define (chance n) (zero? (random n)))

;; A Ctx is where a select stands: a resource type (Symbol), an iteration path its focus came by
;; (String: element-vocab's key), or 'repeat
;; random-view : Symbol -> ViewDefinition JSON
(define (random-view type)
  (define n 0)
  (define (fresh-name) (set! n (add1 n)) (if (chance 60) "dup" (format "c~a" n)))
  (define (column path name) (let ([c (hasheq 'name name 'path path)]) (if (chance 3) (hash-set c 'collection #t) c)))
  (define (paths ctx)
    (cond [(chance 40) error-paths]
          [(symbol? ctx) (if (eq? ctx 'repeat) repeat-vocab (append any-paths (hash-ref type-paths ctx '())))]
          [else (append (car (hash-ref element-vocab ctx '(("$this")))) '("%rowIndex" "id" "%a" "extension.url"))]))
  (define (columns ctx names) (for/list ([nm (in-list names)]) (column (pick (paths ctx)) nm)))
  ;; iteration : Ctx -> (cons key path) | #f, and the Ctx of its items
  (define (iteration ctx)
    (define nexts (cond [(eq? ctx 'repeat) '()]
                        [(symbol? ctx) (hash-ref iteration-paths ctx)]
                        [else (cadr (hash-ref element-vocab ctx '(() ())))]))
    (cond [(and (pair? nexts) (positive? (random 4)))
           (define p (pick nexts))
           (values (cons (if (chance 2) 'forEach 'forEachOrNull) p) p)]
          [(chance 3) (values (cons 'repeat (pick repeat-paths)) 'repeat)]
          [else (values #f ctx)]))
  ;; select : Natural Ctx -> select JSON
  (define (select depth ctx)
    (define-values (it inner) (if (chance 2) (iteration ctx) (values #f ctx)))
    (for/fold ([s (if it (hasheq (car it) (cdr it)) (hasheq))])
              ([part (in-list (list (and (positive? (random 4))
                                         (cons 'column (columns inner (for/list ([_ (in-range (add1 (random 3)))]) (fresh-name)))))
                                    (and (< depth 3) (chance 3)
                                         (cons 'select (for/list ([_ (in-range (add1 (random 2)))]) (select (add1 depth) inner))))
                                    (and (< depth 3) (chance 4) (cons 'unionAll (union-branches inner)))))]
               #:when part)
      (hash-set s (car part) (cdr part))))
  ;; union-branches : the branches share their column names (else the engine refuses: now and then)
  (define (union-branches ctx)
    (define names (for/list ([_ (in-range (add1 (random 2)))]) (fresh-name)))
    (for/list ([_ (in-range (+ 2 (random 2)))])
      (define-values (it inner) (if (chance 2) (iteration ctx) (values #f ctx)))
      (define c (hasheq 'column (columns inner (if (chance 40) (reverse names) names))))
      (if it (hash-set c (car it) (cdr it)) c)))
  (for/fold ([v (hasheq 'resourceType "ViewDefinition" 'status "active" 'resource (symbol->string type)
                        'select (for/list ([_ (in-range (add1 (random 3)))]) (select 0 type)))])
            ([part (in-list (list (and (chance 3) (cons 'where (for/list ([_ (in-range (add1 (random 2)))])
                                                                  (hasheq 'path (pick (if (chance 15) error-wheres (append where-paths (hash-ref type-wheres type))))))))
                                  (and (positive? (random 6)) (cons 'constant (if (chance 4) (take (shuffle constants) (add1 (random 3))) constants)))))]
             #:when part)
    (hash-set v (car part) (cdr part))))

;; ---- smaller views -------------------------------------------------------------------------------
;; smaller : view JSON -> (listof view JSON)   one step smaller each
(define (smaller v)
  (append
   (if (hash-has-key? v 'where) (list (hash-remove v 'where)) '())
   (if (hash-has-key? v 'constant) (list (hash-remove v 'constant)) '())
   (for/list ([s (in-list (list-variants (hash-ref v 'select '()) smaller-select))]) (hash-set v 'select s))))

;; smaller-select : select JSON -> (listof select JSON)
(define (smaller-select s)
  (append
   (for/list ([k (in-list '(forEach forEachOrNull repeat))] #:when (hash-has-key? s k)) (hash-remove s k))
   (for/list ([k (in-list '(column select unionAll))] #:when (hash-has-key? s k)) (hash-remove s k))
   (if (hash-has-key? s 'column)
       (for/list ([cs (in-list (list-variants (hash-ref s 'column) (lambda (c) (if (equal? (hash-ref c 'path) "id") '() (list (hash-set c 'path "id"))))))])
         (hash-set s 'column cs))
       '())
   (if (hash-has-key? s 'select)
       (for/list ([ss (in-list (list-variants (hash-ref s 'select) smaller-select))]) (hash-set s 'select ss))
       '())))

;; list-variants : (listof X) (X -> (listof X)) -> (listof (listof X))   one item removed (if one
;; remains), or one item made smaller
(define (list-variants xs smaller-x)
  (append (if (> (length xs) 1) (for/list ([i (in-range (length xs))]) (append (take xs i) (drop xs (add1 i)))) '())
          (for*/list ([i (in-range (length xs))] [y (in-list (smaller-x (list-ref xs i)))])
            (append (take xs i) (list y) (drop xs (add1 i))))))
