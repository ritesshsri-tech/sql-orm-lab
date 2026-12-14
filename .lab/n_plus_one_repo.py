"""A deliberately slow repo.py for the SQL Advanced lab check. Do not copy it into your project.

The check swaps this file in for jobradar/repo.py (in a scratch copy, never in your repository) and runs YOUR tests/test_query_count.py
against it. list_jobs_with_company here is the N+1 mistake: one query for the jobs, then one more per company (not per job) when job.company is read for the first time.
Your test must PASS on your own repo.py and FAIL on this one; a test that passes on both does not detect N+1.
It uses the class and attribute names of the lab contract (Company, Job, Application, Job.company).
"""

from __future__ import annotations

from datetime import date

from sqlalchemy import func, select
from sqlalchemy.orm import Session

from jobradar.models import Application, Company, Job

ALLOWED_STATUS = ("applied", "interview", "offer", "rejected")


def list_jobs_with_company(session: Session) -> list[tuple[str, str]]:
    jobs = session.scalars(select(Job).order_by(Job.id)).all()
    return [(job.title, job.company.name) for job in jobs]  # lazy load of job.company: one extra query per company not yet loaded


def jobs_per_company(session: Session) -> dict[str, int]:
    stmt = select(Company.name, func.count(Job.id)).outerjoin(Job, Job.company_id == Company.id).group_by(Company.id, Company.name)
    return {name: n for name, n in session.execute(stmt)}


def add_application(session: Session, job_id: int, status: str, applied_on: date) -> int:
    if status not in ALLOWED_STATUS:
        raise ValueError(f"unknown status: {status!r}")
    application = Application(job_id=job_id, status=status, applied_on=applied_on)
    session.add(application)
    session.flush()
    return application.id
