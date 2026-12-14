#!/usr/bin/env bash
# SQL Advanced lab check (F04 SQL, Advanced; repository sql-orm-lab). Runs in GitHub Actions on every push and on demand
# (with a PostgreSQL service container and your requirements.txt installed), and locally with:   bash .lab/check.sh
# It creates two scratch databases (and removes them at the end), runs YOUR Alembic migrations, loads .lab/seed.sql, calls YOUR
# jobradar/repo.py functions, runs YOUR tests/test_query_count.py (also against a deliberately slow repo) and makes a
# pg_dump/restore. One PASS or FAIL line per requirement. Exits non-zero if anything fails. It never changes your repository.
# Needs: an activated virtual environment with the pinned requirements (pip install -r requirements.txt), psql, pg_dump and
# pg_restore, and a reachable PostgreSQL. The database named in DATABASE_URL (default: PG* variables, database "postgres")
# is only used to create the scratch databases.
cd "$(git rev-parse --show-toplevel 2>/dev/null || pwd)" || exit 1
REPO=$(pwd)
export LC_ALL=C
export PYTHONDONTWRITEBYTECODE=1
FAILS=0
ANN=${GITHUB_ACTIONS:-}
PY=${PYTHON:-python}
command -v "$PY" >/dev/null 2>&1 || PY=python3

pass() { printf 'PASS  %s\n' "$1"; }
fail() { # $1 what was wrong, $2 how to fix
  FAILS=$((FAILS + 1))
  printf 'FAIL  %s\n      How to fix: %s\n' "$1" "$2"
  if [ -n "$ANN" ]; then printf '::error title=Lab check::%s How to fix: %s\n' "$1" "$2"; fi
}
die() { fail "$1" "$2"; exit 1; }
plain() { # SQLSTATE -> plain words
  case "$1" in
    23502) echo "a required column was left empty (NOT NULL)" ;;
    23503) echo "a row points at a row that does not exist, or a row that is still used was removed (FOREIGN KEY)" ;;
    23505) echo "a value that must be unique was used twice (UNIQUE or PRIMARY KEY)" ;;
    23514) echo "a value broke a CHECK rule" ;;
    42703) echo "a column named in the contract does not exist" ;;
    42P01) echo "a table named in the contract does not exist" ;;
    22P02|22007|22008) echo "a value has the wrong type" ;;
    428C9) echo "a column is GENERATED ALWAYS and refused an explicit value" ;;
    "") echo "no error code" ;;
    *) echo "an error with code $1" ;;
  esac
}

# --- 0. Python, packages, PostgreSQL ------------------------------------------------------------------------------------
command -v "$PY" >/dev/null 2>&1 || die "no python found on this machine" "install Python 3.11 or newer (the SQL course, section 0), create a virtual environment in the repository (python3.15 -m venv .venv), activate it (source .venv/bin/activate) and run this check again"
"$PY" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null || die "Python is older than 3.11 ($("$PY" --version 2>&1))" "SQLAlchemy 2.1 needs Python 3.11 or newer; delete the folder .venv and create it again with the Python of the course (rm -rf .venv && python3.15 -m venv .venv, F03 section 0; Apple's own python3 is 3.9), activate it and run  pip install -r requirements.txt"
if ! "$PY" -c 'import sqlalchemy, alembic, psycopg, pytest' 2>/dev/null; then
  die "the packages from requirements.txt are not installed for $PY" "activate your virtual environment (source .venv/bin/activate) and run  pip install -r requirements.txt  then run this check again"
fi
SAV=$("$PY" -c 'import sqlalchemy; print(sqlalchemy.__version__)')
case "$SAV" in 2.1.*) ;; *) die "SQLAlchemy $SAV is installed, the lab pins 2.1.10" "pip install -r requirements.txt inside your virtual environment (do not change the pinned versions)" ;; esac
for t in psql pg_dump pg_restore; do
  if [ -z "${PG_TOOLS_IMAGE:-}" ] || [ "$t" = psql ]; then
    command -v "$t" >/dev/null 2>&1 || die "no $t found on this machine" "brew install postgresql@19 && brew services start postgresql@19, add its bin folder to your PATH (section 0 of the SQL course) and open a new Terminal window. The run on GitHub is the official result"
  fi
done

# One URL per database: the base URL (DATABASE_URL, else the PG* variables) with the database name replaced.
BASE_URL=${DATABASE_URL:-}
if [ -z "$BASE_URL" ]; then
  BASE_URL="postgresql+psycopg://${PGUSER:-$(id -un)}${PGPASSWORD:+:$PGPASSWORD}@${PGHOST:-localhost}:${PGPORT:-5432}/${PGDATABASE:-postgres}"
fi
export BASE_URL
mkurl() { # $1 database name or empty (= the base database), $2 sqlalchemy|libpq
  "$PY" - "$1" "$2" <<'PYEOF'
import os, sys
from sqlalchemy.engine import make_url
u = make_url(os.environ["BASE_URL"])
if sys.argv[1]:
    u = u.set(database=sys.argv[1])
u = u.set(drivername="postgresql+psycopg" if sys.argv[2] == "sqlalchemy" else "postgresql")
print(u.render_as_string(hide_password=False))
PYEOF
}
ADMIN_URL=$(mkurl "" libpq) || die "DATABASE_URL could not be read: $BASE_URL" "it must look like postgresql+psycopg://user:password@localhost:5432/postgres"
if ! psql -X -q "$ADMIN_URL" -c 'SELECT 1' >/dev/null 2>&1; then
  die "cannot connect to a PostgreSQL server (DATABASE_URL or the PG* variables)" "start the server (brew services start postgresql@19), check with pg_isready, and set DATABASE_URL, for example  export DATABASE_URL=postgresql+psycopg://\$USER@localhost:5432/postgres  then run this check again. The run on GitHub is the official result"
fi

SCN=$(mktemp -d "${TMPDIR:-/tmp}/sql-orm-lab.XXXXXX") || exit 1
SUFFIX="$$_$(date +%s)"
DB_M="lab_m_$SUFFIX"   # your migrations, then the sample rows (structure, rows, repo functions, your test, the dump)
DB_R="lab_r_$SUFFIX"   # the restore target
cleanup() {
  psql -X -q "$ADMIN_URL" -c "DROP DATABASE IF EXISTS $DB_M" -c "DROP DATABASE IF EXISTS $DB_R" >/dev/null 2>&1
  rm -rf "$SCN"
}
trap cleanup EXIT
for d in "$DB_M" "$DB_R"; do
  psql -X -q -v ON_ERROR_STOP=1 "$ADMIN_URL" -c "CREATE DATABASE $d" >/dev/null 2>"$SCN/err" || { cat "$SCN/err"; die "could not create a scratch database" "your PostgreSQL user needs the CREATEDB right; on a Mac installed with Homebrew your own user has it"; }
done
M_URL=$(mkurl "$DB_M" sqlalchemy); M_PSQL=$(mkurl "$DB_M" libpq)
R_PSQL=$(mkurl "$DB_R" libpq)
for f in seed.sql n_plus_one_repo.py verify_repo.py; do
  [ -f "$REPO/.lab/$f" ] || die ".lab/$f is missing" "restore the kit with  git checkout -- .lab"
done

alembic() { (cd "$REPO" && DATABASE_URL="$M_URL" "$PY" -m alembic "$@"); }
sqlerr() { grep -m1 -E 'ERROR|Error|error' "$1" | cut -c1-200; }
lastlines() { grep -v '^[[:space:]]*$' "$1" | tail -n 3 | cut -c1-200 | tr '\n' ' '; }

# --- 1. Files and Alembic set-up ---------------------------------------------------------------------------------------
if [ ! -f alembic.ini ] || [ ! -f migrations/env.py ]; then
  fail "alembic.ini or migrations/env.py is missing" "run  alembic init migrations  in the repository root (not inside another folder), then edit migrations/env.py as .lab/README.md says"
  SETUP_OK=0
else
  SETUP_OK=1
  if grep -q 'DATABASE_URL' migrations/env.py && grep -Eq 'target_metadata[[:space:]]*=[[:space:]]*Base\.metadata' migrations/env.py; then
    pass "migrations/env.py reads DATABASE_URL and sets target_metadata = Base.metadata"
  else
    fail "migrations/env.py does not read DATABASE_URL, or does not set target_metadata = Base.metadata" "in env.py: import Base from jobradar.models, set  target_metadata = Base.metadata  and put the URL from os.environ[\"DATABASE_URL\"] into the Alembic config (config.set_main_option(\"sqlalchemy.url\", ...)) before the engine is built"
    SETUP_OK=0
  fi
fi
NREV=0
if [ -d migrations/versions ]; then NREV=$(grep -l '^revision' migrations/versions/*.py 2>/dev/null | wc -l | tr -d ' '); fi
if [ "$NREV" -ge 3 ]; then pass "migrations/versions holds $NREV revisions (at least 3 are asked)"
else fail "migrations/versions holds $NREV revision file(s); at least 3 are asked" "create them with  alembic revision --autogenerate -m \"initial tables\"  and two more (an index or column, then a data or constraint change with a working downgrade), reading each generated file before you keep it"; SETUP_OK=0; fi
if cmp -s requirements.txt .lab/starter/requirements.txt; then pass "requirements.txt is the pinned list of the kit"
else fail "requirements.txt differs from .lab/starter/requirements.txt" "the check installs the pinned versions; copy the file back (cp .lab/starter/requirements.txt .)"; fi

# --- 2. Migrations: up, down, up; one head; no drift -----------------------------------------------------------------
UP_OK=0
if [ "$SETUP_OK" = 1 ]; then
  heads=$(alembic heads 2>"$SCN/heads.err" | grep -c '(head)')
  if [ "$heads" != 1 ]; then
    fail "alembic heads found $heads heads ($(lastlines "$SCN/heads.err"))" "the revisions must form one chain: each revision's down_revision names the one before it; run alembic heads and alembic history to see the branch, and merge or fix the down_revision"
  elif ! alembic upgrade head >"$SCN/up.out" 2>"$SCN/up.err"; then
    fail "alembic upgrade head failed on an empty database: $(sqlerr "$SCN/up.err")" "create an empty database (createdb mylab), export DATABASE_URL=postgresql+psycopg://\$USER@localhost:5432/mylab and run  alembic upgrade head  ; read the last lines of the error. A revision that uses a table before an earlier revision creates it is the usual cause"
  else
    UP_OK=1
    if ! alembic downgrade base >"$SCN/down.out" 2>"$SCN/down.err"; then
      fail "alembic downgrade base failed: $(sqlerr "$SCN/down.err")" "every revision needs a working downgrade() that undoes its upgrade() in reverse order (drop the index, the column or the table it added); test with  alembic downgrade -1  after each revision"
      UP_OK=0
    else
      left=$(psql -X -At "$M_PSQL" -c "SELECT string_agg(table_name, ' ') FROM information_schema.tables WHERE table_schema = 'public' AND table_type = 'BASE TABLE' AND table_name <> 'alembic_version'")
      if [ -n "$left" ]; then
        fail "after alembic downgrade base these tables are still there: $left" "the downgrade() of the revision that created each table must drop it (op.drop_table), after the tables that point at it"
        UP_OK=0
      elif ! alembic upgrade head >"$SCN/up2.out" 2>"$SCN/up2.err"; then
        fail "alembic upgrade head failed the second time (after a downgrade to base): $(sqlerr "$SCN/up2.err")" "a downgrade() leaves something behind that the next upgrade() creates again (an index, a constraint or a type); drop everything the upgrade() created"
        UP_OK=0
      else
        pass "migrations apply to an empty database, downgrade to base (only alembic_version stays) and apply again, with one head"
      fi
    fi
  fi
fi
if [ "$UP_OK" = 1 ]; then
  if alembic check >"$SCN/chk.out" 2>"$SCN/chk.err"; then pass "alembic check reports no drift between your models and the migrated database"
  else fail "alembic check found a difference between models.py and the migrations: $(grep -hE 'Detected|FAILED' "$SCN/chk.err" "$SCN/chk.out" | grep -v 'sequence named' | cut -c1-160 | head -n 3 | tr '\n' ' ')" "a model changed without a revision, or a revision does not match the model: run  alembic revision --autogenerate -m \"sync\"  on a migrated database, read what it wants to change, and decide whether to fix the model or add the revision"; fi
fi

# --- 3. Tables and columns, constraints, sample rows -----------------------------------------------------------------
STRUCT_OK=0
if [ "$UP_OK" = 1 ]; then
  psql -X -At "$M_PSQL" -c "SELECT table_name || '.' || column_name || ':' || CASE WHEN data_type = 'character varying' THEN 'text' ELSE data_type END || ':' || is_nullable FROM information_schema.columns c JOIN information_schema.tables t USING (table_schema, table_name) WHERE table_schema = 'public' AND t.table_type = 'BASE TABLE' AND table_name <> 'alembic_version' ORDER BY 1" | sort >"$SCN/cols.got"
  sort <<'WANT' >"$SCN/cols.want"
company.id:integer:NO
company.name:text:NO
company.city:text:NO
job.id:integer:NO
job.company_id:integer:NO
job.title:text:NO
job.level:text:NO
job.salary_eur:integer:YES
job.posted_on:date:NO
skill.id:integer:NO
skill.name:text:NO
job_skill.job_id:integer:NO
job_skill.skill_id:integer:NO
application.id:integer:NO
application.job_id:integer:NO
application.applied_on:date:NO
application.status:text:NO
WANT
  if cmp -s "$SCN/cols.got" "$SCN/cols.want"; then
    pass "the migrated database has company, job, skill, job_skill and application with the asked columns, types (text or varchar count as text) and NOT NULL"
    STRUCT_OK=1
  else
    miss=$(comm -13 "$SCN/cols.got" "$SCN/cols.want" | tr '\n' ' '); extra=$(comm -23 "$SCN/cols.got" "$SCN/cols.want" | tr '\n' ' ')
    fail "the migrated tables do not match the contract. Missing or different (table.column:type:nullable): ${miss:-none}. Not asked for: ${extra:-none}" "compare with the table in .lab/README.md: exactly these five tables (plus alembic_version) and these columns, types integer, text (String) and date, NOT NULL where the table says required, no other tables or columns. The sample rows, the constraint tests and the repo tests are skipped until this passes"
  fi
fi
if [ "$STRUCT_OK" = 1 ]; then
  if ! psql -X -q -v ON_ERROR_STOP=1 "$M_PSQL" -f "$REPO/.lab/seed.sql" >/dev/null 2>"$SCN/err"; then
    fail "the sample rows (.lab/seed.sql) were refused by your migrated tables: $(sqlerr "$SCN/err")" "a rule in your models is stricter than the contract allows (for example a CHECK that rejects a valid level or status, or a salary_eur that is not nullable). Load the file by hand into a migrated database and read the first error"
    STRUCT_OK=0
  fi
fi
if [ "$STRUCT_OK" = 1 ]; then
  probe() { # $1 label, $2 expected SQLSTATE or OK, $3 SQL (rolled back), $4 how to fix
    printf 'BEGIN;\n%s\nROLLBACK;\n' "$3" | psql -X -q -v ON_ERROR_STOP=1 -v VERBOSITY=sqlstate "$M_PSQL" -f - >"$SCN/p.out" 2>"$SCN/p.err"
    rc=$?
    code=$(grep -m1 -oE 'ERROR:  [0-9A-Z]{5}' "$SCN/p.err" | cut -c9-)
    if [ "$2" = OK ]; then
      if [ "$rc" = 0 ]; then pass "$1"; else fail "$1 was refused: $(plain "$code")" "$4"; fi
    elif [ "$code" = "$2" ]; then pass "$1"
    elif [ "$rc" = 0 ]; then fail "$1 was accepted but must be refused" "$4"
    else fail "$1 was refused for the wrong reason: $(plain "$code"); expected $(plain "$2")" "$4"; fi
  }
  J="INSERT INTO job (id, company_id, title, level, salary_eur, posted_on) OVERRIDING SYSTEM VALUE VALUES"
  probe "a valid company, job (salary NULL), skill link and application are accepted" OK \
    "INSERT INTO company (id, name, city) OVERRIDING SYSTEM VALUE VALUES (900, 'Probe GmbH', 'Bonn'); $J (900, 900, 'Probe job', 'junior', NULL, '2026-12-01'); INSERT INTO job_skill (job_id, skill_id) VALUES (900, 1); INSERT INTO application (id, job_id, applied_on, status) OVERRIDING SYSTEM VALUE VALUES (900, 900, '2026-12-02', 'applied');" \
    "a valid row must be accepted: salary_eur may be NULL, the three levels and four statuses must be allowed, and nothing may be stricter than the contract"
  probe "a job with an unknown level ('boss') is refused (CHECK)" 23514 "$J (900, 1, 'x', 'boss', 1000, '2026-12-01');" "add CheckConstraint(\"level IN ('werkstudent', 'intern', 'junior')\") to Job in models.py and a revision for it. Autogenerate does NOT notice a CHECK added to a table that already exists: write op.create_check_constraint(...) (and op.drop_constraint(...) in downgrade) by hand in the revision"
  probe "a job with salary 0 is refused (CHECK)" 23514 "$J (900, 1, 'x', 'junior', 0, '2026-12-01');" "add CheckConstraint('salary_eur > 0') to Job; NULL stays allowed because a CHECK lets NULL through. Autogenerate does NOT notice a CHECK added to an existing table: write op.create_check_constraint(...) by hand in a revision"
  probe "an application with status 'ghosted' is refused (CHECK)" 23514 "INSERT INTO application (id, job_id, applied_on, status) OVERRIDING SYSTEM VALUE VALUES (900, 1, '2026-12-01', 'ghosted');" "add CheckConstraint(\"status IN ('applied', 'interview', 'offer', 'rejected')\") to Application. Autogenerate does NOT notice a CHECK added to an existing table: write op.create_check_constraint(...) by hand in a revision"
  probe "a second company named 'Bytewerk' is refused (UNIQUE)" 23505 "INSERT INTO company (id, name, city) OVERRIDING SYSTEM VALUE VALUES (900, 'Bytewerk', 'Bonn');" "company.name needs unique=True (or a UniqueConstraint)"
  probe "a second skill named 'SQL' is refused (UNIQUE)" 23505 "INSERT INTO skill (id, name) OVERRIDING SYSTEM VALUE VALUES (900, 'SQL');" "skill.name needs unique=True (or a UniqueConstraint)"
  probe "the same skill twice on one job is refused (primary key of job_skill)" 23505 "INSERT INTO job_skill (job_id, skill_id) VALUES (1, 1);" "job_skill needs the composite primary key (job_id, skill_id)"
  probe "a job of company 99 is refused (FOREIGN KEY)" 23503 "$J (900, 99, 'x', 'junior', 1000, '2026-12-01');" "job.company_id needs ForeignKey('company.id')"
  probe "an application for job 99 is refused (FOREIGN KEY)" 23503 "INSERT INTO application (id, job_id, applied_on, status) OVERRIDING SYSTEM VALUE VALUES (900, 99, '2026-12-01', 'applied');" "application.job_id needs ForeignKey('job.id')"
  probe "deleting company 1 (it has jobs) is refused (FOREIGN KEY)" 23503 "DELETE FROM company WHERE id = 1;" "job.company_id needs a foreign key to company.id with the default NO ACTION (no ondelete='CASCADE')"
fi

# --- 4. Your repo.py functions on the sample rows --------------------------------------------------------------------
if [ "$STRUCT_OK" = 1 ]; then
  (cd "$REPO" && PYTHONPATH="$REPO" DATABASE_URL="$M_URL" "$PY" "$REPO/.lab/verify_repo.py") >"$SCN/vr.out" 2>"$SCN/vr.err"
  if ! grep -qE '^(OK|BAD) ' "$SCN/vr.out"; then
    fail "the repo functions could not be run: $(lastlines "$SCN/vr.err")" "run python -c \"import jobradar.repo\" in the repository root with your virtual environment active, and fix the first error (a missing jobradar/__init__.py or a wrong import is the usual cause)"
  else
    while IFS= read -r line; do
      case "$line" in
        "OK  "*) pass "repo: ${line#OK  }" ;;
        "BAD import"*) fail "repo: ${line#BAD }" "open jobradar/models.py and jobradar/repo.py in a Python shell (python -c \"import jobradar.repo\") and fix the error; the names to use are in .lab/README.md" ;;
        "BAD "*) fail "repo: ${line#BAD }" "see the function's signature and rule in .lab/README.md; call it yourself in a small script against your migrated, seeded database and print the result" ;;
      esac
    done <"$SCN/vr.out"
  fi
fi

# --- 5. Your query-count test: passes on your repo, fails on the N+1 repo -------------------------------------------
# only lines that are not comments count (a mention of the event in a comment does not prove that the test counts)
TQ_CODE=$(grep -v '^[[:space:]]*#' tests/test_query_count.py 2>/dev/null)
if [ ! -f tests/test_query_count.py ] || ! printf '%s\n' "$TQ_CODE" | grep -q 'def test_'; then
  fail "tests/test_query_count.py is missing or has no test function" "write a test that counts SQL statements with the event \"before_cursor_execute\" while list_jobs_with_company runs, and asserts a small number (the recipe is in section 03 of the course and in .lab/README.md)"
elif ! printf '%s\n' "$TQ_CODE" | grep -q 'before_cursor_execute'; then
  fail "tests/test_query_count.py does not use the event before_cursor_execute in code (a comment does not count)" "count statements with  @event.listens_for(engine, \"before_cursor_execute\")  (or event.listen) as .lab/README.md describes; the check cannot tell what else you count"
elif printf '%s\n' "$TQ_CODE" | grep -Eq 'getsource|joinedload|selectinload'; then
  fail "tests/test_query_count.py reads the source of repo.py or names a loading option (getsource, joinedload, selectinload): it must count statements, not look at how the repo is written" "run list_jobs_with_company and count the statements the event reports; assert on the count only, so the test works for any correct way of loading the company"
elif [ "$STRUCT_OK" != 1 ]; then
  printf 'SKIP  your query-count test was not run because the migrated tables or the sample rows failed above\n'
else
  (cd "$REPO" && DATABASE_URL="$M_URL" "$PY" -m pytest tests/test_query_count.py -q -x --no-header) >"$SCN/t1.out" 2>&1
  t1=$?
  if [ "$t1" = 5 ]; then
    fail "pytest collected no test in tests/test_query_count.py" "name the test function test_something (it must start with test_) and keep it at the top level of the file"
  elif [ "$t1" != 0 ]; then
    fail "your tests/test_query_count.py fails on your own repo.py: $(grep -m1 -E '^E ' "$SCN/t1.out" | cut -c1-200)" "run  DATABASE_URL=... python -m pytest tests/test_query_count.py -q  against a migrated, seeded database and read the failure; either the fix in repo.py is not in place yet or the test counts wrongly"
  else
    NP="$SCN/np1"; mkdir -p "$NP"
    (cd "$REPO" && tar --exclude=.git --exclude=.venv --exclude=venv --exclude=__pycache__ --exclude=node_modules -cf - .) | tar -xf - -C "$NP"
    cp "$REPO/.lab/n_plus_one_repo.py" "$NP/jobradar/repo.py"
    (cd "$NP" && DATABASE_URL="$M_URL" "$PY" -m pytest tests/test_query_count.py -q -x --no-header) >"$SCN/t2.out" 2>&1
    t2=$?
    if [ "$t2" = 0 ]; then
      fail "your test passes on your repo.py AND on the deliberately slow N+1 repo (.lab/n_plus_one_repo.py): it does not detect N+1" "assert on the number of statements: for the sample rows list_jobs_with_company must need at most 2 statements; the slow repo needs one per company on top of the first query. Print the counter and check that it differs between the two"
    elif ! grep -qE '^E +(assert|AssertionError|Failed)' "$SCN/t2.out"; then
      fail "your test errored (it did not fail an assertion) on the N+1 repo: $(grep -m1 -E '^E ' "$SCN/t2.out" | cut -c1-200)" "the test must fail only because the count is too high; read the error: it should not depend on names that exist only in your own repo.py"
    else
      pass "your query-count test passes on your repo.py and fails an assertion on a deliberately N+1 repo"
    fi
  fi
fi

# --- 6. Backup and restore into a second database ---------------------------------------------------------------------
tools() { # $1 pg_dump|pg_restore, rest: arguments. Locally: the tools on your PATH. On GitHub: the same version as the server, in docker.
  tool=$1; shift
  if [ -n "${PG_TOOLS_IMAGE:-}" ]; then docker run --rm -i --network host "$PG_TOOLS_IMAGE" "$tool" "$@"; else "$tool" "$@"; fi
}
if [ "$STRUCT_OK" = 1 ]; then
  if ! tools pg_dump --format=custom "$M_PSQL" >"$SCN/lab.dump" 2>"$SCN/dump.err"; then
    fail "pg_dump of the migrated database failed: $(sqlerr "$SCN/dump.err")" "pg_dump must not be older than the server: on your Mac use the pg_dump of the same major version: put /opt/homebrew/opt/postgresql@19/bin first in your PATH (section 0 of the SQL course) or call /opt/homebrew/opt/postgresql@19/bin/pg_dump by its full path; the run on GitHub uses the right one"
  elif ! tools pg_restore --no-owner --dbname="$R_PSQL" <"$SCN/lab.dump" >/dev/null 2>"$SCN/rest.err"; then
    fail "pg_restore into a second database failed: $(sqlerr "$SCN/rest.err")" "restore into an EMPTY database that you created before (createdb), and use the same major version of pg_restore as of pg_dump"
  else
    q="SELECT string_agg(table_name || '=' || (xpath('/row/c/text()', query_to_xml('SELECT count(*) AS c FROM public.' || quote_ident(table_name), false, true, '')))[1]::text, ' ' ORDER BY table_name) FROM information_schema.tables WHERE table_schema = 'public' AND table_type = 'BASE TABLE'"
    a=$(psql -X -At "$M_PSQL" -c "$q"); b=$(psql -X -At "$R_PSQL" -c "$q")
    if [ -n "$a" ] && [ "$a" = "$b" ]; then pass "pg_dump of the migrated, seeded database restores into a second database with every row count equal ($a)"
    else fail "the restored database has other row counts. Original: [$a] restored: [$b]" "restore into an empty database, and check that the restore printed no error"; fi
  fi
fi

# --- 7. RESTORE.md ------------------------------------------------------------------------------------------------------
if [ ! -f RESTORE.md ]; then
  fail "RESTORE.md is missing" "copy the starter files (cp -rn .lab/starter/. .) and write your restore drill under the three headings"
elif cmp -s RESTORE.md .lab/starter/RESTORE.md; then
  fail "RESTORE.md is still the starter text" "do the drill on your own database and write the commands and the row counts under the three headings"
else
  r_ok=1
  for h in "## Backup" "## Restore" "## Proof"; do
    if ! grep -qx "$h" RESTORE.md; then fail "RESTORE.md has no heading \"$h\"" "keep the three headings of the starter exactly: ## Backup, ## Restore, ## Proof"; r_ok=0; continue; fi
    body=$(awk -v h="$h" '$0 == h {on=1; next} /^## /{on=0} on' RESTORE.md | grep -v '^[[:space:]]*<!--' | grep -v '^[[:space:]]*```')
    n=$(printf '%s' "$body" | wc -w | tr -d ' ')
    if [ "$n" -lt 3 ]; then fail "RESTORE.md under \"$h\" has only $n word(s) (at least 3 are asked; lines with only a code fence and comments are not counted)" "write the real command you ran under Backup and under Restore (one sentence and the command is enough) and the row counts you compared under Proof"; r_ok=0; fi
  done
  [ "$r_ok" = 1 ] && pass "RESTORE.md has the three headings, each filled in (what you wrote is not judged)"
fi

# --- Summary ------------------------------------------------------------------------------------------------------------
cat <<'NOTE'

What this check did NOT look at:
  - whether you understand your models, migrations and queries or wrote them yourself (an AI tool or a copy passes the same way);
  - whether your design is good: names, relationship options, extra constraints and indexes beyond the contract are not judged, and a migration is only tried on an empty database and the sample rows (never on data that already existed before it);
  - that your downgrade() preserves data (it is only run on an empty schema), that every single downgrade() undoes its own upgrade() (a downgrade that does nothing is not noticed when a later downgrade drops the whole table), and tests of the three repo functions beyond the sample rows;
  - the query-count test is only checked to pass on your repo and to fail an assertion on the slow repo; whether it is a good test is not judged, and a test that passes on yours and fails on the slow repo for another reason passes;
  - that YOU did the restore drill: the check makes its own pg_dump and restore (it proves PostgreSQL and the dump format work for your tables, not what you ran), and RESTORE.md is only checked for its headings and some text (self-declared on the lab card);
  - roles, extensions, a backup of other databases, connection pooling and anything about speed: no timings were taken and none are claimed;
  - the official result is the run on GitHub (PostgreSQL 19.0, Python 3.12); on your Mac the PostgreSQL and tool versions can differ.
NOTE
if [ "$FAILS" -gt 0 ]; then
  printf '\n%s requirement(s) failed. Fix the FAIL lines above (each says how), commit, and run again.\n' "$FAILS"
  exit 1
fi
printf '\nAll requirements passed.\n'
