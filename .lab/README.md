# SQL lab kit (SQL and relational databases, Advanced)

Repository: `sql-orm-lab` in your GitHub account. You build a small data layer for the `jobradar` database with SQLAlchemy 2.1, Alembic migrations and tests on a real PostgreSQL.

Files in this kit (copy them unchanged; the app checks they match the published version):

- `.github/workflows/lab-check.yml`: runs the check on GitHub (Ubuntu, a PostgreSQL 19.0 service container, Python 3.12, `pip install -r requirements.txt`) after every push, and on demand.
- `.lab/check.sh`: the check. It creates two scratch databases, runs your migrations, your repo functions and your test, makes a `pg_dump` and a restore, and prints one `PASS` or `FAIL` line per requirement, each `FAIL` with "How to fix". It never changes your repository.
- `.lab/seed.sql`: the sample rows (INSERT statements only): 5 companies, 10 jobs, 6 skills, 23 job-skill links, 9 applications. Same rows as the `jobradar` practice database of the course.
- `.lab/n_plus_one_repo.py`: a deliberately slow `repo.py` (the N+1 mistake). The check swaps it in, in a scratch copy, to see that your test notices. Do not copy it into your project.
- `.lab/verify_repo.py`: the script the check uses to call your three repo functions.
- `.lab/starter/`: your starting files. Copy them into the repository root without overwriting anything: `cp -rn .lab/starter/. .` (`requirements.txt`, `pytest.ini`, `jobradar/__init__.py`, `jobradar/models.py` and `jobradar/repo.py` as stubs, `tests/test_query_count.py` as a stub, `RESTORE.md`).

You write these files (they are not part of the kit): `jobradar/models.py`, `jobradar/repo.py`, `migrations/` (made by `alembic init migrations`), `alembic.ini` (made by the same command), `tests/test_query_count.py`, `RESTORE.md`.

What the check proves: your migrations apply to an empty database, go down to nothing and up again; there are at least 3 revisions in one chain; the migrated tables have the asked columns and PostgreSQL refuses the bad rows listed below; `alembic check` finds no difference between `models.py` and the migrations; your three repo functions return the expected results on the sample rows and `list_jobs_with_company` needs the same number of statements (at most 2) for 10 and for 100 jobs; your own `tests/test_query_count.py` passes on your repo and fails an assertion on the slow repo; a `pg_dump` of the migrated, seeded database restores into a second database with equal row counts; `RESTORE.md` has its three headings with text.
What it cannot prove: see the end of the check output and the list at the bottom of this file. The run on GitHub is the official result.

## Run it yourself first

Needs your local PostgreSQL (as in section 0 of the course), a virtual environment and one variable. From the repository root:

```bash
python3.15 -m venv .venv && source .venv/bin/activate && pip install -r requirements.txt
export DATABASE_URL="postgresql+psycopg://$USER@localhost:5432/postgres"
bash .lab/check.sh
```

Use `python3.15` (the Python of the F03 course), not a bare `python3`: on a Mac that can be Apple's Python 3.9, and SQLAlchemy 2.1 needs 3.11 or newer. The check on GitHub uses Python 3.12; the pinned packages install on both.

`DATABASE_URL` only names the server and a database to connect to; the check creates its own scratch databases next to it and removes them again. Your migrations read `DATABASE_URL` too (see `migrations/env.py` below); the check sets it to its scratch database while it runs them. Your own database for trying things is separate (for example `createdb mylab` and `postgresql+psycopg://$USER@localhost:5432/mylab`).

## jobradar/models.py

Exact names (the check and the slow repo import them): `Base` (a `DeclarativeBase`), `Company`, `Job`, `Skill`, `Application`, and a table `job_skill` that links jobs and skills. Use `Mapped` and `mapped_column`. Relationships: `Company.jobs`, `Job.company`, `Job.skills` (many-to-many through `job_skill`), `Job.applications`.

| Table | Column | Type | Rules |
|---|---|---|---|
| `company` | `id` | integer | primary key |
| | `name` | text or varchar | required, unique |
| | `city` | text or varchar | required |
| `job` | `id` | integer | primary key |
| | `company_id` | integer | required, foreign key to `company.id` (no `ondelete`) |
| | `title` | text or varchar | required |
| | `level` | text or varchar | required, one of `werkstudent`, `intern`, `junior` (a CHECK, not a PostgreSQL enum) |
| | `salary_eur` | integer | may be NULL; if given, greater than 0 |
| | `posted_on` | date | required |
| `skill` | `id` | integer | primary key |
| | `name` | text or varchar | required, unique |
| `job_skill` | `job_id`, `skill_id` | integer | both required, foreign keys to `job.id` and `skill.id`, together the primary key |
| `application` | `id` | integer | primary key |
| | `job_id` | integer | required, foreign key to `job.id` |
| | `applied_on` | date | required |
| | `status` | text or varchar | required, one of `applied`, `interview`, `offer`, `rejected` (a CHECK) |

Exactly these five tables and these columns (plus `alembic_version`, which Alembic makes). Ids are integer primary keys that PostgreSQL numbers itself (serial or identity both work; the sample rows bring their own ids and `seed.sql` moves the counters past them). Extra tables, extra columns or other types fail the check. You may add indexes and named constraints; they are not judged.

After loading the sample rows the check tries these rows in a transaction that it rolls back:

- accepted: a valid company, a job with `salary_eur` NULL, a job-skill link and an application;
- refused by `CHECK` (SQLSTATE 23514): level `boss`, salary 0, application status `ghosted`;
- refused by `UNIQUE` or the primary key (23505): a second company named `Bytewerk`, a second skill named `SQL`, the same skill twice on one job;
- refused by `FOREIGN KEY` (23503): a job of company 99, an application for job 99, and deleting company 1 (it has jobs).

## migrations/

Run `alembic init migrations` in the repository root. Keep `alembic.ini` as it is. In `migrations/env.py`: import `Base` from `jobradar.models`, set `target_metadata = Base.metadata`, and put the URL from `os.environ["DATABASE_URL"]` into the Alembic configuration before the engine is built. The check looks for the text `DATABASE_URL` and `target_metadata = Base.metadata` in that file, and the migrations only work if the URL really comes from the variable.

You need at least three revisions in `migrations/versions/`, in one chain (one head): (1) the initial tables, (2) an index or a column that your models also have, (3) a data or constraint change with a working `downgrade()`. Autogenerate sees a CHECK constraint only when it creates the table; a CHECK added later to an existing table is not noticed (`alembic check` says no difference), so write `op.create_check_constraint(...)` in `upgrade()` and `op.drop_constraint(...)` in `downgrade()` by hand. Every `downgrade()` must undo its `upgrade()`. The check runs `alembic upgrade head`, `alembic downgrade base` (only `alembic_version` may be left), `alembic upgrade head` again, then `alembic check` (no difference between models and database). Because of `alembic check`, every change you make to `models.py` needs a revision.

## jobradar/repo.py

Every function takes a SQLAlchemy `Session` first:

- `list_jobs_with_company(session) -> list[tuple[str, str]]`: `(job title, company name)` for every job, ordered by job id. It must use at most 2 SQL statements however many jobs exist (the check counts them for 10 and for 100 jobs).
- `jobs_per_company(session) -> dict[str, int]`: company name to number of jobs, companies with 0 jobs included. The check calls it on the sample rows and on generated data (10 and 100 jobs), so the answer must come from the database.
- `add_application(session, job_id, status, applied_on) -> int`: adds an application and returns its new id. A status outside the four allowed values raises `ValueError` **before** any SQL is sent. Whether you `flush` or `commit` inside is your choice (the check wraps your session in a transaction it rolls back).

## tests/test_query_count.py

You write it. It must count SQL statements with the SQLAlchemy event `before_cursor_execute`, run `list_jobs_with_company` against the database named in `DATABASE_URL` (the check migrates it and loads `seed.sql` first), and assert a small number. The check runs it twice: on your `repo.py` (must pass) and on `.lab/n_plus_one_repo.py` in a scratch copy (must fail an assertion). A test that does not look at the statement count passes on both and fails the check. The file needs a function whose name starts with `test_`. The check reads only lines that are not comments: `before_cursor_execute` must appear in code, and the file must not read the source of `repo.py` or name `joinedload` or `selectinload` (assert on the count, not on how the repo is written).

## RESTORE.md

Self-declared drill (A9): do it on your own Mac with a database of your own, then write what you did under the headings `## Backup`, `## Restore` and `## Proof`: the real commands and the row counts of both databases. The check only looks for the headings and at least 3 words under each (one sentence and the command is enough; comments and code-fence lines do not count); it makes its own dump and restore and cannot see yours.

## What the check cannot prove

- That you wrote the models, migrations and queries yourself or understand them (an AI tool or a copy passes the same way).
- Design taste: names, relationship options, indexes and constraints beyond the contract are not judged.
- That a downgrade keeps data (it runs only on an empty schema), that each single `downgrade()` undoes its own `upgrade()` (a no-op downgrade is not noticed when a later downgrade drops the whole table), and anything about a migration on data that existed before it.
- That your test is a good test: it must pass on yours and fail an assertion on the slow repo, nothing more. A test that passes on yours and fails on the slow repo for another reason passes.
- That you did the restore drill; roles, extensions and pooling; and speed (no timings are taken or claimed).
- Behaviour on other PostgreSQL versions: the official result is the run on GitHub with PostgreSQL 19.0.
