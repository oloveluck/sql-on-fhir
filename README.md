# sql-on-fhir — SQL on FHIR

> One of the [FHIR languages](https://github.com/oloveluck/fhir), a set of small languages for health
> data, built for people and AI agents: turn nested health records into tables, and query them in SQL.

A FHIR record is a nested document; a table has rows and columns.
[SQL on FHIR](https://build.fhir.org/ig/FHIR/sql-on-fhir-v2/) is the standard for getting from one to
the other. This package runs its views and queries over your data. You can write a view as a few
lines of text, or go straight to SQL, with the records themselves as tables:

```sql
-- by_sex.sql
SELECT p.gender AS sex, count(*) AS patients, min(p.birthDate) AS eldest
FROM fhir.Patient p
GROUP BY p.gender
ORDER BY sex
```

```
$ sql-on-fhir run by_sex.sql data/ --format csv
sex,patients,eldest
female,1,1974-12-25
male,1,1990-03-01
```

`data/` is a folder of FHIR records as JSON files. Views and queries compile to the standard's own
resources (`sql-on-fhir compile`), which other SQL on FHIR tools read.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/oloveluck/fhir/main/install.sh | sh
```

This installs `sql-on-fhir` and the [rest of the FHIR tools](https://github.com/oloveluck/fhir) as native
binaries, for Linux (x86-64) and macOS. With Racket, `raco sql-on-fhir` is the same command.

## Documentation

**[oloveluck.github.io/sql-on-fhir](https://oloveluck.github.io/sql-on-fhir/)**: a first example
step by step, writing views, asking questions in SQL, output formats, and the reference.

- For agents: [guide.md](guide.md), a cheat sheet and the common problems, each one tested; and
  the [sql-on-fhir skill](.claude/skills/sql-on-fhir/SKILL.md).
- The text form of a view, defined: [LANGUAGE.md](LANGUAGE.md), with its
  [ANTLR grammar](parser/SqlOnFhir.g4).
- How well it works (all 144 tests of the shared SQL on FHIR suite): [TESTING.md](TESTING.md).
- How it is built: [CLAUDE.md](CLAUDE.md).

License: MIT.
