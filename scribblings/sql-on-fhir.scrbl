#lang scribble/manual
@; Text in @tt is shown exactly as written: no curly quotes, and "--" stays two hyphens.
@(require (only-in scribble/core [element literal-element]))
@(define (tt . text) (literal-element (quote tt) text))
@(require (for-label racket/base racket/contract sql-on-fhir/features sql-on-fhir/compile sql-on-fhir/sof sql-on-fhir/decompile sql-on-fhir/view sql-on-fhir/definition sql-on-fhir/operations sql-on-fhir/workspace))

@; a path shown inline, with its single quotes kept straight (plain @tt would curl them)
@(define (path . strs) (tt (literal (apply string-append strs))))

@title{sql-on-fhir: SQL on FHIR}

A FHIR record is a nested document. A patient holds a list of names, and each name a list of given
names; a blood pressure reading holds two measurements inside it. That shape suits passing records
between systems. It does not suit counting them: a spreadsheet, a database or a statistics package
wants a @italic{table}, where every row has the same columns and every cell holds one value.

@hyperlink["https://build.fhir.org/ig/FHIR/sql-on-fhir-v2/"]{SQL on FHIR} is the standard for
getting from one to the other. You write a @italic{ViewDefinition}: a short JSON file that says
which kind of record you want, which columns the table has, and where in the record each column's
value is found. The same file works in any tool that follows the standard.

This package runs a ViewDefinition over your FHIR data and prints the table, as CSV for a
spreadsheet or as JSON for a program. A mistake in the view is reported before anything runs.

Part of the @hyperlink["https://oloveluck.github.io/fhir/"]{fhir} family of FHIR languages and tools.

@table-of-contents[]

@section{What you can do with it}

@itemlist[
@item{@bold{Turn a folder of FHIR records into a table}: @secref["first"].}
@item{@bold{Get one row per record, or one row per repeated item} inside it, such as each phone
number or each measurement: @secref["rows"].}
@item{@bold{Keep only the records you want}: @secref["where"].}
@item{@bold{Make tables that join}, a table of readings and a table of patients sharing a patient
id: @secref["keys"].}
@item{@bold{Choose the output} for what reads it next, a spreadsheet, a database loader or another
FHIR system: @secref["formats"].}
@item{@bold{Use a view from a program}, as rows in Racket or as a FHIR operation over HTTP:
@secref["racket"] and @secref["operation"].}
@item{@bold{Write a view as text}, a short SQL-like file, in place of the JSON: @secref["text"].}
@item{@bold{Ask a question in SQL}, counting, grouping and joining, straight over the records or
over your views, with no view written by hand: @secref["queries"].}
@item{@bold{See everything the package does, as one list}, with what it does not do:
@secref["features"].}]

@section[#:tag "first"]{A first example}

@bold{1. Install} the tools as the @hyperlink["https://oloveluck.github.io/fhir/"]{family's front
page} describes. The command is then @tt{sql-on-fhir}. (With the
packages installed from source, @tt{raco sql-on-fhir} is the same command.)

@bold{2. Have some records.} The data is a folder of FHIR resources as JSON files, one record to a
file. Here it is two patients in @tt{data/}. Ann has two given names and two phone numbers; Bob has
one given name and no phone.

@verbatim|{{"resourceType": "Patient", "id": "ann", "gender": "female", "birthDate": "1974-12-25",
 "name": [{"family": "Lee", "given": ["Ann", "Marie"]}],
 "telecom": [{"system": "phone", "value": "555-0100", "use": "home"},
             {"system": "phone", "value": "555-0101", "use": "work"}]}

{"resourceType": "Patient", "id": "bob", "gender": "male", "birthDate": "1990-03-01",
 "name": [{"family": "Ortiz", "given": ["Bob"]}]}}|

@bold{3. Write a view}, @tt{patients.view.json}:

@verbatim|{{
  "resourceType": "ViewDefinition",
  "name": "patients",
  "status": "active",
  "resource": "Patient",
  "select": [
    {"column": [
      {"name": "id", "path": "getResourceKey()"},
      {"name": "family", "path": "name.family.first()"},
      {"name": "gender", "path": "gender"},
      {"name": "birth_date", "path": "birthDate"}]}
  ]
}}|

Reading it from the top:

@itemlist[
@item{@tt{resourceType} says this file is a ViewDefinition. @tt{name} is the table's name.
@tt{status} is required by the standard; write @tt{"active"}.}
@item{@tt{resource} is the kind of record the table is made from. Every Patient in the data becomes
a row; records of other kinds are passed over.}
@item{@tt{select} holds the columns. Each column has a @tt{name}, the heading it gets in the table,
and a @tt{path}, which says where its value is in the record.}
@item{A path is written in @italic{FHIRPath}, the small language FHIR uses to point into a record.
@tt{gender} is the record's @tt{gender}. @tt{name.family.first()} goes into the names, takes each
one's family name, and keeps the first. @tt{getResourceKey()} is the record's id.}]

@bold{4. Run it} over the folder:

@verbatim{
$ sql-on-fhir run patients.view.json data/ --format csv
id,family,gender,birth_date
ann,Lee,female,1974-12-25
bob,Ortiz,male,1990-03-01
}

One heading line, then one row for each patient, with the columns in the order the view lists them.
@litchar{--format csv} asks for comma-separated text, which a spreadsheet opens directly. The other
formats are in @secref["formats"].

@bold{5. Make a mistake.} Add a column for the given name, with the path @tt{name.given}. Ann has
two given names, and a cell holds one value, so the view is refused:

@verbatim{
$ sql-on-fhir run given.view.json data/ --format csv
sql-on-fhir: column given: path yields 2 items without collection=true
}

This is the central difficulty of flattening, and there are three ways out. Take one value
(@tt{name.given.first()}). Ask for a row per value (@secref["rows"]). Or say the cell may hold a
list, by adding @tt{"collection": true} to the column:

@verbatim|{
$ sql-on-fhir run given2.view.json data/
{"given":["Ann","Marie"],"id":"ann"}
{"given":["Bob"],"id":"bob"}
}|

@section[#:tag "text"]{A view as text}

The standard defines a view as JSON, and the rest of this manual explains views in that form,
because it is the form other tools read. You do not have to write it. This package also reads a
view as @italic{source text}: SQL's clauses, with a path into the record wherever SQL would have
an expression. A file of it ends in @tt{.sof}. This is the view of the first example:

@verbatim|{
-- patients.sof: one row to a patient
CREATE VIEW patients WITH (status = 'active') AS
SELECT
  getResourceKey() AS id,
  name.family.first() AS family,
  gender,
  birthDate AS birth_date
FROM Patient
}|

It runs as the JSON does:

@verbatim|{
$ sql-on-fhir run patients.sof data/ --format csv
id,family,gender,birth_date
ann,Lee,female,1974-12-25
bob,Ortiz,male,1990-03-01
}|

The text is a second way to write the same thing, and nothing more: it is turned into the
standard's JSON before anything runs, and the two forms turn into each other without loss.
@tt{sql-on-fhir compile patients.sof} prints the JSON a text states, and @tt{decompile} goes
the other way:

@verbatim|{
$ sql-on-fhir decompile bp_readings.view.json
CREATE VIEW bp_readings
  WITH (status = 'active')
AS
SELECT
  getResourceKey() AS id,
  subject.getReferenceKey(Patient) AS patient,
  effective.ofType(dateTime) AS date,
  (SELECT
     code.coding.code.first() AS code,
     value.ofType(Quantity).value AS value
   FROM component)
FROM Observation
WHERE code.coding.exists(system = 'http://loinc.org' and code = '85354-9')
}|

Each part of a view described in the next section has its place in the text:

@tabular[#:style 'boxed #:sep @hspace[2]
(list (list @bold{In the text} @bold{In the JSON} @bold{Section})
      (list @tt{FROM Patient} @tt{resource} @secref["columns"])
      (list @tt{path AS name} @elem{a column's @tt{path} and @tt{name}} @secref["columns"])
      (list @tt{(SELECT … FROM path)} @tt{forEach} @secref["rows"])
      (list @tt{FROM path OR NULL} @tt{forEachOrNull} @secref["rows"])
      (list @tt{WHERE path AND path} @tt{where} @secref["where"])
      (list @tt{DECLARE name = value} @tt{constant} "Naming a value once")
      (list @tt{(SELECT … UNION ALL SELECT …)} @tt{unionAll} "Stacking rows")
      (list @tt{FROM REPEAT path, path} @tt{repeat} "Stacking rows")
      (list @tt{CREATE VIEW name WITH (status = 'active') AS} @elem{@tt{name}, @tt{status} and the view's other parts} @secref["first"]))]

Two rules are worth knowing before you write one. The language's own words are written in
capitals (@tt{SELECT}, @tt{FROM}, @tt{AS}, @tt{WHERE}); the words of a path are lower case, so
the two cannot be confused. And a column that is just one part of the record (@tt{gender}) needs
no @tt{AS}; any longer path does, and the message says so:

@verbatim|{
$ sql-on-fhir run bad-column.sof data/
sql-on-fhir: bad-column.sof:2:3: this column needs a name: write `name.family AS <name>`
}|

The repository's @tt{LANGUAGE.md} is the definition of the language: every token, the grammar,
what each part compiles to, and what it cannot say. Its examples are compiled by the package's
tests. The grammar is also kept as an ANTLR 4 grammar file, @tt{parser/SqlOnFhir.g4}, for a tool
that is not written in Racket (an editor's highlighter, a parser in another language); it is
generated from the published grammar, and the tests give it to ANTLR and compare what its lexer
and parser answer with this package's own, which are written by hand for speed: the same tokens,
the same nesting of rules, and a refused text refused at the same token.

@section{Writing a view}

A view picks a kind of record, optionally filters it, and lists columns. This section takes those
one idea at a time. The format itself is defined by the
@hyperlink["https://build.fhir.org/ig/FHIR/sql-on-fhir-v2/"]{SQL on FHIR specification}; the paths
are @hyperlink["http://hl7.org/fhirpath/N1/"]{FHIRPath}.

@subsection[#:tag "columns"]{A column is a path}

A column's @tt{path} starts at the record and walks inward, one element name after another, with
dots between: @tt{birthDate}, @tt{name.family}, @tt{code.coding.code}. Where an element repeats, the
path gives every value, so you often finish with something that picks one:

@itemlist[
@item{@tt{name.family.first()}: the first of them.}
@item{@path{name.where(use = 'official').family}: only from the names that match a condition.}
@item{@path{telecom.where(system = 'phone').value.first()}: both together.}]

A path that finds nothing gives an empty cell (@tt{null} in JSON), not an error. A path that names
an element the record type does not have is refused, at its line and column in the file and with
the name you probably meant:

@verbatim|{
sql-on-fhir: patients.view.json:10:34: no element Patient.gendr (did you mean `gender`?) (the data is read as FHIR R6; --fhir-version 4.0.1 reads it as R4)
}|

The end of the message says which version of FHIR the records are read as (@secref["versions"]).

Some FHIR elements can hold one of several types, and are written with the type in their name: an
Observation's value is @tt{valueQuantity} or @tt{valueString}, its time @tt{effectiveDateTime} or
@tt{effectivePeriod}. In a path you write the plain name and then say which type you mean:
@tt{value.ofType(Quantity).value} is the number of a quantity, @tt{effective.ofType(dateTime)} a
single moment.

A column may also carry a @tt{description}, a @tt{type} and @tt{tag}s. They are kept in the view
for other tools and do not change the rows here.

@subsection[#:tag "rows"]{One row per record, or one per repeated item}

By default a view gives one row for each record. To get a row for each @italic{item} of a repeating
element instead (each phone number, each measurement in a panel), put those columns in a part of
the @tt{select} that says @tt{forEach}. This is @tt{phones.view.json}:

@verbatim|{{
  "resourceType": "ViewDefinition",
  "name": "phones",
  "status": "active",
  "resource": "Patient",
  "select": [
    {"column": [{"name": "id", "path": "getResourceKey()"}]},
    {"forEach": "telecom.where(system = 'phone')", "column": [
      {"name": "use", "path": "use"},
      {"name": "number", "path": "value"}]}
  ]
}}|

@verbatim{
$ sql-on-fhir run phones.view.json data/ --format csv
id,use,number
ann,home,555-0100
ann,work,555-0101
}

The @tt{select} now has two parts. The first has the columns that are about the whole record. The
second has a @tt{forEach} path, and its columns' paths start at each item that path finds, not at
the record: @tt{use} here is the phone's @tt{use}. The parts are combined, so each phone's row
also carries the patient's @tt{id}.

Bob is missing: he has no phone, so there is no item to make a row from. When you want every record
to appear at least once, write @tt{forEachOrNull} in place of @tt{forEach}. A record with no items
then gets one row with those cells empty:

@verbatim{
$ sql-on-fhir run phones-all.view.json data/ --format csv
id,use,number
ann,home,555-0100
ann,work,555-0101
bob,,
}

A part of a @tt{select} may contain a @tt{select} of its own, for a list inside a list (each given
name of each name). Inside a @tt{forEach}, @tt{%rowIndex} is the item's position, counted from 0.

@subsection[#:tag "where"]{Keeping only some records}

A @tt{where} is a filter: a path that is true or false for a record. Only the records for which it
is true make rows. This view lists the women:

@verbatim|{{
  "resourceType": "ViewDefinition",
  "name": "women",
  "status": "active",
  "resource": "Patient",
  "where": [{"path": "gender = 'female'"}],
  "select": [
    {"column": [
      {"name": "id", "path": "getResourceKey()"},
      {"name": "birth_date", "path": "birthDate"}]}
  ]
}}|

@verbatim{
$ sql-on-fhir run women.view.json data/ --format csv
id,birth_date
ann,1974-12-25
}

Text is written in single quotes. When @tt{where} lists several paths, a record must pass all of
them. A path that finds nothing counts as false. A path that gives something other than true or
false is a mistake in the view and is refused:

@verbatim{
sql-on-fhir: where path must resolve to a boolean, got (Ann Marie)
}

The usual filter on clinical records is by code: "only the blood pressure readings" is
@path{code.coding.exists(system = 'http://loinc.org' and code = '85354-9')}, as in the next example.

@subsection[#:tag "keys"]{Keys: tables that join}

Records point at one another: a reading names the patient it belongs to. Two functions, which exist
only in view paths, turn those links into values two tables share. @tt{getResourceKey()} is a
record's own id. @tt{getReferenceKey(Patient)} is the id of the patient a link names. So a table of
readings and a table of patients can be joined on them.

Here are two blood pressure readings for Ann. Each is one Observation with two @tt{component}s, the
systolic and the diastolic pressure, each with its own code:

@verbatim|{{"resourceType": "Observation", "id": "bp-1", "status": "final",
 "code": {"coding": [{"system": "http://loinc.org", "code": "85354-9"}]},
 "subject": {"reference": "Patient/ann"}, "effectiveDateTime": "2024-03-01T09:00:00Z",
 "component": [
   {"code": {"coding": [{"system": "http://loinc.org", "code": "8480-6"}]},
    "valueQuantity": {"value": 152, "unit": "mmHg", "system": "http://unitsofmeasure.org", "code": "mm[Hg]"}},
   {"code": {"coding": [{"system": "http://loinc.org", "code": "8462-4"}]},
    "valueQuantity": {"value": 95, "unit": "mmHg", "system": "http://unitsofmeasure.org", "code": "mm[Hg]"}}]}}|

The second, @tt{bp-2}, is a month later with 138 over 88. This view, @tt{bp.view.json}, makes a row
for each measurement:

@verbatim|{{
  "resourceType": "ViewDefinition",
  "name": "bp_readings",
  "status": "active",
  "resource": "Observation",
  "where": [{"path": "code.coding.exists(system = 'http://loinc.org' and code = '85354-9')"}],
  "select": [
    {"column": [
      {"name": "id", "path": "getResourceKey()"},
      {"name": "patient", "path": "subject.getReferenceKey(Patient)"},
      {"name": "date", "path": "effective.ofType(dateTime)"}]},
    {"forEach": "component", "column": [
      {"name": "code", "path": "code.coding.code.first()"},
      {"name": "value", "path": "value.ofType(Quantity).value"}]}
  ]
}}|

@verbatim{
$ sql-on-fhir run bp.view.json data/ --format csv
id,patient,date,code,value
bp-1,ann,2024-03-01T09:00:00Z,8480-6,152
bp-1,ann,2024-03-01T09:00:00Z,8462-4,95
bp-2,ann,2024-04-02T09:30:00Z,8480-6,138
bp-2,ann,2024-04-02T09:30:00Z,8462-4,88
}

The @tt{patient} column holds @tt{ann}, the same value as the @tt{id} column of the patients table
in @secref["first"]. @tt{getReferenceKey} reads links written the usual short way
(@tt{Patient/ann}); a link written as a full web address gives an empty cell.

@subsection{Naming a value once}

When the same code or text appears in several paths, give it a name under @tt{constant} and use it
as @tt{%name}. This view puts the two pressures side by side, one row per reading:

@verbatim|{{
  "resourceType": "ViewDefinition",
  "name": "bp_wide",
  "status": "active",
  "resource": "Observation",
  "constant": [{"name": "systolic", "valueCode": "8480-6"}, {"name": "diastolic", "valueCode": "8462-4"}],
  "where": [{"path": "code.coding.exists(system = 'http://loinc.org' and code = '85354-9')"}],
  "select": [
    {"column": [
      {"name": "patient", "path": "subject.getReferenceKey(Patient)"},
      {"name": "date", "path": "effective.ofType(dateTime)"},
      {"name": "systolic", "path": "component.where(code.coding.code = %systolic).value.ofType(Quantity).value"},
      {"name": "diastolic", "path": "component.where(code.coding.code = %diastolic).value.ofType(Quantity).value"}]}
  ]
}}|

@verbatim{
$ sql-on-fhir run bp-wide.view.json data/ --format csv
patient,date,systolic,diastolic
ann,2024-03-01T09:00:00Z,152,95
ann,2024-04-02T09:30:00Z,138,88
}

A constant's value is written with its type, as FHIR does: @tt{valueCode}, @tt{valueString},
@tt{valueInteger}, @tt{valueBoolean} and so on.

@subsection{Stacking rows, and lists inside lists}

Two more words cover the shapes that are left.

@tt{unionAll} stacks the rows of several alternatives that have the same columns. This view lists
each patient's phones and then their names, in one table:

@verbatim|{"select": [
  {"column": [{"name": "id", "path": "getResourceKey()"}],
   "unionAll": [
     {"forEach": "telecom", "column": [{"name": "kind", "path": "system"}, {"name": "text", "path": "value"}]},
     {"forEach": "name", "column": [{"name": "kind", "path": "'name'"}, {"name": "text", "path": "family"}]}]}
]}|

@verbatim{
id,kind,text
ann,phone,555-0100
ann,phone,555-0101
ann,name,Lee
bob,name,Ortiz
}

@tt{repeat} follows a path again and again, for records that nest to any depth. A filled-in
questionnaire holds items that hold items; @tt{{"repeat": ["item"], "column": […]}} gives a row for
every item at every level:

@verbatim{
id,link_id,text
qr1,1,About you
qr1,1.1,Smoker
qr1,1.2,Allergies
qr1,1.2.1,Penicillin
}

@subsection[#:tag "refused"]{When a view is refused}

A view is checked against the standard's own description of a ViewDefinition before it runs. Each
problem is one line, and the command exits with status 1.

@itemlist[
@item{@bold{A misspelt word of the format} (@tt{selct} for @tt{select}):
@verbatim{sql-on-fhir: not a valid ViewDefinition: ViewDefinition: unknown field selct (see https://build.fhir.org/ig/FHIR/sql-on-fhir-v2/viewdefinition.html#ViewDefinition)}}
@item{@bold{A value outside the allowed list} (@tt{status}, @tt{resource} and @tt{fhirVersion} each
have one; a status is @tt{active}, @tt{draft}, @tt{retired} or @tt{unknown}):
@verbatim{sql-on-fhir: not a valid ViewDefinition: "live" is not in the required value set for ViewDefinition.status (http://hl7.org/fhir/ValueSet/publication-status)}}
@item{@bold{A required part left out}: @tt{resource}, @tt{select}, a column's @tt{name} or
@tt{path}, the @tt{path} of a @tt{where}. The message says where it is missing and what it is:
@verbatim|{sql-on-fhir: not a valid ViewDefinition: the view has no `resource` (the type of resource the view reads, such as "Patient")
sql-on-fhir: not a valid ViewDefinition: select[0].column[2] has no `name` (the column's name in the table)}|
@tt{status} is the exception: a view without it runs, and a warning says it is missing
(@secref["limits"]):
@verbatim|{sql-on-fhir: warning: patients.view.json:1:1: no `status` (the standard requires it: "draft", "active", "retired" or "unknown")}|}
@item{@bold{A name a database would not take.} The view's own @tt{name}, a constant's and a
column's are letters, digits and @tt{_}, starting with a letter: the standard's rule, so that a view
makes a table anywhere. Two columns of one table cannot share a name either:
@verbatim|{sql-on-fhir: not a valid ViewDefinition: select[0].column[1].name "birth-date" is not a name a database takes: letters, digits and _ only, starting with a letter
sql-on-fhir: not a valid ViewDefinition: the column name `id` is used twice: the columns of a table are named apart}|}
@item{@bold{Two ways of making rows in one select.} A select takes one of @tt{forEach},
@tt{forEachOrNull} and @tt{repeat}; for a second, put a select inside the first:
@verbatim|{sql-on-fhir: not a valid ViewDefinition: select[0] has more than one of `forEach`, `forEachOrNull` and `repeat`: a select takes one}|}
@item{@bold{A path that is not FHIRPath} (here @tt{name.family.}, with a dot too many), whether or
not there are records to read:
@verbatim|{sql-on-fhir: not a valid ViewDefinition: the path "name.family." is not FHIRPath: the expression ends after `.`}|}
@item{@bold{A path to an element the record type does not have}, a misspelling or an element of
another FHIR version: refused when a column reads it from a record, as in @secref["columns"]. Where
nothing fails, the table is printed and the problem is a warning beside it (on the error stream, so
it does not end up in a file the table is written to). That happens when there are no records of
the view's kind, and when the path is a @tt{forEach}, which passes over what it does not find:
@verbatim|{sql-on-fhir: warning: meds.view.json:9:32: no element MedicationRequest.medicationCodeableConcept (the data is read as FHIR R6; --fhir-version 4.0.1 reads it as R4)}|}
@item{@bold{An empty cell where the record has a value.} Records are read tolerantly: an element
the FHIR version does not have, and a value that is not valid FHIR, are left out, and the cell that
reads them is empty. When that happens to something the view reads, a warning counts the records
and names the first. Here one of two blood pressure readings gives its date and time without a time
zone, which FHIR does not allow:
@verbatim|{sql-on-fhir: warning: 1 of 2 Observation resources holds a value at `effectiveDateTime` that is not valid FHIR and was not read (the first: Observation/bp-1: "2021-05-31T00:00:00" — a time needs a time zone, such as Z or +01:00)
id,date
bp-1,
bp-2,2021-06-14T09:30:00Z}|
Nothing is said about what the view does not read: a view of the same records that asks only for
their codes gets no warning.}
@item{@bold{A path that gives several values} for one cell: @tt{column given: path yields 2 items
without collection=true}. Narrow the path, use @tt{forEach}, or mark the column as a collection
(@secref["first"], step 5).}
@item{@bold{A record is missing from the rows}, with no message: a @tt{forEach} over an element the
record does not have drops it (@tt{forEachOrNull} keeps it), or a @tt{where} is false for it. To
see which, run a view with only that path as a column.}
@item{@bold{A file that is not JSON}: @tt{sql-on-fhir: view.json is not JSON: …}, with the place
reading stopped.}]

@section[#:tag "queries"]{Asking a question: queries}

A view makes a table. It cannot count, group, sort or join, because a ViewDefinition has no words
for those; they are SQL's. So a question is written in SQL, in a @tt{.sql} file, as you would write
it for any database. The standard has a resource for it, a @italic{SQLQuery}: a FHIR Library that
holds the SQL, the tables it reads and the parameters it takes. The file compiles to that Library,
and to the views the SQL needs; you write neither.

@subsection{A question over the records}

Here is @tt{by_sex.sql}, over the two patients of @secref["first"]:

@verbatim|{SELECT p.gender AS sex, count(*) AS patients, min(p.birthDate) AS eldest
FROM fhir.Patient p
GROUP BY p.gender
ORDER BY sex}|

@verbatim|{$ sql-on-fhir run by_sex.sql data/ --format csv
sex,patients,eldest
female,1,1974-12-25
male,1,1990-03-01}|

It is ordinary SQL (this package runs it in SQLite). Two things in it name FHIR:

@itemlist[
@item{@tt{fhir.Patient p} names the Patient records as a table called @tt{p}. Any kind of record
can stand there: @tt{fhir.Observation o}, @tt{fhir.Encounter e}.}
@item{@tt{p.gender} and @tt{p.birthDate} are FHIRPath, the same paths a view's columns use,
written directly after the table's name with no space: @tt{p.name.family.first()},
@tt{o.value.ofType(Quantity).value}. Each gives the value of the path for that row's record. A
path must give one value, so write @tt{.first()} where a part of the record repeats.}]

Records join as tables do, on the keys of @secref["keys"]:
@tt{JOIN fhir.Observation o ON o.subject.getReferenceKey(Patient) = p.getResourceKey()}.

@subsection{What the file becomes}

@tt{compile} runs nothing. It writes what the query is by the standard: a ViewDefinition for the
table, with a column for each path the SQL read, and the Library, its SQL rewritten to select from
that table.

@verbatim|{$ sql-on-fhir compile by_sex.sql -o out
out/by_sex_p.view.json
out/by_sex.library.json}|

Decompiling those two files shows the view as a view's text, and the Library as SQL again, with
the table it depends on said by the standard's annotation:

@verbatim|{$ sql-on-fhir decompile out/by_sex_p.view.json
CREATE VIEW by_sex_p
  WITH (url = 'http://example.org/ViewDefinition/by_sex_p',
        status = 'draft')
AS
SELECT
  gender,
  birthDate
FROM Patient

$ sql-on-fhir decompile out/by_sex.library.json
/*
@name: by_sex
*/
-- @relatedDependency: http://example.org/ViewDefinition/by_sex_p as by_sex_p
SELECT p."gender" AS sex, count(*) AS patients, min(p."birthDate") AS eldest
FROM by_sex_p p
GROUP BY p."gender"
ORDER BY sex}|

So another SQL on FHIR tool can take the two JSON files and run the same question.

@subsection{Parameters, views, and queries that build on each other}

A query may take parameters: write each @tt{:name} in the SQL and declare it in a comment with the
standard's annotation, @tt{-- @"@"param: name type}, the type @tt{string}, @tt{integer}, @tt{date},
@tt{dateTime}, @tt{boolean} or @tt{decimal}. Other annotations name the query (@tt{@"@"name}) and
give its title, description, version and status. A query may also read a view by its name; this
is @tt{report.sql}, over the view of @tt{patients.sof}:

@verbatim|{-- @param: day date patients born before this day
SELECT family, born
FROM patients
WHERE born < :day
ORDER BY born}|

@verbatim|{$ sql-on-fhir run report.sql data/ --with patients.sof --format csv --param day=1980-01-01
family,born
Lee,1974-12-25}|

@tt{--with} names files and folders whose views (and queries) are tables by their names. Write a
view, in place of @tt{fhir.Patient p}, when you need one row per repeated item (@secref["rows"])
or the same table in several queries. A @tt{.sql} file may hold several statements separated by
@tt{;}: @tt{CREATE VIEW women AS SELECT …} is a view of SQL (the standard's @italic{SQLView})
that the file's other statements select from by its name; @tt{run} runs the file's query, and
@tt{--name women} another statement.

@bold{A value set as a table.} "Whose status is one of these codes?" is a question about a
@italic{value set}, a named list of codes. Say which one, by its address, and it is a table with a
row for each code: @tt{system}, @tt{version}, @tt{code}, @tt{display}, @tt{inactive}. This is
@tt{status.sql}, over FHIR's own list of marital statuses:

@verbatim|{-- @relatedDependency: http://hl7.org/fhir/ValueSet/marital-status as statuses
SELECT p.getResourceKey() AS id, statuses.display AS status
FROM fhir.Patient p JOIN statuses ON statuses.code = p.maritalStatus.coding.first().code
ORDER BY 1}|

@verbatim{
$ sql-on-fhir run status.sql people.json --format csv --fhir-version 4.0.1
id,status
ann,Married
bob,Never Married
cy,Divorced
}

A @italic{concept map}, which says what a code is in another code system, is a table the same way,
with a row for each mapping: @tt{source_system}, @tt{source_code}, @tt{target_system},
@tt{target_code}, @tt{relationship}, and the versions and displays of both. Your own are found with
@tt{--with}, by address or by name. When the codes are not all at hand (LOINC and SNOMED CT are
not shipped), the query stops and says so; it never answers from part of a list. Both come from the
standard's @hyperlink["https://build.fhir.org/ig/HL7/sql-on-fhir/en/terminology-in-sql.html"]{draft},
not its published version, and may change with it.

A value given with @tt{--param} is handed to the database beside the SQL, never pasted into it. A
parameter not given is NULL, and @tt{run} says so on standard error. A mistake the text shows is
said before anything runs:

@verbatim|{sql-on-fhir: bad.sql:2:43: the SQL reads `:since`, which no annotation declares: -- @param: since string (or date, dateTime, integer, decimal, boolean)}|

A mistake only the database can see, such as a column that does not exist, is the database's
message when the query runs.

@section{Running it}

@subsection{Command line}

The command you will use is @tt{run}. The others are for people working on the package itself.

@tabular[#:style 'boxed #:sep @hspace[2]
(list (list @tt{sql-on-fhir run view.sof data/ [--format ndjson|json|csv|fhir] [--fhir-version 4.0.1|5.0.0|6.0.0-ballot4]} @elem{a view (source text, JSON, or a @hash-lang[] @tt{sql-on-fhir} module of any extension, which needs Racket) over a directory, Bundle or resource})
      (list @tt{sql-on-fhir run report.sql data/ [--param name=value] [--name statement] [--with file-or-folder]} @elem{a query in SQL (@secref["queries"]): with a value for each parameter; another statement by its name; more tables, from files and folders})
      (list @tt{sql-on-fhir run report.sql data/ [--patient Patient/id] [--limit n]} @elem{only that patient's records feed the tables (given again for several); at most @tt{n} rows})
      (list @tt{sql-on-fhir run report.sql --server url [--param name=value]} @elem{the query run by a FHIR server over its data (@secref["operation"])})
      (list @tt{sql-on-fhir compile report.sql [-o dir] [--with file-or-folder]} @elem{a query as the standard's resources (its SQLQuery, and a view for each record table), run against nothing; @tt{view.sof} likewise gives its views (@secref["text"])})
      (list @tt{sql-on-fhir decompile view.json} "a view as text; a SQL query or SQL view given as JSON, as SQL")
      (list @tt{sql-on-fhir features [<table>] [--json]} @elem{everything the package does, as a list (@secref["features"])})
      (list @tt{raco sql-on-fhir tck [-v]} @elem{the shared test suite, with its report; @tt{-v} prints each failure})
      (list @tt{raco sql-on-fhir regen} @elem{regenerate the ViewDefinition model from the specification's package in @tt{spec/}})
      (list @tt{raco sql-on-fhir check} "verify the generated model is current")
      (list @tt{raco sql-on-fhir fetch [--version v] [--tests-commit sha]} "download the specification's package and the test suite again (needs the network)"))]

The data given to @tt{run} is one of three things: a folder of JSON files, one record to a file; a
single file holding a @italic{Bundle}, which is FHIR's envelope for many records in one file; or a
single file holding one record. Only the records of the view's @tt{resource} kind are read; the
rest are ignored. With no data at all, you get the heading and no rows.

Exit status: 0 when the table was printed; 1 when the view was refused, a file was not JSON, a
@hash-lang[] @tt{sql-on-fhir} file did not compile, or the view failed on the data (each the reason
alone, with no trace of the program behind it), and when the test suite regresses; 2 when the
command was called wrongly, such as with a file that does not exist or a FHIR version it does not
read.

@subsection[#:tag "versions"]{Which FHIR version the data is read as}

FHIR comes in versions: R4 (4.0.1), R5 (5.0.0) and R6. Most elements are the same in all of them,
and records that use only those read the same whichever version is named; every other example in
this manual is like that. @tt{run} reads records as R6 unless @litchar{--fhir-version} says
@tt{4.0.1} or @tt{5.0.0}.

It matters when a view reads an element one version has and another does not. An R4
MedicationRequest names its drug in @tt{medicationCodeableConcept}; R5 replaced that with an
element called @tt{medication}, of another type. Here is one such R4 record, @tt{r4/m1.json}, and a
view over it, @tt{meds.view.json}:

@verbatim|{{"resourceType": "MedicationRequest", "id": "m1", "status": "active", "intent": "order",
 "medicationCodeableConcept": {"text": "metformin 500 mg"},
 "subject": {"reference": "Patient/ann"}}

{
  "resourceType": "ViewDefinition",
  "name": "meds",
  "status": "active",
  "resource": "MedicationRequest",
  "select": [
    {"column": [
      {"name": "patient", "path": "subject.getReferenceKey(Patient)"},
      {"name": "drug", "path": "medicationCodeableConcept.text"}]}
  ]
}}|

Read as R4, the drug is there. Read as R6, the element does not exist, and the message says so and
names the option:

@verbatim|{
$ sql-on-fhir run meds.view.json r4/ --format csv --fhir-version 4.0.1
patient,drug
ann,metformin 500 mg

$ sql-on-fhir run meds.view.json r4/ --format csv
sql-on-fhir: meds.view.json:9:32: no element MedicationRequest.medicationCodeableConcept (the data is read as FHIR R6; --fhir-version 4.0.1 reads it as R4)
}|

A path can also be right in both versions and mean different things in them. Written as
@tt{medication.ofType(CodeableConcept).text}, the @tt{drug} column is a valid path in R6 too, where
it finds nothing in an R4 record. The table is printed with the cell empty, and a warning says what
was in the records and not read:

@verbatim|{
$ sql-on-fhir run meds-both.view.json r4/ --format csv
sql-on-fhir: warning: 1 of 1 MedicationRequest resources holds `medicationCodeableConcept`, which was not read: FHIR R6 has no such element (the first: MedicationRequest/m1); --fhir-version 4.0.1 reads the data as R4
patient,drug
ann,
}|

So for R4 data, name the version.

A view can say which versions it is written for, in @tt{fhirVersion}. The option still decides how
the records are read; when the two disagree, a warning says so and names the option. With
@tt{"fhirVersion": ["4.0"]} on the sixth line of a view:

@verbatim|{
$ sql-on-fhir run r4.view.json data/ --format csv
sql-on-fhir: warning: r4.view.json:6:3: the view is for FHIR 4.0 (`fhirVersion`) and the data is read as FHIR R6; --fhir-version 4.0.1 reads it as R4
id,gender
ann,female
}|

@subsection[#:tag "formats"]{Output formats, and what each is for}

@litchar{--format} chooses how the same rows are written.

@tabular[#:style 'boxed #:sep @hspace[2]
(list (list @bold{format} @bold{what you get} @bold{use it for})
      (list @tt{csv} "a heading line, then one comma-separated line per row" "a spreadsheet, or a database's import command")
      (list @tt{ndjson} "one JSON object per line (the default)" "data tools that read a file line by line, and large outputs")
      (list @tt{json} "one JSON array holding every row" "a program that reads the whole answer at once")
      (list @tt{fhir} @elem{a FHIR @tt{Parameters} resource, one @tt{row} per row} "handing the rows to another FHIR system"))]

The same two patients as NDJSON:

@verbatim|{
$ sql-on-fhir run patients.view.json data/
{"birth_date":"1974-12-25","family":"Lee","gender":"female","id":"ann"}
{"birth_date":"1990-03-01","family":"Ortiz","gender":"male","id":"bob"}
}|

Three details matter when another program reads the output:

@itemlist[
@item{@bold{Column order.} CSV and @tt{fhir} keep the view's column order. In the two JSON formats
each row's keys are in alphabetical order; read them by name.}
@item{@bold{Empty cells.} An empty cell is nothing between the commas in CSV, @tt{null} in JSON,
and left out of the row in @tt{fhir}.}
@item{@bold{Types.} JSON keeps numbers as numbers, true and false as themselves, and a
@tt{collection} column as a list. CSV is text: a list is written as its JSON
(@tt{"[""Ann"",""Marie""]"}), a cell containing a comma or a quote is quoted, and lines end with a
carriage return and a line feed, as the CSV standard (RFC 4180) says.}]

Parquet, a format the specification also names, is not written.

@subsection[#:tag "lang"]{A view written as Racket forms}

The same view can be written in a file that starts with @tt{#lang sql-on-fhir}, as nested forms in
place of JSON. What you gain is earlier checking: the file is a Racket module, and a misspelt
element, a status outside its list or a path that is not FHIRPath stops it from compiling. This is
@tt{readings.sof}:

@verbatim|{#lang sql-on-fhir
(ViewDefinition
 (name "bp_readings") (status "active") (resource "Observation")
 (where (ViewDefinitionWhere (path "code.coding.exists(system = 'http://loinc.org' and code = '85354-9')")))
 (select (ViewDefinitionSelect
          (column (ViewDefinitionSelectColumn (name "patient") (path "subject.getReferenceKey(Patient)"))
                  (ViewDefinitionSelectColumn (name "date") (path "effective.ofType(dateTime)"))
                  (ViewDefinitionSelectColumn (name "systolic")
                    (path "component.where(code.coding.code = '8480-6').value.ofType(Quantity).value"))))))}|

It runs the same way, whatever the file is called. Such a file is a Racket program, so this needs
the packages installed from source, and the command is @tt{raco sql-on-fhir}:

@verbatim{
$ raco sql-on-fhir run readings.sof data/ --format csv
patient,date,systolic
ann,2024-03-01T09:00:00Z,152
ann,2024-04-02T09:30:00Z,138
}

@tt{racket readings.sof} prints the view as JSON, the form to give to another tool.

The forms are the specification's elements, in the form syntax of the family's @tt{fhir/r6}
language: @tt{ViewDefinition}; @tt{ViewDefinitionWhere}; @tt{ViewDefinitionSelect} (with
@tt{column}, a nested @tt{select}, @tt{forEach}, @tt{forEachOrNull}, @tt{repeat}, @tt{unionAll});
@tt{ViewDefinitionSelectColumn} (@tt{path}, @tt{name}, @tt{description}, @tt{collection},
@tt{type}, @tt{tag}); and @tt{ViewDefinitionConstant}. A mistake stops the file from compiling.
@tt{run} prints the message, which says where the mistake is (file, line and column) and names the
form, and exits with status 1:

@verbatim|{
$ raco sql-on-fhir run readings.sof data/
sql-on-fhir: readings.sof:3:41: ViewDefinition: unknown field ViewDefinition.resorce
  at: resorce
  in: (resorce "Observation")

$ raco sql-on-fhir run readings.sof data/
sql-on-fhir: readings.sof:3:30: ViewDefinition: "live" is not in the required value set for ViewDefinition.status (http://hl7.org/fhir/ValueSet/publication-status); valid codes: (active draft retired unknown)
  in: "live"

$ raco sql-on-fhir run readings.sof data/
sql-on-fhir: readings.sof:7:66: ViewDefinition: the path "effective.ofType(dateTime" is not FHIRPath: the expression ends after `dateTime`
  at: "effective.ofType(dateTime"
  in: (path "effective.ofType(dateTime")
}|

The last is a path with its closing bracket missing: every path in the file is read as FHIRPath
when the file compiles. Unlike a JSON view, this form also refuses a view that leaves out
@tt{status}.

The repository's @tt{examples/patient-demographics.rkt} is a view written this way.

@subsection[#:tag "racket"]{From a Racket program}

@racket[view-rows] takes a view as JSON and gives its rows, each a hash from column name to value.
Give it the records, or let it read them from the current @italic{data source}, the family's way
of naming where data is (a folder, records in memory, a server's store):

@racketblock[
(require json fhir/data-source (only-in sql-on-fhir/operations view-rows))
(define (read-file f) (call-with-input-file f read-json))
(define view (read-file "patients.view.json"))

(view-rows view (map read-file '("data/ann.json" "data/bob.json")))
(code:comment "=> (list (hasheq 'id \"ann\" 'family \"Lee\" 'gender \"female\" 'birth_date \"1974-12-25\")")
(code:comment "         (hasheq 'id \"bob\" 'family \"Ortiz\" 'gender \"male\" 'birth_date \"1990-03-01\"))")

(parameterize ([current-data-source (directory->data-source "data/")])
  (view-rows view))                  (code:comment "the same rows, from the folder")
]

A module written in @hash-lang[] @tt{sql-on-fhir} provides its views: @racket[resources] (the typed
ViewDefinitions), @racket[(->nodes)] (the same) and @racket[(->json)] (as JSON, what
@racket[view-rows] takes).

@racketblock[
(require (only-in "readings.sof" [->json views])
         fhir/data-source (only-in sql-on-fhir/operations view-rows))
(parameterize ([current-data-source (resources->data-source observations)])
  (view-rows (car (views))))
(code:comment "=> (list (hasheq 'patient \"ann\" 'date \"2024-03-01T09:00:00Z\" 'systolic 152) …)")
]

@subsection[#:tag "operation"]{As a FHIR operation}

The specification defines two @italic{operations}, named requests a FHIR system can answer:
@tt{$sql-run} runs one view and answers its rows, and @tt{$sql-export} runs several. Both are here
as procedures, built on the specification's own definitions, so a server can offer them and a
program can call them.

@racketblock[
(require fhir/operation fhir/data-source sql-on-fhir/operations)
(parameterize ([current-data-source (directory->data-source "data/")])
  ($sql-run view #:_format "csv")                       (code:comment "the view is the subject")
  (apply-operation "$sql-run" #:subjectCanonical "http://example.org/ViewDefinition/x" #:_format "fhir")
  ($sql-export #:subject (list view) #:_format "csv"))
]

@tt{$sql-run} answers CSV, NDJSON or JSON as a FHIR @tt{Binary} resource (the text, base64-encoded)
and @tt{fhir} as a @tt{Parameters} of rows. The view is given directly, or named by its url
(@tt{#:subjectCanonical}) or its reference (@tt{#:subjectReference}) and found in the data source.
The subject may also be a SQLQuery or a SQLView (@secref["queries"]): its SQL is run over the
tables it names, each found by its canonical url among what the caller holds
(@racket[current-held-artifacts]), what the program has registered, and the data source;
@tt{#:parameters} (a @tt{Parameters} resource) gives the query's parameters their values.
The data is the data source's, or records given with @tt{#:resource}. @tt{#:patient} keeps one
patient's records and @tt{#:group} those of a Group's members (a patient or a group the data source
does not hold is refused), @tt{#:_since} those updated after a time, @tt{#:_limit} the first rows,
and @tt{#:header "false"} leaves the heading out of CSV.

A view that is refused, or that fails on the data, raises @tt{exn:fail:operation} carrying an
@tt{OperationOutcome}, FHIR's resource for reporting a problem. Its code is @tt{invalid} for a view
that is refused, @tt{processing} for a path with several values for one cell, and
@tt{not-supported} for what the specification defines and this package does not do
(@secref["limits"]).

@tt{$sql-export} answers at once with a @tt{Parameters} resource: an @tt{exportId}, the status
@tt{completed}, and one @tt{output} per view with its result inside as a @tt{Binary}. An output is
named by its subject's @tt{name}, else by the view's; two outputs of one name are refused.

To offer both over HTTP, fhir-server serves any operation value:

@racketblock[
(require fhir/data-source sql-on-fhir/operations (only-in fhir/capability/operations serve-operations))
(parameterize ([current-data-source (directory->data-source "data/")])
  (serve-operations (list $sql-run $sql-export) #:port 8080))
]

A @tt{POST} of a @tt{Parameters} resource to @tt{/$sql-run}, holding the view as
@tt{subjectResource} and @tt{_format} @tt{csv}, is then answered with the CSV.

A server generated from a guide (@tt{fhir-server serve-ig}) serves the two
operations over its own store when it is asked to, and says so in its @tt{/metadata}:

@verbatim{
fhir-server serve-ig guide/ --db clinic.db --port 8080 --operation '$sql-run' --operation '$sql-export'
}

@tt{run} with @tt{--server} sends a view or a query to such a server, or to any that offers
@tt{$sql-run}, as the operation's own inputs: the view or the query inline
(@tt{subjectResource}), every view and SQL view it reads as @tt{context}, @tt{--param} as
@tt{parameters}, and @tt{--format}, @tt{--patient} and @tt{--limit}. The server reads its own data,
so no data is given on the command line. The rows are printed as the server sends them:

@verbatim{
$ sql-on-fhir run by_sex.sql --server http://localhost:8080 --param born_before=1989-01-01 --format csv
sex,n
female,1
male,1
}

What the server refuses is said in its own words, and the command exits 1:

@verbatim{
$ sql-on-fhir run by_sex.sql --server http://localhost:8080 --param born_before=soon
sql-on-fhir: http://localhost:8080 answered 400: `parameters`: `born_before` is declared date, and "soon" is no date
}

@section{For an AI agent, and in an editor}

@itemlist[
@item{@bold{For an agent.} In an
@hyperlink["https://oloveluck.github.io/fhir/fhir-mcp/index.html"]{fhir-mcp} workspace a
@tt{*.view.json} file is a ViewDefinition, checked as it is written: a path naming an element the
record type lacks is reported at its place in the file, with the nearest name. @tt{run} gives the
view's rows over the workspace's data. @tt{explain} of one record shows the rows that record alone
produces, the rows it would produce without the @tt{where}, and whether each @tt{where} holds for
it. Every view is also a table that the workspace's SQL queries can read, which is where the SQL in
the name comes in. The repository's @tt{guide.md} is the format written for an agent to read
(fhir-mcp serves it as @tt{learn://sql-on-fhir}), and @tt{.claude/skills/sql-on-fhir} is the same
workflow for an agent using the command line.}
@item{@bold{In an editor.} The family's language server does not cover views. A JSON view is
checked when it runs; a @hash-lang[] @tt{sql-on-fhir} file is checked when it compiles.}]

@section[#:tag "features"]{Everything it does, as a list}

The standard is three things: the parts of a view, what a path inside a view may call, and two
operations that run views. @tt{sql-on-fhir features} lists each of them part by part and says
what this package does with it, then what the package adds: what makes it refuse a view, what it
warns about, its commands, what a Racket program can call, what a fhir-mcp workspace gets, and what
it does not do. Every row names the definition in the source that does the work, and the files of
the standard's test suite that try it.

The list has twelve tables. Name one to see it alone (@tt{view}, @tt{path}, @tt{sql-run},
@tt{sql-run-answers}, @tt{sql-export}, @tt{sql-export-answers}, @tt{refusals}, @tt{warnings},
@tt{run}, @tt{racket}, @tt{workspace}, @tt{not-done}); @tt{--json} prints the rows as JSON.

@verbatim|{
$ sql-on-fhir features path
SQL on FHIR, as this package does it. Each row: what is done with it, what you write, what it does;
then the definition to read and the shared suite's files that try it.
  yes: done as the specification says
  partly: done in part
  unused: accepted and kept; nothing is computed from it
  refused: refused, with the reason
  no: not done
  own: this package's own

In a path — what a column's, a where's, a forEach's or a repeat's path may call and name
  yes      FHIRPath
           every path is FHIRPath, run by the family's fhirpath engine: the whole language, not only the subset the specification requires of an implementation
           [view.rkt `eval-expr`; suite: fhirpath, fhirpath_numbers, fn_boundary, fn_empty, fn_extension, fn_first, fn_join, fn_oftype, logic]
  yes      getResourceKey()
           the key of the resource: its id
           [view.rkt `resource-key`; suite: fn_reference_keys]
  yes      getReferenceKey([Type])
           the key a reference points to: the id of a relative reference (Patient/p1 gives p1); with a type, of references to that type only
           [view.rkt `reference-key`; suite: fn_reference_keys]
  yes      %rowIndex
           the position, from 0, of the current item in the nearest forEach, forEachOrNull or repeat
           [view.rkt `rows-over`; suite: row_index]
  yes      %<constant>
           a constant of the view, by its name; a name the view does not define is an error
           [view.rkt `constants-env`; suite: constant, constant_types]
}|

The first word of a row is what is done with the thing. @tt{unused} means it is accepted and
nothing is computed from it, as with a column's description; @tt{refused} means the view or the
call is turned down with the reason; @tt{own} marks what is this package's and not the standard's.

The list is a file of the package, @tt{features.rkt}, and the package's tests hold it to the
standard's own definitions: an element of a view, a parameter of an operation or an output format
that the standard defines and the list does not name fails them, and so does a row that names a
definition the source does not have.

@section[#:tag "limits"]{Limits}

@itemlist[
@item{@bold{The database is SQLite, in memory, for the length of one command.} A query's SQL is run
there, over tables made from your views (@secref["queries"]); nothing is kept. SQL a Library
carries for another database's dialect is kept and not run here; a @tt{.sql} file says SQL for
every database. Each table a query reads is made whole before the SQL runs: a query over a very large folder
reads every record of the kinds it names.}
@item{@bold{A path in a query gives one value.} @tt{p.name.given} of a patient with two given
names fails, as a view's column would; write @tt{.first()}, or write a view with a row for each
item (@secref["rows"]) and select from it.}
@item{@bold{The command line reads data as FHIR R6 unless told otherwise}
(@secref["versions"]), and it does not look at the records to find out. A path to an element the
version does not have gets a message, and so does an element of the records that the version does
not have, when the view reads it (@secref["versions"]). Both are warnings: the table is still
printed, with those cells empty. (A fhir-mcp workspace reads data in the workspace's own FHIR
version.)}
@item{@bold{A value that is not valid FHIR is not read}, and its cell is empty: a date and time
written without a time zone (@tt{2021-05-31T00:00:00}) is one. A warning says so when the view
reads that element (@secref["refused"]); the value itself is not repaired.}
@item{@bold{The warnings about data are the command line's and the workspace's.} A program that
calls @racket[view-rows] or @tt{$sql-run} gets the rows alone, unless it sets
@racket[current-read-log] and reads what was left out from it.}
@item{@bold{@tt{$sql-run}} runs a ViewDefinition, a SQLQuery or a SQLView. Reading from an
external @tt{source} and Parquet output are answered @tt{not-supported}.}
@item{@bold{@tt{$sql-export}} finishes at once, with the results inside its answer as Binaries.
There is no background job, polling, cancellation or download address.}
@item{@bold{Columns.} A column's @tt{type} is not checked against the values its path gives, and
not used to convert them; the standard says an implementation should report a mismatch, and a
value that is not a simple one without a @tt{type}. A @tt{tag} is kept and not used.}
@item{@bold{@tt{fhirVersion} and @tt{profile} do not choose anything.} A view's @tt{fhirVersion} is
compared with the version the data is read as, and a difference is a warning
(@secref["versions"]); the option, or the workspace, decides. Whether the records conform to a
view's @tt{profile} is not checked.}
@item{@bold{@tt{status} is not insisted on.} The standard requires it, and a JSON view without it
runs all the same, with a warning: 33 of the 133 views the standard's own test suite expects to run
leave it out, so refusing them would fail that suite. Every other required part is asked for
(@secref["refused"]), and the @hash-lang[] @tt{sql-on-fhir} form asks for @tt{status} too.}
@item{@bold{A query in a workspace.} A fhir-mcp workspace's @tt{.sql} files are its own SQL over
its views; they do not read @tt{fhir.<Type>} as a table yet. Use the command line or
@racket[sql->resources] for that.}
@item{@bold{Value sets and concept maps as tables} follow a draft of the standard. A concept map in
the form FHIR had before R5 (@tt{equivalence}, not @tt{relationship}) is refused. A fhir-mcp
workspace's own SQL does not have these tables yet.}
@item{@bold{References.} @tt{getReferenceKey()} reads relative references (@tt{Patient/ann}); an
absolute address gives an empty cell.}]

@section[#:tag "words"]{Words used here}

@itemlist[
@item{@bold{FHIR}: the health-care standard for records exchanged between systems.
@bold{Resource}: one record of a given kind (a Patient, an Observation), written as JSON.}
@item{@bold{Bundle}: one FHIR file that holds many resources.}
@item{@bold{R4}, @bold{R5}, @bold{R6}: versions of FHIR (4.0.1, 5.0.0, and 6.0.0 as it stands in ballot).
A few elements differ between them.}
@item{@bold{SQLQuery}, or @bold{query}: the standard's resource for a SQL statement over the
tables views make, a FHIR Library holding the SQL, the tables it reads and its parameters. A
@bold{SQLView} is the same, read by other queries as a table (@secref["queries"]).}
@item{@bold{ViewDefinition}, or @bold{view}: the JSON file that describes a table over one kind of
resource: its filters and its columns.}
@item{@bold{Column}: a name and a path; @bold{row}: one line of the table, for one resource or one
item inside it.}
@item{@bold{FHIRPath}: the language of every path, for pointing at values inside a resource
(@tt{name.family.first()}).}
@item{@bold{@tt{forEach}}, @bold{@tt{forEachOrNull}}: make a row per item of a repeating element;
the second keeps a resource that has none. @bold{@tt{where}}: a filter on resources.
@bold{@tt{unionAll}}: stack alternatives. @bold{@tt{repeat}}: follow a path to any depth.}
@item{@bold{Collection}: a column whose cell may hold a list.}
@item{@bold{Constant}: a named value a view's paths use as @tt{%name}.}
@item{@bold{Key}: a value two tables share so they can be joined: a resource's id
(@tt{getResourceKey()}) and the id a reference names (@tt{getReferenceKey()}).}
@item{@bold{Choice element}: an element that can hold one of several types, written with the type in
its name (@tt{valueQuantity}); in a path, @tt{value.ofType(Quantity)}.}
@item{@bold{Value set}: a fixed list of allowed codes, such as the four a @tt{status} may be.}
@item{@bold{CSV}: comma-separated text, one row per line. @bold{NDJSON}: one JSON object per line.}
@item{@bold{The specification}, or @bold{IG} (implementation guide): the published SQL on FHIR
standard. Its @bold{package} is the machine-readable copy this tool's model is generated from.}
@item{@bold{Operation}: a named request a FHIR system answers, written with a dollar sign
(@tt{$sql-run}). @bold{Parameters}, @bold{Binary}, @bold{OperationOutcome}: the FHIR resources for
an operation's inputs and outputs, for raw content, and for a reported problem.}
@item{@bold{Canonical}: the url that names a definition such as a view, wherever it is stored.}
@item{@bold{Data source}: the family's value for "where the data is": a folder, resources in
memory, or a server's store.}]

@section{How it is tested}

@itemlist[
@item{The test suite the SQL on FHIR project publishes for implementations to share: 144 of 144
tests give the expected rows, and every view the suite calls invalid is refused.
@tt{raco sql-on-fhir tck} runs it.}
@item{The ten ViewDefinitions the specification's package publishes as its examples are each
accepted as published, and no rule this package holds a view to refuses a view the suite runs.}
@item{The ViewDefinition model is generated from the specification's published package (version
3.0.0-ballot), not written by hand, so what a view may contain is what the standard says.
@tt{raco sql-on-fhir check} verifies the generated files are current.}
@item{Every view in the repository's @tt{guide.md} is checked by the tests, and its examples give
the rows the text states. This manual is rendered by a test that fails on a broken reference.}
@item{The command is run by a test as you would run it, which checks what it prints and its exit
status: the refusals and warnings quoted in this manual, and R4 data read as R4.}]

@tt{raco test .} in the repository runs all of it. The repository's @tt{TESTING.md} says where the
suite and the package come from and how to run each check. Both are copied into the repository
unchanged: the specification's package under the CC0-1.0 licence, the test suite under MIT, as this
package is.

@section{Reference}

@subsection[#:style 'unnumbered]{@hash-lang[] @tt{sql-on-fhir}}
@defmodulelang[sql-on-fhir]

Each top-level form builds a typed ViewDefinition; the module provides @racket[resources],
@racket[(->nodes)] and @racket[(->json)].

@subsection[#:style 'unnumbered]{@tt{sql-on-fhir}}
@defmodule[sql-on-fhir #:no-declare]

@racket[(require sql-on-fhir)] provides everything the modules below provide, but
@racketmodname[sql-on-fhir/workspace]'s: the source text's functions, the two operations and @racket[view-rows], the formats,
the read log, @racket[read-view], the engine, and the feature list. It loads the view model, which
is built over FHIR R6. A program that reads data as R4 or R5 loads that version's types first and
keeps them, and only then loads this module:

@verbatim|{
(require fhir/r4/schemas (only-in fhir/model/registry pin-registered-types!))
(pin-registered-types!)
(define view-rows (dynamic-require 'sql-on-fhir 'view-rows))
}|

With that, a column reading R4's @tt{medication.ofType(CodeableConcept).text} has its value;
without it the record is read as R6, which has no such element, and the cell is empty.

@subsection[#:style 'unnumbered]{@tt{sql-on-fhir/compile}}
@defmodule[sql-on-fhir/compile]

Source text (@secref["text"]) to the views it states.

@defproc[(sof->views [text string?] [source any/c #f]) (listof hash?)]{
The ViewDefinitions a source text states (@secref["text"]), as JSON. A problem
of the text is raised as an @tt{exn:fail:diagnostic} at its line and column; @racket[source] names
the file in it. This translates and checks the text; whether each result is a view by the
standard's definition is @racket[read-sof]'s to say.}
@defstruct[compiled ([view hash?] [loc any/c])]{A compiled statement: its ViewDefinition, and where the statement begins.}
@defproc[(compile-sof [text string?] [source any/c #f]) (listof compiled?)]{As @racket[sof->views], each view with its place.}
@subsection[#:style 'unnumbered]{@tt{sql-on-fhir/sof}}
@defmodule[sql-on-fhir/sof]

@defproc[(read-sof [text string?] [source any/c #f]) (listof compiled?)]{
As @racket[compile-sof], and each result held to what a view is: the standard's definition
(@racket[read-view]) and what the engine refuses before it reads data. A problem is raised at the
statement it is about.}
@defproc[(source-text? [text string?]) boolean?]{
Whether a file's text is source text: it is, unless it begins (after white space, comments and a
@hash-lang[] line) with @tt["{"], @tt{[} or @tt{(}.}
@subsection[#:style 'unnumbered]{@tt{sql-on-fhir/decompile}}
@defmodule[sql-on-fhir/decompile]

@defproc[(view->sof [view hash?]) string?]{
A ViewDefinition as the statement that compiles to exactly it. Raises
@racket[exn:fail:unwritable] when the view holds something the language has no place for (an
element's own id or extensions below the top level, an empty list).}
@defproc[(views->sof [views (listof hash?)]) string?]{Several, as one file's text: each statement ended by @tt{;}.}
@defstruct[(exn:fail:unwritable exn:fail:user) ()]{What these raise, the message saying what cannot be written.}

@subsection[#:style 'unnumbered]{@tt{sql-on-fhir/script}}
@defmodule[sql-on-fhir/script]

A @tt{.sql} file (@secref["queries"]) to the standard's resources, and back.

@defproc[(sql->resources [text string?] [source any/c #f] [#:canonical base string? default-canonical]
                         [#:tables tables (hash/c string? string?) (hash)]) (listof hash?)]{
The resources a SQL file states, as JSON, in its order: a SQLQuery for each query, a SQLView for
each @tt{CREATE VIEW}, and before a Library the ViewDefinitions derived for the records its SQL
names as tables (@tt{fhir.<Type> alias}). Nothing is run. @racket[base] is where a view another
statement reads is said to be; @racket[tables] are the tables known besides the file's own, each a
name and the canonical url of its ViewDefinition or SQL view. A problem is raised as an
@tt{exn:fail:diagnostic} at its line and column.}
@defproc[(compile-sql [text string?] [source any/c #f] [#:canonical base string? default-canonical]
                      [#:tables tables (hash/c string? string?) (hash)])
         (values (listof scripted?) (listof any/c))]{
As @racket[sql->resources], each resource with where its statement begins, and the warnings the
standard asks a builder to give about annotations (one it does not define, a type that is none of
the six).}
@defstruct[scripted ([resource hash?] [loc any/c])]{A compiled statement's resource and its place.}
@defthing[default-canonical string?]{@tt{"http://example.org"}.}
@defproc[(library->sql [library hash?]) string?]{
A SQLQuery as the standard's annotated SQL file, a SQLView as @tt{CREATE VIEW name AS} its SQL;
compiled again, each is the same Library (a query but for its SQL, which the standard defines as
the file's text). A Library with an element no annotation names is refused, by name.}
@defproc[(resources->sql [libraries (listof hash?)]) string?]{Several, as one file: statements separated by @tt{;}.}

@subsection[#:style 'unnumbered]{@tt{sql-on-fhir/features}}
@defmodule[sql-on-fhir/features]

@defstruct[feature ([area symbol?] [names (listof string?)] [state symbol?] [where (or/c list? #f)] [suite (listof symbol?)] [what string?])]{
One row of the list (@secref["features"]): the table it belongs to; the thing as it is written
(an element's path below @tt{ViewDefinition}, a parameter's name, a command's usage line); what is
done with it, one of @racket['yes], @racket['partly], @racket['unused], @racket['refused],
@racket['no] and @racket['own]; the file and the definition that does it, or @racket[#f]; the
files of the shared test suite that try it; and a sentence.}
@defstruct[table ([area symbol?] [title string?] [intro string?])]{A table of the list, with the heading it is printed under.}
@deftogether[(
@defthing[features (listof feature?)]
@defthing[tables (listof table?)]
@defthing[states (listof (cons/c symbol? string?))]
@defproc[(features-of [area symbol?]) (listof feature?)])]{
Every row, table by table; the tables in order; the states with what each means; the rows of one
table.}
@deftogether[(
@defproc[(features->text [rows (listof feature?)]) string?]
@defproc[(features->jsexpr [rows (listof feature?)]) list?])]{
The rows as @tt{sql-on-fhir features} prints them, and as it prints them with @tt{--json}.}
@defproc[(command-usages) (listof (list/c string? string?))]{
The command line's commands with their usage lines: the rows of the @racket['run] table that are
usage lines.}

@subsection[#:style 'unnumbered]{@tt{sql-on-fhir/view}}
@defmodule[sql-on-fhir/view]

@defproc[(eval-view [view fhir?] [resources (listof fhir?)]) (listof list?)]{
The rows of a typed ViewDefinition over typed resources, each row an association list from column
name to value, in column order. Every path goes through the fhirpath engine, parsed once for the
view. What is wrong with the view itself is raised before any resource is read, as an
@racket[exn:fail:view]; what goes wrong on the data (several values for one cell) is an
@racket[exn:fail] raised by @racket['eval-view].}
@defproc[(view-columns [view fhir?]) (listof symbol?)]{The column names, in declaration order.}
@defstruct[(exn:fail:view exn:fail) ([path (or/c string? #f)])]{
A view the engine refuses whatever the data: a path that is not FHIRPath (@racket[path] is its
text), @tt{unionAll} branches whose columns differ, a column name used twice, no @tt{resource}.}

@subsection[#:style 'unnumbered]{@tt{sql-on-fhir/definition}}
@defmodule[sql-on-fhir/definition]

@defproc[(read-view [view hash?]) (or/c fhir? (listof string?))]{
A ViewDefinition given as JSON, as the typed node @racket[eval-view] takes, when it is one by the
specification's definition; else what is wrong with it, one string per problem. Checked: the
elements and their shapes, the required elements (all but @tt{status}), the codes of required value
sets, and the definition's own rules (@secref["refused"]). R6's @tt{resourceDefinition} beside
@tt{resourceType} is accepted.}

@subsection[#:style 'unnumbered]{@tt{sql-on-fhir/operations}}
@defmodule[sql-on-fhir/operations]

@defthing[$sql-run procedure?]{
On the IG's @tt{SQLRun} definition, registered when the module loads. The view is the subject
(@tt{subjectResource}), or named by @tt{#:subjectCanonical} or @tt{#:subjectReference} from the
data source. Data: @tt{#:resource} inputs (Bundles unwrapped) or the data source, filtered by
@tt{#:patient}, @tt{#:group} and @tt{#:_since}; @tt{#:_limit}. @tt{#:_format} is @racket["ndjson"]
(the default), @racket["json"] or @racket["csv"] (with @tt{#:header}) as a Binary, or
@racket["fhir"] as a Parameters of rows. @tt{#:parameters} is refused, as the definition says of a
ViewDefinition.}
@defthing[$sql-export procedure?]{
@tt{#:subject} is a list of views, references or canonicals (in a @tt{Parameters} resource, a
@tt{subject} with a @tt{name} part and one of @tt{subjectResource}, @tt{subjectCanonical},
@tt{subjectReference}); completes synchronously with a manifest Parameters: one @tt{output} per
subject, its result a Binary. @tt{#:_format "fhir"} is refused, as the definition says.}
@defproc[(view-rows [view hash?] [resources (or/c (listof hash?) #f) #f]) (listof hash?)]{
Rows as hashes for a ViewDefinition given as JSON (strictly parsed); @racket[resources] default to
the data source's.}
@defparam[current-held-artifacts held (listof hash?)]{
The ViewDefinitions and Libraries (JSON) a caller holds beside the data source: where a query's
tables are looked for first, by canonical url.}
@defproc[(query-rows [library hash?] [parameters (or/c hash? #f) #f]) (values (listof symbol?) (listof hash?))]{
A SQLQuery or a SQLView run over the tables it names: its column names, and its rows as hashes.
@racket[parameters] is a @tt{Parameters} resource with a value for each parameter of the query.}
@deftogether[(
@defparam[current-read-log log (or/c #f read-log?)]
@defproc[(make-read-log) read-log?]
@defproc[(read-log? [v any/c]) boolean?]
@defproc[(read-log-count [log read-log?]) exact-nonnegative-integer?]
@defproc[(read-log-reads [log read-log?]) (listof (cons/c hash? (or/c list? 'unreadable)))])]{
What the tolerant read of the data left out. While @racket[current-read-log] holds a log, every
record a view reads is counted, and each one whose read dropped something is kept with what was
dropped: a list of @racket[(list path value)], the path as in the JSON
(@tt{period.start}, @tt{name[1].family}), or @racket['unreadable] for a record that could not be
read at all. The default is @racket[#f]: nothing is recorded.}
@deftogether[(
@defproc[(rows->ndjson [rows list?]) string?]
@defproc[(rows->json [rows list?]) string?]
@defproc[(rows->csv [columns list?] [rows list?] [#:header? header? boolean? #t]) string?])]{The formats, over @racket[eval-view]'s rows.}

@subsection[#:style 'unnumbered]{@tt{sql-on-fhir/workspace}}
@defmodule[sql-on-fhir/workspace]

@defthing[workspace-support any/c]{The @tt{fhir/lang/workspace} support fhir-mcp loads for views.}
@defproc[(path-problems [file (or/c path-string? #f)] [text string?] [view hash?]) list?]{
The view's column, @tt{forEach} and @tt{where} paths that name an element its record type does not
have, each a diagnostic at the path's place in @racket[text] (the file's own text).}
@defproc[(status-problem [file (or/c path-string? #f)] [text string?] [view hash?]) any/c]{
A warning diagnostic when the view states no @tt{status}, at the view's opening brace; else
@racket[#f].}
@defproc[(version-problem [file (or/c path-string? #f)] [text string?] [view hash?] [version-name string?]) any/c]{
A warning diagnostic when the view names the FHIR versions it is for (@tt{fhirVersion}) and
@racket[version-name], the one the data is read as (@racket["R4"], @racket["R6"]), is none of them,
at @tt{fhirVersion}; else @racket[#f].}
@defproc[(with-unread [view hash?] [version-name string?] [thunk (-> any)]) (values any/c (listof string?))]{
Calls @racket[thunk] with a read log (@racket[current-read-log]) and returns its result with one
sentence for each element the view reads that the read of the data left out: the sentences the
command line prints as warnings. @racket[version-name] is the FHIR version the data is read as,
such as @racket["R4"].}
@defthing[guide string?]{The repository's @tt{guide.md}: the format for agents (fhir-mcp's
@tt{learn://sql-on-fhir}).}
