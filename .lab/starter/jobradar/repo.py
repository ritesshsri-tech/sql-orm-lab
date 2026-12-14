"""Query functions of the job-radar data layer. Write them yourself (see .lab/README.md for the exact signatures).

    list_jobs_with_company(session) -> list[tuple[str, str]]   (job title, company name), ordered by job id, at most 2 SQL statements
    jobs_per_company(session) -> dict[str, int]                company name -> number of jobs, companies with 0 jobs included
    add_application(session, job_id, status, applied_on) -> int   the new application id; a bad status raises ValueError
"""
