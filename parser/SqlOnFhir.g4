/*
 * SqlOnFhir.g4 — the SQL on FHIR source language (.sof files), as an ANTLR 4 grammar.
 *
 * GENERATED, do not edit: `racket parser/antlr.rkt` writes it from the language's two
 * definitions — parser/grammar.rkt (the parser rules, a brag grammar) and
 * parser/lexical.rkt (the lexer rules) — and tests/grammar-test.rkt holds it to them.
 * The tokenizer and the parser this package runs are written by hand (parser/lexer.rkt,
 * parser/parse.rkt); the tests hold them to this grammar: the same tokens, the same tree,
 * and a refused text refused at the same token. LANGUAGE.md says what a statement means.
 *
 * Three things about the tokens:
 *  - the keywords are written in capitals; FHIRPath's own words are lower case, so a path
 *    and the clauses around it never meet;
 *  - MEMBER is a `.` or a `%` and the word directly after it (`code.TYPE`, `%NULL`): one
 *    token, so a word in that place is never a keyword;
 *  - UNCLOSED_COMMENT is text no rule of the parser takes: a comment that does not end is
 *    an error, not a `/` and a `*` of a path.
 *
 * Five things the grammar leaves to the compiler (LANGUAGE.md, section 4): a column
 * without AS is one word; a union is the last item of its SELECT; a constant's type is one
 * of the primitive types; a bare word among WITH's values is true, false or null, and a
 * SYMBOL before a number is `-`; a MEMBER in a column's TYPE begins with `.`.
 */
grammar SqlOnFhir;

// ---- parser rules: parser/grammar.rkt, rule for rule ----

sofFile     : ((view | sqlView | sqlQuery) ';')* (view | sqlView | sqlQuery)? EOF ;
view        : header? declare? query ;
header      : CREATE VIEW name? elements? AS ;
name        : WORD | BACKTICK ;
elements    : WITH '(' element (',' element)* ')' ;
element     : WORD EQ value ;
value       : STRING | QUOTED | NUMBER | SYMBOL NUMBER | WORD | array | object ;
array       : '[' (value (',' value)*)? ']' ;
object      : '{' (member (',' member)*)? '}' ;
member      : (WORD | STRING | QUOTED) ':' value ;
declare     : DECLARE constant (',' constant)* ;
constant    : name WORD? EQ literal ;
literal     : STRING | NUMBER | SYMBOL NUMBER | WORD | ATLIT ;
query       : SELECT items? FROM WORD conditions? ;
conditions  : WHERE condition (AND condition)* ;
condition   : path description? ;
items       : item (',' item)* ;
item        : column | nested | union ;
nested      : '(' select ')' ;
union       : '(' select (UNION ALL select)+ ')' ;
select      : SELECT items? source? ;
source      : FROM each | FROM REPEAT repeat ;
each        : path (OR NULL)? ;
repeat      : path (',' path)* ;
column      : path (AS name)? (type | collection | description | tag)* ;
type        : TYPE (WORD MEMBER* | STRING) ;
collection  : NOT? COLLECTION ;
description : DESCRIPTION STRING ;
tag         : TAG STRING EQ STRING ;
path        : ptok+ | QUOTED ;
ptok        : WORD | MEMBER | NUMBER | STRING | BACKTICK | ATLIT | SYMBOL | EQ | group ;
group       : '(' inner* ')' | '[' inner* ']' | '{' inner* '}' ;
inner       : ptok | ',' | ':' ;
sqlQuery    : CREATE QUERY name? parameters? elements? using? bodies ;
sqlView     : CREATE SQL VIEW name? elements? using? bodies ;
parameters  : '(' parameter (',' parameter)* ')' ;
parameter   : name WORD STRING? ;
using       : USING dependency (',' dependency)* ;
dependency  : name EQ STRING STRING? ;
bodies      : AS sql dialect* | dialect+ ;
dialect     : DIALECT STRING AS sql ;
sql         : QUOTED | (SELECT | WITH | WORD) stok* ;
stok        : WORD | MEMBER | NUMBER | STRING | QUOTED | BACKTICK | ATLIT | SYMBOL | EQ | '(' | ')' | '[' | ']' | '{' | '}' | ',' | ':' | CREATE | VIEW | WITH | AS | DECLARE | SELECT | FROM | REPEAT | OR | NULL | UNION | ALL | WHERE | AND | TYPE | COLLECTION | NOT | DESCRIPTION | TAG | QUERY | SQL | USING ;

// ---- lexer rules: parser/lexical.rkt. The longest match is the token; of two rules that
// match the same text, the earlier. The marks ( ) [ ] { } , : ; are tokens by their own text.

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
