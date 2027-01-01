# sql-on-fhir — SQL on FHIR

> One of the [FHIR languages](https://github.com/oloveluck/fhir), a set of small languages for health
> data, built for people and AI agents: turn nested health records into tables, and query them in SQL.

A FHIR record is a nested document: a patient holds a list of names, each with its own parts. A
table has rows and columns. [SQL on FHIR](https://build.fhir.org/ig/FHIR/sql-on-fhir-v2/) is the
standard for getting from one to the other, by way of a *ViewDefinition*: a resource that names
the columns you want and where each one's value is found. This package gives views a source
language, compiles it to ViewDefinitions, and runs them over your data — and the same for the
standard's SQL queries over those tables.

```sql
-- patients.sof: one row to a patient
CREATE VIEW patients WITH (status = 'active') AS
SELECT
  getResourceKey() AS id,
  name.family.first() AS family,
  gender,
  birthDate AS birth_date
FROM Patient
```

```
$ sql-on-fhir run patients.sof data/ --format csv
id,family,gender,birth_date
ann,Lee,female,1974-12-25
bob,Ortiz,male,1990-03-01
```

The text is SQL's clauses with [FHIRPath](http://hl7.org/fhirpath/N1/) between them: keywords in
capitals, everything else a path into the record. `sql-on-fhir compile patients.sof` prints the
ViewDefinition it states, the JSON other SQL on FHIR tools read; `decompile` turns any
ViewDefinition back into text, without loss. A ViewDefinition written as JSON runs the same way.
[LANGUAGE.md](LANGUAGE.md) defines the language: its grammar, and what each part compiles to.

A query is SQL, in a `.sql` file, written as for any database; the records themselves are its
tables, so a question needs no view written first:

```sql
-- hba1c.sql
SELECT p.gender AS sex, count(*) AS tests, avg(o.value.ofType(Quantity).value) AS mean
FROM fhir.Patient p
JOIN fhir.Observation o ON o.subject.getReferenceKey(Patient) = p.getResourceKey()
GROUP BY p.gender
```

```
$ sql-on-fhir run hba1c.sql data/ --format csv
sex,tests,mean
female,2,8.25
male,1,6.0
```

`p.gender` is FHIRPath where SQL has a column. `sql-on-fhir compile hba1c.sql` runs nothing: it
prints what the standard defines for the query, a *SQLQuery* (a FHIR Library holding the SQL) and
a ViewDefinition for each table, which nobody had to write.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/oloveluck/fhir/main/install.sh | sh
```

This installs `sql-on-fhir` and the [rest of the FHIR tools](https://github.com/oloveluck/fhir) as native
binaries, for Linux (x86-64) and macOS. With Racket, `raco sql-on-fhir` is the same command.

## Documentation

**[oloveluck.github.io/sql-on-fhir](https://oloveluck.github.io/sql-on-fhir/)**: a first example
step by step, a row per record or per repeated item, filters, output formats, and the reference.

- For agents: [guide.md](guide.md), a cheat sheet and the common problems, each one tested; and
  the [sql-on-fhir skill](.claude/skills/sql-on-fhir/SKILL.md).
- The source language, specified: [LANGUAGE.md](LANGUAGE.md). Every example in it is compiled by
  the tests. The parser is written by hand for speed; its grammar is published as a brag
  grammar and for ANTLR 4, and the tests show each is the grammar the parser reads. The ANTLR file,
  for tools not written in Racket: [parser/SqlOnFhir.g4](parser/SqlOnFhir.g4).
- What it does, all of it, as one list: `sql-on-fhir features`, printed from
  [features.rkt](features.rkt) — each part of a view, each parameter of the two operations, what is
  refused and what is not done, with the definition in the source that does it.
- How well it works (all 144 tests of the shared SQL on FHIR suite): [TESTING.md](TESTING.md).
- How it is built: [CLAUDE.md](CLAUDE.md).

License: MIT.
