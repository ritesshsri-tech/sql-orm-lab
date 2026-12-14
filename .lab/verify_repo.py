"""Part of the SQL Advanced lab check (run by .lab/check.sh; you do not run it yourself).

Calls YOUR jobradar/repo.py functions on a database that holds the kit's sample rows and prints one line per test:
    OK <name>   or   BAD <name> | <what was wrong>
Everything happens inside a transaction that is rolled back at the end, so the database is left as it was.
"""

from __future__ import annotations

import os
import sys
import traceback
from datetime import date

from sqlalchemy import create_engine, event, text
from sqlalchemy.orm import Session

EXPECTED_ROWS = [
    ("Backend Werkstudent", "Nordwind Software"), ("DevOps Intern", "Nordwind Software"),
    ("Junior Backend Developer", "Nordwind Software"), ("Cloud Werkstudent", "Kassel Cloud"),
    ("Junior Cloud Engineer", "Kassel Cloud"), ("Platform Intern", "Kassel Cloud"),
    ("Frontend Werkstudent", "Bytewerk"), ("Junior Web Developer", "Bytewerk"),
    ("Data Werkstudent", "Datenhain"), ("Junior Data Engineer", "Datenhain"),
]
EXPECTED_COUNTS = {"Nordwind Software": 3, "Kassel Cloud": 3, "Bytewerk": 2, "Datenhain": 2, "Quellcode AG": 0}


def report(ok: bool, name: str, why: str = "") -> None:
    print(("OK  " if ok else "BAD ") + name + ("" if ok else " | " + why.replace("\n", " ")[:300]))


def main() -> int:
    try:
        from jobradar import repo
    except Exception as exc:  # the import itself failed
        print(f"BAD import | jobradar/repo.py or jobradar/models.py cannot be imported: {type(exc).__name__}: {exc}"[:400])
        return 0
    engine = create_engine(os.environ["DATABASE_URL"])
    state: dict = {}
    statements: list[str] = []

    def new_session() -> Session:
        # rollback_only: the session joins the outer transaction, adds no SAVEPOINT statements, and a commit() inside your code
        # does not really commit, so everything is undone at the end of each test.
        return Session(bind=state["conn"], join_transaction_mode="rollback_only")

    def attempt(name: str, fn) -> None:  # noqa: ANN001
        # one connection and one outer transaction per test, always rolled back, so a failed test cannot disturb the next one
        conn = engine.connect()
        outer = conn.begin()
        state["conn"] = conn
        statements.clear()

        @event.listens_for(conn, "before_cursor_execute")
        def _count(conn_, cursor, statement, parameters, context, executemany):  # noqa: ANN001
            statements.append(statement)

        try:
            fn()
        except Exception as exc:  # report, do not crash: later tests still run
            last = traceback.extract_tb(exc.__traceback__)[-1]
            first = str(exc).splitlines()[0] if str(exc) else ""
            report(False, name, f"raised {type(exc).__name__}: {first} (line {last.lineno} of {os.path.basename(last.filename)})")
        finally:
            try:
                outer.rollback()
            finally:
                conn.close()

    def t_rows() -> None:
        with new_session() as s:
            got = repo.list_jobs_with_company(s)
        got = [tuple(r) for r in got]
        report(got == EXPECTED_ROWS, "list_jobs_with_company rows", f"expected 10 (title, company) tuples ordered by job id, first {EXPECTED_ROWS[0]}; got {len(got)} rows, first {got[0] if got else None}")

    def t_counts() -> None:
        with new_session() as s:
            got = repo.jobs_per_company(s)
        report(isinstance(got, dict) and dict(got) == EXPECTED_COUNTS, "jobs_per_company", f"expected {EXPECTED_COUNTS}; got {got}")

    def t_add() -> None:
        with new_session() as s:
            new_id = repo.add_application(s, 1, "interview", date(2026, 12, 1))
            row = s.connection().execute(text("SELECT job_id, status, applied_on FROM application WHERE id = :i"), {"i": new_id}).first()
        good = isinstance(new_id, int) and new_id > 9 and row is not None and tuple(row) == (1, "interview", date(2026, 12, 1))
        report(good, "add_application stores the row and returns its id", f"returned {new_id!r}; the row with that id is {tuple(row) if row else None} (expected an int above 9 and (1, 'interview', 2026-12-01))")
        # a second call must not collide with an existing id: the id sequence must work
        with new_session() as s:
            second = repo.add_application(s, 2, "applied", date(2026, 12, 2))
        report(second != new_id, "add_application twice gives two ids", f"both calls returned {new_id!r}")

    def t_bad_status() -> None:
        statements.clear()
        raised = None
        with new_session() as s:
            try:
                repo.add_application(s, 1, "ghosted", date(2026, 12, 1))
            except ValueError as exc:
                raised = exc
            except Exception as exc:
                report(False, "add_application rejects a bad status", f"raised {type(exc).__name__} instead of ValueError")
                return
        if raised is None:
            report(False, "add_application rejects a bad status", "no ValueError for status 'ghosted'")
        elif statements:
            report(False, "add_application rejects a bad status", f"ValueError came, but only after {len(statements)} SQL statement(s); it must be raised before touching the database")
        else:
            report(True, "add_application rejects a bad status")

    bulk_problems: list[str] = []

    def count_for(n: int) -> int:
        # a clean slate inside the transaction: n jobs over 3 companies (ids 1001 and up), no applications
        state["conn"].execute(text("DELETE FROM application"))
        state["conn"].execute(text("DELETE FROM job_skill"))
        state["conn"].execute(text("DELETE FROM job"))
        state["conn"].execute(text(
            "INSERT INTO job (id, company_id, title, level, salary_eur, posted_on) OVERRIDING SYSTEM VALUE "
            "SELECT 1000 + g, 1 + g % 3, 'Bulk job ' || g, 'junior', 3000 + g, DATE '2026-01-01' + g FROM generate_series(1, :n) g"), {"n": n})
        statements.clear()
        with new_session() as s:
            got = repo.list_jobs_with_company(s)
        used = len(statements)
        if len(got) != n:
            raise AssertionError(f"returned {len(got)} rows for {n} jobs")
        # jobs_per_company must follow the data too: a second data set, so a fixed answer is noticed
        names = {int(i): nm for i, nm in state["conn"].execute(text("SELECT id, name FROM company"))}
        want = {nm: 0 for nm in names.values()}
        for g in range(1, n + 1):
            want[names[1 + g % 3]] += 1
        with new_session() as s2:
            counts = repo.jobs_per_company(s2)
        if not isinstance(counts, dict) or dict(counts) != want:
            bulk_problems.append(f"with {n} jobs expected {want}; got {counts}")
        return used

    def t_query_count() -> None:
        c10, c100 = count_for(10), count_for(100)
        ok = c10 == c100 and c100 <= 2
        report(not bulk_problems, "jobs_per_company on 10 and 100 generated jobs", "; ".join(bulk_problems)[:280] + " (the counts must come from the database, not be fixed in the code)")
        report(ok, "list_jobs_with_company statement count", f"{c10} statements for 10 jobs and {c100} for 100 jobs; it must be the same number and at most 2 (load the company together with the jobs: selectinload, joinedload or a join)")

    attempt("list_jobs_with_company rows", t_rows)
    attempt("jobs_per_company", t_counts)
    attempt("add_application stores the row and returns its id", t_add)
    attempt("add_application rejects a bad status", t_bad_status)
    attempt("list_jobs_with_company statement count", t_query_count)
    return 0


if __name__ == "__main__":
    sys.exit(main())
