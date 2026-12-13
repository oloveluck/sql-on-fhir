# The SQL on FHIR source language

This document defines the text form of SQL on FHIR that this package reads: a small SQL dialect
whose expressions are FHIRPath, kept in `.sof` files. A file states views, and the queries that
read them.

**What it is for.** The SQL on FHIR standard defines a view as a FHIR resource, a *ViewDefinition*,
written as JSON. That JSON is what the standard's tools exchange and what this package's engine
runs. It is a tree of objects and lists, and nobody would choose to write one by hand. The source
language is the form a person or an agent writes; the ViewDefinition is the intermediate form it
compiles to.

```
patients.sof  --compile-->  ViewDefinition (JSON)  --run-->  rows
              <-decompile--
```

**Queries too.** A view makes a table; what is asked of tables is SQL. The standard has resources
for that as well — a *SQLQuery* and a *SQLView*, each a FHIR Library that holds the SQL, names the
tables it reads and declares its parameters — and the language states them (`CREATE QUERY`,
`CREATE SQL VIEW`: sections 5.9 to 5.11). And a query may name FHIR's resources as tables and
read them with FHIRPath where SQL has a column (section 5.12): the views it needs are derived,
and nobody writes one.

```
report.sof  --compile-->  ViewDefinitions + a Library of SQL (JSON)  --run-->  rows
```

**Its standing.** The language is this package's own. The standard has no text form, and nothing
here changes what a ViewDefinition is or means: a statement means exactly the ViewDefinition it
compiles to, and that resource is held to the standard's definition of one. This document is the
definition of the language: the grammar in section 4 is the grammar the parser reads (the tests
hold the parser to it, text by text), and
every example below is compiled by the package's tests and compared with the JSON beside it
(section 10 says how the document is held).

Language version 2 (2026-12-13: queries, SQL views, and resources as tables; version 1, views
alone, was 2026-11-24, with the tokens defined formally and the grammar given for ANTLR as well
on 2026-12-07). It compiles to ViewDefinitions, SQLQuery and SQLView Libraries of SQL on FHIR
3.0.0-ballot.

## 1. An example

```sof
-- one row for each way of reaching a patient; a patient with none keeps one row
CREATE VIEW patient_contacts
  WITH (status = 'active', title = 'How to reach each patient')
AS
SELECT
  getResourceKey() AS patient_id,
  name.where(use = 'official').family.first() AS family,
  (SELECT system, value FROM telecom OR NULL)
FROM Patient
WHERE active = true
```

It reads as SQL does: the columns, where the rows come from, which of them to keep. Each column is
a FHIRPath expression over a Patient, with the name it has in the table after `AS`; a column that
is just an element (`system`) is named by it. The parenthesised `SELECT` makes a row for each
`telecom` of the patient. The statement compiles to this ViewDefinition:

```json
{"resourceType": "ViewDefinition",
 "name": "patient_contacts",
 "status": "active",
 "title": "How to reach each patient",
 "resource": "Patient",
 "select": [{"column": [{"name": "patient_id", "path": "getResourceKey()"},
                        {"name": "family", "path": "name.where(use = 'official').family.first()"}]},
            {"forEachOrNull": "telecom",
             "column": [{"name": "system", "path": "system"}, {"name": "value", "path": "value"}]}],
 "where": [{"path": "active = true"}]}
```

## 2. Three rules

Everything else in this document follows from three rules.

1. **Keywords are written in capitals.** `SELECT`, `FROM`, `AS`, `WHERE` and the other words of
   section 3.2 are the language's only when written so. FHIRPath's own words are lower case (`as`,
   `and`, `or`, `is`, `in`, `where`), so the two never meet: in `value as Quantity AS quantity` the
   first `as` is FHIRPath's type operator and the second names the column.
2. **Between the keywords stands FHIRPath, as it is.** A path is not parsed into anything else and
   has no syntax of this language inside it: what is written is what the ViewDefinition's `path`,
   `forEach` or `where` holds (section 6).
3. **The text and the resource say the same thing, both ways.** A view's statement compiles to
   exactly one ViewDefinition, and a query's or a SQL view's to exactly one Library (with a
   ViewDefinition for each resource type its SQL reads as a table: section 5.12); each such
   resource decompiles to exactly one text; and compiling that text gives the resource back,
   element for element (section 7).

One thing is not FHIRPath: the SQL of a query or a SQL view. It stands after `AS` and is taken as
written (section 5.9).

## 3. Lexical structure

A source text is a sequence of characters (in a file, UTF-8). It is read as the tokens below; white
space separates tokens and is otherwise without meaning, except inside a path (section 6).

### 3.1 Comments

`--` and `//` begin a comment that ends with the line. `/*` begins a comment that ends at the next
`*/`. A comment may stand wherever white space may, and counts as white space. (Inside the SQL of a
query a comment is part of the SQL, as written: section 5.9.)

### 3.2 Keywords

```
CREATE VIEW WITH AS DECLARE SELECT FROM REPEAT OR NULL UNION ALL WHERE AND TYPE COLLECTION
NOT DESCRIPTION TAG QUERY SQL USING DIALECT
```

A keyword is one of these words written in capitals, standing by itself. The same letters are no
keyword when they directly follow a `.` or a `%` (`code.TYPE`, `%NULL`: an element and a constant
of that name) — the mark and the word are then one token, a *member* — and are no token at all
inside quotes. A keyword cannot be part of a bare path (section 6.3 says how such a path is
written).

### 3.3 Words, numbers and literals

| token | written | examples |
|---|---|---|
| word | a letter or `_`, then letters, digits and `_`; not a keyword | `gender`, `Patient`, `birth_date` |
| member | `.` or `%` and, directly after it, a word (which may spell a keyword) | `.family`, `.TYPE`, `%NULL` |
| number | digits, optionally a fraction, optionally an exponent | `3`, `1.50`, `2e-3` |
| string | between single quotes | `'final'`, `'it\'s'` |
| quoted name | between backticks | `` `TYPE` ``, `` `first name` `` |
| quoted text | between double quotes | `"name.family"` |
| date literal | `@` and a FHIRPath date, dateTime or time | `@2024-01-31`, `@2024-01-31T09:00:00Z`, `@T09:00` |
| symbol | one of `. + - * / | & ~ ! < > $ % ^ ?` | |
| `=` | | |
| punctuation | `( ) [ ] { } , : ;` | |

**Strings** are written as FHIRPath writes them. A backslash escapes the next character: `\'`,
`\"`, `` \` ``, `\\`, `\/`, `\f`, `\n`, `\r`, `\t`, and `\uXXXX` for a character by its code (four
hexadecimal digits); `\b` is also read. Any other escape is an error.

**Quoted names** take the same escapes. They are how a name that is not a word, or is a keyword, is
written (a column called `TYPE`).

**Quoted text** holds a path exactly as it is (section 6.3): inside it `\"` is a double quote and
`\\` a backslash, and every other character, a backslash included, stands for itself. Among the
values of `WITH (…)` quoted text is a string, with a string's escapes.

### 3.4 The tokens, formally

The sections above say the tokens in words; this is their definition (`parser/lexical.rkt`,
printed here in ANTLR's notation for lexer rules, which is also how `parser/SqlOnFhir.g4` has
them). At each place in the text the token is the longest text a rule matches; when two rules
match the same text, the rule written first (so `SELECT` is the keyword and `select` a word). A
rule marked `skip` matches text that is no token. Text no rule matches is an error, and so is
text only `UNCLOSED_COMMENT` matches: a `/*` with no `*/` after it is a comment that does not
end, not a `/` and a `*`. The punctuation `( ) [ ] { } , : ;` is nine tokens, each its own text.
`fragment` rules are names for parts of other rules; `~[…]` is any character but those, `.` any
character.

```antlr
CREATE           : 'CREATE' ;
VIEW             : 'VIEW' ;
WITH             : 'WITH' ;
AS               : 'AS' ;
DECLARE          : 'DECLARE' ;
SELECT           : 'SELECT' ;
FROM             : 'FROM' ;
REPEAT           : 'REPEAT' ;
OR               : 'OR' ;
NULL             : 'NULL' ;
UNION            : 'UNION' ;
ALL              : 'ALL' ;
WHERE            : 'WHERE' ;
AND              : 'AND' ;
TYPE             : 'TYPE' ;
COLLECTION       : 'COLLECTION' ;
NOT              : 'NOT' ;
DESCRIPTION      : 'DESCRIPTION' ;
TAG              : 'TAG' ;
QUERY            : 'QUERY' ;
SQL              : 'SQL' ;
USING            : 'USING' ;
DIALECT          : 'DIALECT' ;

WORD             : NAME ;
MEMBER           : [.%] NAME ;
NUMBER           : DIGIT+ ('.' DIGIT+)? ([eE] [+\-]? DIGIT+)? ;
STRING           : '\'' ('\\' . | ~['\\])* '\'' ;
QUOTED           : '"' ('\\' . | ~["\\])* '"' ;
BACKTICK         : '`' ('\\' . | ~[`\\])* '`' ;
ATLIT            : '@' [0-9T] [0-9T:.+\-Z]* ;
EQ               : '=' ;
SYMBOL           : [.+\-*/|&~!<>$%^?] ;

WS               : [\p{White_Space}]+ -> skip ;
LINE_COMMENT     : ('--' | '//') ~[\n]* -> skip ;
BLOCK_COMMENT    : '/*' COMMENT_TEXT '*'+ '/' -> skip ;
UNCLOSED_COMMENT : '/*' COMMENT_TEXT '*'* ;

fragment DIGIT            : [0-9] ;
fragment LETTER           : [A-Za-z_] ;
fragment NAME             : LETTER (LETTER | DIGIT)* ;
fragment COMMENT_TEXT     : (~[*] | '*'+ ~[*/])* ;
```

## 4. Grammar

This is the grammar of the language, as `parser/grammar.rkt` publishes it (a
[brag](https://docs.racket-lang.org/brag/) grammar). The parser that runs is written by hand, a
function to a rule (`parser/parse.rkt`), and is held to this grammar (section 10). Names in
capitals are tokens: the keywords,
and `WORD`, `MEMBER`, `NUMBER`, `STRING`, `QUOTED` (quoted text), `BACKTICK` (a quoted name),
`ATLIT` (a date literal), `SYMBOL` and `EQ` (`=`). `[x]` is optional, `x*` any number, `x+` one or
more, `|` a choice.

```ebnf
sof-file    : ((view | sql-view | sql-query) ";")* [view | sql-view | sql-query]
view        : [header] [declare] query
header      : CREATE VIEW [name] [elements] AS
name        : WORD | BACKTICK
elements    : WITH "(" element ("," element)* ")"
element     : WORD EQ value
value       : STRING | QUOTED | NUMBER | SYMBOL NUMBER | WORD | array | object
array       : "[" [value ("," value)*] "]"
object      : "{" [member ("," member)*] "}"
member      : (WORD | STRING | QUOTED) ":" value
declare     : DECLARE constant ("," constant)*
constant    : name [WORD] EQ literal
literal     : STRING | NUMBER | SYMBOL NUMBER | WORD | ATLIT
query       : SELECT [items] FROM WORD [conditions]
conditions  : WHERE condition (AND condition)*
condition   : path [description]
items       : item ("," item)*
item        : column | nested | union
nested      : "(" select ")"
union       : "(" select (UNION ALL select)+ ")"
select      : SELECT [items] [source]
source      : FROM each | FROM REPEAT repeat
each        : path [OR NULL]
repeat      : path ("," path)*
column      : path [AS name] (type | collection | description | tag)*
type        : TYPE (WORD MEMBER* | STRING)
collection  : [NOT] COLLECTION
description : DESCRIPTION STRING
tag         : TAG STRING EQ STRING
path        : ptok+ | QUOTED
ptok        : WORD | MEMBER | NUMBER | STRING | BACKTICK | ATLIT | SYMBOL | EQ | group
group       : "(" inner* ")" | "[" inner* "]" | "{" inner* "}"
inner       : ptok | "," | ":"
sql-query   : CREATE QUERY [name] [parameters] [elements] [using] bodies
sql-view    : CREATE SQL VIEW [name] [elements] [using] bodies
parameters  : "(" parameter ("," parameter)* ")"
parameter   : name WORD [STRING]
using       : USING dependency ("," dependency)*
dependency  : name EQ STRING [STRING]
bodies      : AS sql dialect* | dialect+
dialect     : DIALECT STRING AS sql
sql         : QUOTED | (SELECT | WITH | WORD) stok*
stok        : WORD | MEMBER | NUMBER | STRING | QUOTED | BACKTICK | ATLIT | SYMBOL | EQ | "(" | ")" | "[" | "]" | "{" | "}" | "," | ":" | CREATE | VIEW | WITH | AS | DECLARE | SELECT | FROM | REPEAT | OR | NULL | UNION | ALL | WHERE | AND | TYPE | COLLECTION | NOT | DESCRIPTION | TAG | QUERY | SQL | USING
```

A statement is told by its first two tokens: `CREATE QUERY`, `CREATE SQL`, or anything else, a
view. Things the grammar leaves open are settled when a statement is compiled:

- a `column` without `AS` must be a single word (section 5.2);
- a `union` must be the last item of its `SELECT` (section 5.5);
- the `WORD` giving a constant's type must be one of the nineteen types of section 5.7;
- a `value` that is a `WORD` must be `true`, `false` or `null`, and a `SYMBOL` before a number
  must be `-`;
- a `MEMBER` in a column's `TYPE` must begin with `.` (`Observation.referenceRange`);
- the `WORD` giving a parameter's type must be one of the six of section 5.9, and a parameter's
  or a table's name a name SQL takes;
- a `sql` must be one statement that reads (section 5.9).

**The same grammar for ANTLR.** `parser/SqlOnFhir.g4` is this grammar and the tokens of section
3.4 as one ANTLR 4 grammar file, for a tool that is not written in Racket: a syntax highlighter,
an editor, a parser in Java, Python, JavaScript or Go. It is generated (`racket parser/antlr.rkt`)
and differs from the rules above in notation alone: `[x]` is written `x?`, a token in double
quotes is in single quotes, a rule's name has no hyphen (`sofFile`), and the first rule ends at
the end of the file. The three are one grammar: each can be written from either of the others,
and section 10 says how that is held.

## 5. What a statement means

A source text is any number of statements, separated by `;` (a `;` after the last is allowed). A
statement is a view, a query or a SQL view. Sections 5.1 to 5.8 are the view: it compiles to one
ViewDefinition, and this table says where each element of a ViewDefinition is written. Sections
5.9 to 5.12 are the query and the SQL view.

| ViewDefinition element | written as |
|---|---|
| `resource` | `FROM Patient`, after the outermost `SELECT` |
| `select` | `SELECT` and its items |
| `select.column`, `select.column.path`, `select.column.name` | an item: `path AS name`, or an element's name alone |
| `select.column.type` | `TYPE dateTime` after the column |
| `select.column.collection` | `COLLECTION` after the column (`NOT COLLECTION` for an explicit false) |
| `select.column.description` | `DESCRIPTION 'text'` after the column |
| `select.column.tag`, `select.column.tag.name`, `select.column.tag.value` | `TAG 'name' = 'value'` after the column, once for each tag |
| `select.select` | an item: `(SELECT …)` |
| `select.forEach` | `FROM path` in a parenthesised `SELECT` |
| `select.forEachOrNull` | `FROM path OR NULL` |
| `select.repeat` | `FROM REPEAT path, path` |
| `select.unionAll` | an item: `(SELECT … UNION ALL SELECT …)` |
| `where`, `where.path` | `WHERE path AND path` |
| `where.description` | `DESCRIPTION 'text'` after the condition |
| `constant`, `constant.name`, `constant.value[x]` | `DECLARE name = value` or `DECLARE name type = value` |
| `name` | `CREATE VIEW name` |
| every other element of the view itself (`status`, `url`, `title`, `fhirVersion`, `profile`, …) | `WITH (element = value)` after `CREATE VIEW` |

`resourceType` is not written: every statement is a ViewDefinition.

### 5.1 The query

The smallest statement is a query: what to select, and the resource type the view reads.

```sof
SELECT id, gender FROM Patient
```

```json
{"resourceType": "ViewDefinition",
 "resource": "Patient",
 "select": [{"column": [{"name": "id", "path": "id"}, {"name": "gender", "path": "gender"}]}]}
```

### 5.2 Columns

An item of a `SELECT` that is not in parentheses is a column: a path, and after `AS` the column's
name. A path that is a single word may stand without `AS`; the word is then both the path and the
name. Any other path needs `AS`.

After the name a column may say, in any order and each at most once (a `TAG` any number of times):
its `TYPE` (a type's name, a dotted element id such as `Observation.referenceRange`, or a url in
single quotes), `COLLECTION` (the column holds every value of its path, as a list), a
`DESCRIPTION`, and `TAG`s.

```sof
SELECT
  id,
  birthDate AS birth_date TYPE date DESCRIPTION 'as recorded',
  name.given AS given_names COLLECTION,
  gender TAG 'ansi/type' = 'CHARACTER VARYING'
FROM Patient
```

```json
{"resourceType": "ViewDefinition",
 "resource": "Patient",
 "select": [{"column": [{"name": "id", "path": "id"},
                        {"name": "birth_date",
                         "path": "birthDate",
                         "description": "as recorded",
                         "type": "date"},
                        {"name": "given_names", "path": "name.given", "collection": true},
                        {"name": "gender",
                         "path": "gender",
                         "tag": [{"name": "ansi/type", "value": "CHARACTER VARYING"}]}]}]}
```

### 5.3 A row for each item: `FROM` in a nested `SELECT`

An item in parentheses is a nested select. Its `FROM` says what its rows are made over:

| `FROM` | rows | ViewDefinition |
|---|---|---|
| none | one, over the same item as the enclosing select | no `forEach` |
| `FROM path` | one for each item of the path; none, no row | `forEach` |
| `FROM path OR NULL` | the same, but none gives one row of nulls | `forEachOrNull` |
| `FROM REPEAT path, path` | one for each item reached by following the paths to any depth | `repeat` |

Paths inside a nested select are relative to the item it is over. Nested selects nest.

```sof
SELECT
  id,
  (SELECT
     relationship.text AS relationship,
     (SELECT system, value FROM telecom OR NULL)
   FROM contact)
FROM Patient
```

```json
{"resourceType": "ViewDefinition",
 "resource": "Patient",
 "select": [{"column": [{"name": "id", "path": "id"}]},
            {"select": [{"forEachOrNull": "telecom",
                         "column": [{"name": "system", "path": "system"},
                                    {"name": "value", "path": "value"}]}],
             "forEach": "contact",
             "column": [{"name": "relationship", "path": "relationship.text"}]}]}
```

```sof
SELECT id, (SELECT linkId, text FROM REPEAT item, answer.item) FROM QuestionnaireResponse
```

```json
{"resourceType": "ViewDefinition",
 "resource": "QuestionnaireResponse",
 "select": [{"column": [{"name": "id", "path": "id"}]},
            {"repeat": ["item", "answer.item"],
             "column": [{"name": "linkId", "path": "linkId"}, {"name": "text", "path": "text"}]}]}
```

### 5.4 The order of items is the order of columns

The columns of the table are the items in the order written, left to right, whatever their kind.
A ViewDefinition's select holds its own columns first, then its nested selects, then its
`unionAll`; so the items compile like this:

1. The columns that come first are the select's own `column`.
2. After them, each `(SELECT …)` is one entry of the select's `select`.
3. After the first parenthesised item, a further run of columns is one entry of `select` too: a
   nested select of those columns alone.
4. A `UNION ALL` group is the select's `unionAll`, and is its last item (section 5.5).

The outermost `SELECT` has no select element of its own: a ViewDefinition's `select` is a list. Its
items compile by the same four steps, and the list is what they give, in order: its own columns as
one select of columns, then each nested select, then its `UNION ALL` group as one select.

```sof
SELECT id, (SELECT family FROM name), gender, birthDate FROM Patient
```

```json
{"resourceType": "ViewDefinition",
 "resource": "Patient",
 "select": [{"column": [{"name": "id", "path": "id"}]},
            {"forEach": "name", "column": [{"name": "family", "path": "family"}]},
            {"column": [{"name": "gender", "path": "gender"},
                        {"name": "birthDate", "path": "birthDate"}]}]}
```

Two runs of columns that touch are one run. To keep them as two selects, parenthesise the second;
a parenthesised `SELECT` without a `FROM` changes no rows.

```sof
SELECT id, (SELECT gender) FROM Patient
```

```json
{"resourceType": "ViewDefinition",
 "resource": "Patient",
 "select": [{"column": [{"name": "id", "path": "id"}]},
            {"column": [{"name": "gender", "path": "gender"}]}]}
```

### 5.5 `UNION ALL`

A parenthesised group of two or more selects joined by `UNION ALL` gives the rows of each, one
select after another. The selects name the same columns in the same order. The group is the
`unionAll` of the select it is an item of, and stands last among its items.

```sof
SELECT
  id,
  (SELECT system, value FROM telecom
   UNION ALL
   SELECT system, value FROM contact.telecom)
FROM Patient
```

```json
{"resourceType": "ViewDefinition",
 "resource": "Patient",
 "select": [{"column": [{"name": "id", "path": "id"}]},
            {"unionAll": [{"forEach": "telecom",
                           "column": [{"name": "system", "path": "system"},
                                      {"name": "value", "path": "value"}]},
                          {"forEach": "contact.telecom",
                           "column": [{"name": "system", "path": "system"},
                                      {"name": "value", "path": "value"}]}]}]}
```

A select of the group may itself hold anything a select may. For a group that is not last, or is
one of two, give it a select of its own: `(SELECT (… UNION ALL …))`.

### 5.6 `WHERE`

`WHERE` is followed by one or more conditions separated by `AND`; a resource is kept when every one
is true of it. Each condition is one entry of the ViewDefinition's `where`, and may be followed by
a `DESCRIPTION`. `AND` in capitals separates conditions; FHIRPath's lower-case `and` stays inside
one.

```sof
SELECT id FROM Observation
WHERE status = 'final' and value.exists() DESCRIPTION 'a finished reading'
  AND code.coding.exists(system = 'http://loinc.org')
```

```json
{"resourceType": "ViewDefinition",
 "resource": "Observation",
 "select": [{"column": [{"name": "id", "path": "id"}]}],
 "where": [{"path": "status = 'final' and value.exists()", "description": "a finished reading"},
           {"path": "code.coding.exists(system = 'http://loinc.org')"}]}
```

### 5.7 `DECLARE`: constants

`DECLARE` comes before `SELECT` and names values once; a path reads one as `%name`. A constant is
a name, optionally a type, `=` and a value. The types are the nineteen the standard allows:

```
base64Binary boolean canonical code date dateTime decimal id instant integer integer64 oid
string positiveInt time unsignedInt uri url uuid
```

Without a type the value says it:

| value | type | example |
|---|---|---|
| a string | `string` | `'http://loinc.org'` |
| digits | `integer` | `3` |
| a number with a fraction or an exponent | `decimal` | `2.5` |
| `true`, `false` | `boolean` | |
| a date literal | `date`, `dateTime` or `time`, by its form | `@2024-01-31` |

With a type, the value is written as that type is in FHIR JSON: a string for `code`, `date`, `uri`
and the like, a number for the numeric types.

```sof
DECLARE loinc = 'http://loinc.org',
        systolic code = '8480-6',
        since = @2024-01-01,
        ceiling decimal = 300
SELECT id
FROM Observation
WHERE code.coding.exists(system = %loinc and code = %systolic)
```

```json
{"resourceType": "ViewDefinition",
 "resource": "Observation",
 "constant": [{"name": "loinc", "valueString": "http://loinc.org"},
              {"name": "systolic", "valueCode": "8480-6"},
              {"name": "since", "valueDate": "2024-01-01"},
              {"name": "ceiling", "valueDecimal": 300}],
 "select": [{"column": [{"name": "id", "path": "id"}]}],
 "where": [{"path": "code.coding.exists(system = %loinc and code = %systolic)"}]}
```

### 5.8 `CREATE VIEW`: the name and the view's other elements

A statement may begin `CREATE VIEW`, the view's name, optionally `WITH (…)`, and `AS`. The name
is the ViewDefinition's `name`; a view without one is written `CREATE VIEW WITH (…) AS`, or as a
bare query when it has no other element either.

`WITH (…)` holds every other element of the view, by its name in the ViewDefinition: `status`,
`url`, `version`, `title`, `description`, `fhirVersion`, `profile`, `experimental`, `publisher`
and the rest. A value is JSON, with two conveniences: a string may be in single quotes, and an
object's keys need no quotes. So a list is `['4.0', '5.0']` and a complex element is written as
its JSON. The elements a statement writes itself (`name`, `resource`, `constant`, `select`,
`where`) are not accepted in `WITH`.

```sof
CREATE VIEW blood_pressures
  WITH (url = 'http://example.org/ViewDefinition/blood_pressures',
        status = 'draft',
        experimental = true,
        fhirVersion = ['4.0', '5.0'],
        contact = [{name: 'Data team', telecom: [{system: 'email', value: 'data@example.org'}]}])
AS
SELECT id FROM Observation
```

```json
{"resourceType": "ViewDefinition",
 "name": "blood_pressures",
 "url": "http://example.org/ViewDefinition/blood_pressures",
 "status": "draft",
 "experimental": true,
 "fhirVersion": ["4.0", "5.0"],
 "contact": [{"name": "Data team", "telecom": [{"value": "data@example.org", "system": "email"}]}],
 "resource": "Observation",
 "select": [{"column": [{"name": "id", "path": "id"}]}]}
```

### 5.9 `CREATE QUERY`: SQL over the tables

A view makes a table. A query is SQL over tables: it joins them, filters, groups and orders.
`CREATE QUERY` states one, and compiles to the standard's resource for it, a *SQLQuery* — a FHIR
Library that holds the SQL, names each table the SQL reads, and declares the query's parameters.

```sof-file
CREATE VIEW patients AS
SELECT getResourceKey() AS id, gender, birthDate AS birth_date
FROM Patient;

CREATE QUERY born_since (since date 'the earliest birth date')
  WITH (title = 'Women born on or after a date')
AS
SELECT id, birth_date
FROM patients
WHERE gender = 'female' AND birth_date >= :since
ORDER BY birth_date
```

The file states two resources: the view, and the query that reads it.

```json
[{
 "resourceType": "ViewDefinition",
 "url": "http://example.org/ViewDefinition/patients",
 "name": "patients",
 "resource": "Patient",
 "select": [
  {
   "column": [
    {
     "path": "getResourceKey()",
     "name": "id"
    },
    {
     "path": "gender",
     "name": "gender"
    },
    {
     "path": "birthDate",
     "name": "birth_date"
    }
   ]
  }
 ]
},
{
 "resourceType": "Library",
 "meta": {
  "profile": [
   "http://hl7.org/fhir/uv/sql-on-fhir/StructureDefinition/SQLQuery"
  ]
 },
 "name": "born_since",
 "title": "Women born on or after a date",
 "status": "draft",
 "type": {
  "coding": [
   {
    "system": "http://hl7.org/fhir/uv/sql-on-fhir/CodeSystem/LibraryTypesCodes",
    "code": "sql-query"
   }
  ]
 },
 "relatedArtifact": [
  {
   "type": "depends-on",
   "label": "patients",
   "resource": "http://example.org/ViewDefinition/patients"
  }
 ],
 "parameter": [
  {
   "name": "since",
   "use": "in",
   "documentation": "the earliest birth date",
   "type": "date"
  }
 ],
 "content": [
  {
   "extension": [
    {
     "url": "http://hl7.org/fhir/uv/sql-on-fhir/StructureDefinition/sql-text",
     "valueString": "SELECT id, birth_date\nFROM patients\nWHERE gender = 'female' AND birth_date >= :since\nORDER BY birth_date"
    }
   ],
   "contentType": "application/sql",
   "data": "U0VMRUNUIGlkLCBiaXJ0aF9kYXRlCkZST00gcGF0aWVudHMKV0hFUkUgZ2VuZGVyID0gJ2ZlbWFsZScgQU5EIGJpcnRoX2RhdGUgPj0gOnNpbmNlCk9SREVSIEJZIGJpcnRoX2RhdGU="
  }
 ]
}]
```

| Library element | written as |
|---|---|
| `type` | `CREATE QUERY`: the standard's code for a SQL query |
| `name` | `CREATE QUERY name` |
| `parameter` | `(name type 'documentation', …)` after the name; each is an input (`use` is `in`) |
| `relatedArtifact` | the tables the SQL reads: `USING table = 'canonical'`, or found (section 5.11) |
| `content` | `AS` and the SQL; `DIALECT 'name' AS` and the SQL for one database |
| every other element of the Library (`url`, `title`, `status`, `version`, `description`, …) | `WITH (element = value)`, as for a view (section 5.8) |

Two elements are written for you unless `WITH` says otherwise: `status` is `draft`, and
`meta.profile` claims the standard's SQLQuery profile. `WITH (status = null)` leaves one out.

**The SQL.** After `AS` stands the SQL, and the Library holds it as written: from its first token
to its last, with its line breaks, its spacing and the comments inside it. It ends at a `;`, at
`DIALECT`, or with the file. It is not FHIRPath and nothing in it is this language's: it is read
as tokens only to find where it ends, so a `;` inside a string does not end it. It must be one
statement that reads — it begins `SELECT`, `WITH` or `VALUES` — because that is what a query is.

SQL that these rules cannot hold is written between double quotes, as it is (`\"` for a double
quote, `\\` for a backslash): SQL with text that is no token of this language (a `#`, a
backslash, an `@` before a letter), with a `;` or a comment at its end, with the word `DIALECT`,
or with `//`, which begins a comment here and divides in some databases.

**Parameters.** A parameter has a name, a type and, optionally, its documentation; the SQL
writes it `:name`. The types are the six the standard says how to pass a value of:

```
string integer date dateTime boolean decimal
```

A `:name` in the SQL that the query does not declare is an error. A value is bound when the
query runs, never written into the SQL.

**Dialects.** A query's SQL is for every database. Where one database needs its own, `DIALECT
'name' AS` gives it, after the SQL for all (or alone, when there is none for all); a database
that knows its dialect takes that text, any other the first. The Library's content type says
which is which (`application/sql;dialect=postgresql`).

```sof-file
CREATE QUERY newest (n integer)
  USING patients = 'http://example.org/ViewDefinition/patients'
AS
SELECT id FROM patients ORDER BY birth_date DESC LIMIT :n
DIALECT 'tsql' AS
SELECT TOP (:n) id FROM patients ORDER BY birth_date DESC
```

```sof-canonical-file
CREATE QUERY newest (n integer)
  USING patients = 'http://example.org/ViewDefinition/patients'
AS
SELECT id FROM patients ORDER BY birth_date DESC LIMIT :n
DIALECT 'tsql' AS
SELECT TOP (:n) id FROM patients ORDER BY birth_date DESC;
```

### 5.10 `CREATE SQL VIEW`: a query other queries read

A *SQLView* is a Library of SQL that stands where a table stands: a query selects from it as from
a view. `CREATE SQL VIEW` states one. It is written as a query is, and takes no parameters.

```sof-file
CREATE VIEW patients AS
SELECT getResourceKey() AS id, gender, birthDate AS birth_date
FROM Patient;

CREATE SQL VIEW women AS
SELECT id, birth_date FROM patients WHERE gender = 'female';

CREATE QUERY oldest_women (n integer) AS
SELECT id FROM women ORDER BY birth_date LIMIT :n
```

Compiled, each statement says where the table it reads is:

```sof-canonical-file
CREATE VIEW patients
  WITH (url = 'http://example.org/ViewDefinition/patients')
AS
SELECT
  getResourceKey() AS id,
  gender,
  birthDate AS birth_date
FROM Patient;

CREATE SQL VIEW women
  WITH (url = 'http://example.org/Library/women')
  USING patients = 'http://example.org/ViewDefinition/patients'
AS
SELECT id, birth_date FROM patients WHERE gender = 'female';

CREATE QUERY oldest_women (n integer)
  USING women = 'http://example.org/Library/women'
AS
SELECT id FROM women ORDER BY birth_date LIMIT :n;
```

### 5.11 The tables a statement's SQL names

A Library names each table its SQL reads: the name the SQL uses, and the canonical url of the
ViewDefinition or SQLView that makes the table. There are three ways to say it.

- **`USING table = 'canonical'`**, with an optional third part, what the table is in words. This
  is the standard's own form, and the only one a statement needs when its tables are defined
  elsewhere.
- **By name, in the same file.** A word of the SQL that is the name of a view or a SQL view of
  the file is that statement (the example of section 5.10: nothing says where `patients` or
  `women` is). The statement read is said to be at `<base>/ViewDefinition/<name>` — a SQL view at
  `<base>/Library/<name>` — unless it states its own `url`; `<base>` is `http://example.org`
  unless whoever compiles the file gives another (a workspace gives its own).
- **A resource type** (section 5.12).

A table named with `USING` is never looked for. A table's name is a name SQL takes: letters,
digits and `_`, starting with a letter.

### 5.12 Resources as tables

A query may read FHIR's resources without a view having been written for them. In its SQL,

- `fhir.Patient p` is the Patient resources as a table called `p` (`AS p` reads the same; with
  no alias the table is called by its type, `Patient`);
- `p.` and, directly after it, a FHIRPath — names, calls, indexers, no space — is a column of
  that table: the value of the path for the row's resource.

```sof-file
CREATE QUERY hba1c_by_sex (code string 'the LOINC code of the test') AS
SELECT p.gender AS sex, count(*) AS tests, avg(o.value.ofType(Quantity).value) AS mean
FROM fhir.Patient p
JOIN fhir.Observation o ON o.subject.getReferenceKey(Patient) = p.getResourceKey()
WHERE o.code.coding.where(system = 'http://loinc.org').code.first() = :code
GROUP BY p.gender
```

Nothing here is new to the standard. The statement compiles to a ViewDefinition for each table,
with a column for each path the SQL reads, and to a query in plain SQL over them — what this
text says:

```sof-canonical-file
CREATE VIEW hba1c_by_sex_p
  WITH (url = 'http://example.org/ViewDefinition/hba1c_by_sex_p',
        status = 'draft')
AS
SELECT
  gender,
  getResourceKey() AS getResourceKey
FROM Patient;

CREATE VIEW hba1c_by_sex_o
  WITH (url = 'http://example.org/ViewDefinition/hba1c_by_sex_o',
        status = 'draft')
AS
SELECT
  value.ofType(Quantity).value AS value_ofType_value,
  subject.getReferenceKey(Patient) AS subject_getReferenceKey,
  code.coding.where(system = 'http://loinc.org').code.first() AS code_coding_where_code_first
FROM Observation;

CREATE QUERY hba1c_by_sex (code string 'the LOINC code of the test')
  USING hba1c_by_sex_p = 'http://example.org/ViewDefinition/hba1c_by_sex_p',
        hba1c_by_sex_o = 'http://example.org/ViewDefinition/hba1c_by_sex_o'
AS
SELECT p."gender" AS sex, count(*) AS tests, avg(o."value_ofType_value") AS mean
FROM hba1c_by_sex_p p
JOIN hba1c_by_sex_o o ON o."subject_getReferenceKey" = p."getResourceKey"
WHERE o."code_coding_where_code_first" = :code
GROUP BY p."gender";
```

The rules:

- A path is FHIRPath, checked as a view's paths are, and ends where SQL goes on: at a space, an
  operator, a comma, a closing bracket. It must give one value for a resource (`.first()` where
  an element repeats), as a view's column must.
- Each distinct path of an alias is one column, named by the names the path walks, joined by `_`
  (`name.family.first()` is `name_family_first`); the SQL is rewritten to select it,
  `p."name_family_first"`. Name it in SQL as you would any column: `… AS family`.
- The table of an alias is the ViewDefinition `<statement>_<alias>` (`q<n>_<alias>` for the n-th
  statement of the file when it has no name), at `<base>/ViewDefinition/…`, with the statement's
  status. A table nothing is read of (`SELECT count(*) FROM fhir.Patient p`) has the one column
  `id`.
- `p.*` is SQL's own: every column the statement reads of `p`.
- This is read in SQL written bare. SQL in double quotes is taken as it stands.

A row for each item of a repeating element (every name, every telecom) is what a view's nested
`SELECT … FROM` is for (section 5.3): write that view, and select from it by name.

## 6. Paths

### 6.1 What a path is

A path is the text of a FHIRPath expression. It stands in four places: a column, a condition of
`WHERE`, and after `FROM` in a nested select (once, or several times after `REPEAT`). The language
does not interpret it; it must be FHIRPath (a path that does not parse is an error, at the path),
and the standard's two functions `getResourceKey()` and `getReferenceKey()` and its `%rowIndex`
are available in it because the engine provides them.

### 6.2 Where a bare path ends

A path written without quotes runs from its first token to the last token before the one that
ends it: a keyword, a `,` or `)` that is not inside the path's own brackets, a `;`, or the end of
the text. Brackets `( )`, `[ ]` and `{ }` inside a path must balance.

The path the ViewDefinition holds is that text as written, with two adjustments: comments are
left out, and a line break (with the white space around it) counts as one space. So a long
expression can be laid out over several lines and commented:

```sof
SELECT
  name.where(use = 'official')   -- the legal name
      .family.first() AS family
FROM Patient
```

```json
{"resourceType": "ViewDefinition",
 "resource": "Patient",
 "select": [{"column": [{"name": "family", "path": "name.where(use = 'official') .family.first()"}]}]}
```

### 6.3 A path in double quotes

A path may instead be written in double quotes, and is then taken exactly as it is (section 3.3).
No element or type of FHIR is spelt like a keyword of this language, so a path seldom needs this.
It is there for exactness: a path that holds a comment of its own, a line break, or a word in
capitals that is a keyword here can still be written, so every ViewDefinition has a text.

```sof
SELECT "gender /* administrative */" AS gender FROM Patient
```

```json
{"resourceType": "ViewDefinition",
 "resource": "Patient",
 "select": [{"column": [{"name": "gender", "path": "gender /* administrative */"}]}]}
```

## 7. From a ViewDefinition back to text

Decompiling writes a ViewDefinition as a statement. **The law:** compiling the text a
ViewDefinition decompiles to gives that ViewDefinition back, equal as JSON. (`resourceType` is
always there after compiling; FHIR R6's `resourceDefinition`, which is not an element, is not
kept.) The text is another way to hold the same resource.

The decompiler writes one form, a clause and an item to a line, and chooses between ways of
writing by what compiles back:

- a column whose path is a single word that is also its name is written as that word;
- a path is written bare when its text, read as a bare path, is itself; otherwise in double quotes;
- a name that is not a word, or is spelt like a keyword, is written in backticks;
- a constant is written without its type when its value says it;
- a nested select of columns alone is written without parentheses when it follows a
  parenthesised item, and in parentheses otherwise (section 5.4);
- `WITH` lists the view's other elements in the order the standard's definition has them.

This is what the decompiler writes for the ViewDefinition of section 1:

```sof-canonical
CREATE VIEW patient_contacts
  WITH (title = 'How to reach each patient',
        status = 'active')
AS
SELECT
  getResourceKey() AS patient_id,
  name.where(use = 'official').family.first() AS family,
  (SELECT
     system,
     value
   FROM telecom OR NULL)
FROM Patient
WHERE active = true
```

**Queries and SQL views.** The same law holds of a SQLQuery and a SQLView: the Library decompiles
to one `CREATE QUERY` or `CREATE SQL VIEW` statement, and compiling it gives the Library back.
Its tables are written out (`USING`), whatever way the text it came from found them, and its SQL
is written as it is — bare when that reads back as itself, else in double quotes. A resource
named as a table (section 5.12) is never written back: what was derived from it is a
ViewDefinition and SQL over it, and those are what the text says.

## 8. What the language cannot say

A ViewDefinition holding one of these has no text, and decompiling it is refused with the reason:

- an `id`, `extension` or `modifierExtension` of a select, a column, a condition or a constant
  (those of the view itself are written in `WITH`);
- an empty list where a list is given (`"column": []`);
- a `unionAll` of a single select (a nested select says the same);
- a select with more than one of `forEach`, `forEachOrNull` and `repeat`, a constant without
  exactly one value, a view without a `resource`: none of these is a ViewDefinition by the
  standard's definition either.

A Library has no text when it is no SQLQuery or SQLView by the standard's profiles, or holds what a
statement has no place for: a parameter of a type other than the six, a parameter that is not an
input, a related artifact that is no dependency, a content that is not SQL or lacks its readable
copy, its SQL for one dialect written before its SQL for every database.

Three more limits are worth knowing. A view cannot refer to another view: a ViewDefinition reads
one resource type and nothing else (a query reads views). A statement says nothing about data, so
`run` takes the data from its arguments. And a view has only the ViewDefinition's own vocabulary:
no `JOIN`, `GROUP BY` or `ORDER BY`, because a ViewDefinition has none — those are SQL, and
`CREATE QUERY` is where SQL is written.

## 9. Errors

A problem is reported with the file, the line and the column where it is, and a message that says
what to write. There are three kinds.

**The text is not a statement.** The parser says the token it did not expect, or after which
token the statement ended.

```sof-refused
SELECT id, gender FROM
```
```text
1:19: the statement ends after `FROM`
```

A keyword written in lower case is the commonest of these, and is said:

```sof-refused
select id from Patient
```
```text
1:1: unexpected word `select` (keywords are written in capitals: `SELECT`; in lower case `select` is read as part of a path)
```

**A statement cannot be compiled.** The four things of section 4, and a path that is not FHIRPath.

```sof-refused
SELECT id,
  name.family
FROM Patient
```
```text
2:3: this column needs a name: write `name.family AS <name>`
```

```sof-refused
SELECT id, name.family. AS family FROM Patient
```
```text
1:12: the path "name.family." is not FHIRPath: the expression ends after `.`
```

**The result is not a ViewDefinition.** What compiles is held to the standard's definition of a
view, and to what the engine can tell without data; the problem is reported at the statement.

```sof-refused
SELECT id FROM Patient;

SELECT id AS `patient-id` FROM Patient
```
```text
3:1: not a valid ViewDefinition: select[0].column[0].name "patient-id" is not a name a database takes: letters, digits and _ only, starting with a letter
```

**A query's SQL.** The SQL is the database's to judge, and it does so when the query runs. What
can be told from the text is said when it is compiled: a parameter the query does not declare, SQL
that does not read, a path of a resource that is not FHIRPath.

```sof-refused
CREATE QUERY recent AS
SELECT id FROM patients WHERE birth_date >= :since
```
```text
2:1: the SQL reads `:since`, which is no parameter of the query: declare it — CREATE QUERY recent (since string)
```

```sof-refused
CREATE QUERY names AS
SELECT p.name.where(use = ).family FROM fhir.Patient p
```
```text
2:41: `p.name.where(use = ).family` reads "name.where(use = ).family", which is not FHIRPath: unexpected `)`
```

```sof-refused
CREATE QUERY tidy AS DELETE FROM patients
```
```text
1:22: the SQL is not one statement that reads: it begins SELECT, WITH or VALUES, and nothing follows a `;`
```

## 10. Files, commands, and how this document is held

**Files.** A source text is kept in a file ending `.sof`. What a file holds is told by how it
begins: `{` is a resource as JSON (a ViewDefinition, or a Library of SQL); anything else is source text. A first line
`#lang sql-on-fhir` makes the file a Racket module as well, which provides its views
(`resources`, `(->json)`) and prints them as JSON when run.

**Commands.**

```
sql-on-fhir run patients.sof data/ --format csv   # compile the first view and run it
sql-on-fhir run report.sof data/ --param since=1990-01-01
                                                  # a file with a query: run the query over its tables
sql-on-fhir run report.sof data/ --name women     # the statement of that name
sql-on-fhir compile patients.sof                  # the resources, as FHIR JSON
sql-on-fhir compile patients.sof -o out/          # each written to out/<name>.view.json (.library.json)
sql-on-fhir decompile patients.view.json          # a ViewDefinition, a query or a SQL view as source text
```

`run` runs one statement of a file: the one named, else the file's first query, else its first SQL
view, else its first view. The file's other statements are the tables that one may read; `--with
<file or directory>` names more.

**From Racket.** `(require sql-on-fhir)`: `sof->resources` (text to the resources it states),
`sof->views` (the ViewDefinitions among them), `read-sof` (the same, each checked as what it is,
with where it begins), `view->sof`, `library->sof`, `resource->sof` and `resources->sof` (back to
text).

**How the grammar is held.** What reads a text is written by hand, for speed: a tokenizer
(`parser/lexer.rkt`) and a recursive-descent parser with one function to a rule
(`parser/parse.rkt`). The grammar is PUBLISHED three ways — as a brag grammar
(`parser/grammar.rkt`), as the rules of section 4, and as an ANTLR file (`parser/SqlOnFhir.g4`)
— and its tokens as data (`parser/lexical.rkt`), as the rules of section 3.4 and as the ANTLR
file's lexer rules. None of the published forms is loaded to read a text; each is shown to be
the same grammar as the others and the grammar the hand-written code reads. That is checked,
not assumed. `parser/notation.rkt` has one abstract form of a grammar and, for each notation, a
reader and a writer; `parser/lexical.rkt` writes a token's rule in ANTLR's notation and reads it
back. `tests/grammar-test.rkt` fails when:

- a reader does not undo its writer — on this grammar and its tokens, on 2,000 grammars made
  at random, or on 2,000 token rules made at random;
- one of the kept texts is not exactly what its writer writes for what its reader reads;
- the three texts are not the same grammar, or the three statements of the tokens not the same
  rules. The one thing a notation says that the others cannot is brag's cut (`/`: a token the
  text must hold and the parse tree leaves out), which changes no sentence of the language; the
  grammars are compared without cuts;
- the other two texts, written from any one of the three, are not the kept ones;
- the parser in use and the parser brag builds from `parser/grammar.rkt` differ on a text: one
  reads it and the other does not, their trees are not the same token for token, or they
  refuse it at different tokens — for any of the 7,189 texts below that are tokens throughout
  (2,173 are read, 5,016 refused), or for ANY sequence of up to three tokens, one token of each
  of the 41 kinds (70,644 texts);
- the brag grammar written FROM the ANTLR file, built as a parser, reads or refuses a text
  the parser in use does not, or nests the rules another way (about 1,000 texts);
- the tokenizer in use gives other tokens than the lexical rules define, or finds text that is
  no token at another place — for any of 8,580 texts (this document's statements, the
  standard's views as section 7 writes them, 1,500 sentences derived at random from the
  grammar's own rules, each of those with one token removed, doubled, moved or replaced, and
  tokens and pieces of tokens in no order), or for ANY text of up to five characters of an
  alphabet holding each kind of character the rules tell apart (813,616 texts).

`tests/antlr-test.rkt` gives the grammar file to ANTLR 4.13.2 itself (where the tool is at hand:
it is not needed to use this package): the tool reads it with no error and no warning; the lexer
it generates gives the same tokens for each of the 8,580 texts; and of the 7,189 that are tokens
throughout, the parser it generates and the parser in use both read 2,173, nesting the rules the
same way in each, and both refuse 5,016, each at the same token.

**How this document is held.** `tests/language-test.rkt` fails when:

- the grammar of section 4 is not, rule for rule, the grammar in `parser/grammar.rkt`;
- the keywords of section 3.2 or the types of section 5.7 are not the lexer's and the compiler's,
  or the types are not the ones the standard's definition gives a constant;
- an example of this document does not compile to the JSON shown after it, is not a valid view, or
  an error example does not give the message shown; a file example (a query with what it reads)
  does not compile to the JSON, or mean the text, shown after it;
- the table of section 5 leaves out an element of the standard's ViewDefinition;
- the law of section 7 fails on a view of the standard's shared test suite, on one of the
  standard's own example views, on an example of this document, or on one of 600 views grown at
  random from every shape a select can take. Of the suite's 144 views and the standard's 10
  examples, 148 have a text and come back from it unchanged, among them every one that is a view
  by the standard's definition. The other 6 are views the suite expects to be refused: 5 have no
  text (no `resource`, a `forEach` that is a number, a constant without a value), and one has a
  path that is not FHIRPath, which the compiler refuses.
- the same law fails on a SQLQuery or SQLView: one of the standard's five example Libraries, a
  Library of this document's examples, or one of 400 grown at random (with and without a name,
  parameters of each type, tables, elements, SQL that is written bare and SQL that is not, SQL
  for one database).
