-- Прогон процессов под ролями.
-- Запуск: psql -v ON_ERROR_STOP=1 -f 03_demo.sql

\set ON_ERROR_STOP on

SELECT p.id AS morozova_id
FROM patients p
JOIN users u ON u.id = p.user_id
WHERE u.login = 'morozova'
\gset

SELECT p.id AS lebedeva_id
FROM patients p
JOIN users u ON u.id = p.user_id
WHERE u.login = 'lebedeva'
\gset

SELECT id AS slot_id
FROM appointments
WHERE status = 'free'
ORDER BY starts_at
LIMIT 1
\gset

SELECT b.id AS bed_pathology_id
FROM beds b
JOIN wards w ON w.id = b.ward_id
WHERE w.number = '201' AND b.number = '1'
\gset

SELECT b.id AS bed_delivery_id
FROM beds b
JOIN wards w ON w.id = b.ward_id
WHERE w.number = '301' AND b.number = '1'
\gset

SELECT set_config('app.user_id', id::text, false) FROM users WHERE login = 'belova';
SET ROLE zarya_reception;

SELECT book_appointment(:slot_id, :morozova_id);
SELECT set_config('app.hosp_id', admit_patient(:lebedeva_id, :bed_pathology_id)::text, false);

RESET ROLE;
SELECT set_config('app.user_id', id::text, false) FROM users WHERE login = 'kuznetsova';
SET ROLE zarya_doctor;

SELECT transfer_patient(current_setting('app.hosp_id')::int, :bed_delivery_id);

RESET ROLE;
SELECT set_config('app.user_id', id::text, false) FROM users WHERE login = 'smirnova';
SET ROLE zarya_doctor;

SELECT register_birth(
    current_setting('app.hosp_id')::int,
    now() - interval '4 hours',
    now() - interval '1 hour',
    'female',
    3250,
    50.0,
    now() - interval '1 hour'
);

RESET ROLE;
SELECT set_config('app.user_id', id::text, false) FROM users WHERE login = 'belova';
SET ROLE zarya_reception;

SELECT discharge_patient(current_setting('app.hosp_id')::int);

RESET ROLE;
SELECT set_config('app.user_id', id::text, false) FROM users WHERE login = 'admin';
SET ROLE zarya_admin_db;

SELECT register_backup('zarya-2026-11-27.dump', 'учебный полный дамп');

DO $$
BEGIN
    PERFORM count(*) FROM patients;
    RAISE EXCEPTION 'админ БД не должен читать карты пациентов';
EXCEPTION
    WHEN insufficient_privilege THEN
        RAISE NOTICE 'админ БД к картам не допущен';
END
$$;

RESET ROLE;
SELECT
    (SELECT count(*) FROM hospitalizations WHERE status = 'discharged') AS discharged,
    (SELECT count(*) FROM births) AS births,
    (SELECT count(*) FROM newborns) AS newborns,
    (SELECT count(*) FROM audit_log) AS audit_rows,
    (SELECT count(*) FROM backup_records) AS backups;
