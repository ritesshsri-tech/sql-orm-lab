-- Sample rows for the job-radar database (INSERT statements only; the tables come from your Alembic migrations).
-- Same rows as the SQL course's jobradar practice database: 5 companies, 10 jobs, 6 skills, 23 job-skill links, 9 applications.
-- Load them into a database of your own after "alembic upgrade head":   psql "$PSQL_URL" -v ON_ERROR_STOP=1 -f .lab/seed.sql
-- OVERRIDING SYSTEM VALUE lets the explicit ids go in even if you chose GENERATED ALWAYS ids; it does nothing for serial ids.
INSERT INTO company (id, name, city) OVERRIDING SYSTEM VALUE VALUES
  (1, 'Nordwind Software', 'Berlin'), (2, 'Kassel Cloud', 'Kassel'), (3, 'Bytewerk', 'Hamburg'),
  (4, 'Datenhain', 'Berlin'), (5, 'Quellcode AG', 'Munich');
INSERT INTO job (id, company_id, title, level, salary_eur, posted_on) OVERRIDING SYSTEM VALUE VALUES
  (1, 1, 'Backend Werkstudent', 'werkstudent', 2100, '2026-10-05'),
  (2, 1, 'DevOps Intern', 'intern', 1800, '2026-10-20'),
  (3, 1, 'Junior Backend Developer', 'junior', 4200, '2026-11-02'),
  (4, 2, 'Cloud Werkstudent', 'werkstudent', 2300, '2026-10-12'),
  (5, 2, 'Junior Cloud Engineer', 'junior', 4500, '2026-11-10'),
  (6, 2, 'Platform Intern', 'intern', NULL, '2026-11-15'),
  (7, 3, 'Frontend Werkstudent', 'werkstudent', 2000, '2026-09-28'),
  (8, 3, 'Junior Web Developer', 'junior', 3900, '2026-10-30'),
  (9, 4, 'Data Werkstudent', 'werkstudent', 2400, '2026-11-05'),
  (10, 4, 'Junior Data Engineer', 'junior', 4400, '2026-11-20');
INSERT INTO skill (id, name) OVERRIDING SYSTEM VALUE VALUES
  (1, 'Python'), (2, 'SQL'), (3, 'Docker'), (4, 'Azure'), (5, 'TypeScript'), (6, 'Git');
INSERT INTO job_skill (job_id, skill_id) VALUES
  (1, 1), (1, 2), (1, 6), (2, 3), (2, 6), (3, 1), (3, 2), (3, 3), (4, 4), (4, 6), (5, 1), (5, 3), (5, 4),
  (6, 3), (7, 5), (7, 6), (8, 2), (8, 5), (9, 1), (9, 2), (10, 1), (10, 2), (10, 3);
INSERT INTO application (id, job_id, applied_on, status) OVERRIDING SYSTEM VALUE VALUES
  (1, 1, '2026-10-08', 'rejected'), (2, 4, '2026-10-14', 'interview'), (3, 7, '2026-10-02', 'rejected'),
  (4, 2, '2026-10-22', 'applied'), (5, 8, '2026-11-03', 'interview'), (6, 3, '2026-11-05', 'applied'),
  (7, 9, '2026-11-07', 'offer'), (8, 5, '2026-11-12', 'applied'), (9, 10, '2026-11-22', 'applied');
-- The ids above were set by hand, so move each id sequence past them (otherwise the next INSERT without an id collides).
-- pg_get_serial_sequence finds the sequence of a serial or identity column; if a column has none, the call does nothing.
SELECT setval(pg_get_serial_sequence('company', 'id'), (SELECT max(id) FROM company));
SELECT setval(pg_get_serial_sequence('job', 'id'), (SELECT max(id) FROM job));
SELECT setval(pg_get_serial_sequence('skill', 'id'), (SELECT max(id) FROM skill));
SELECT setval(pg_get_serial_sequence('application', 'id'), (SELECT max(id) FROM application));
