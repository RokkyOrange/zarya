-- Родильный дом «Заря». Этапы 2–3: логическая и физическая схема.
-- СУБД: PostgreSQL 16.
-- Роли системы: admin_db, doctor, head, patient, reception.
-- Связи: 1:1 (users–staff, users–patients, hospitalizations–births),
--        1:M (отделения–палаты–койки, пациент–записи, роды–новорожденные),
--        M:M (сотрудник–отделение через staff_departments).

CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE TABLE roles (
    id     smallserial PRIMARY KEY,
    code   text NOT NULL UNIQUE CHECK (code IN ('admin_db', 'doctor', 'head', 'patient', 'reception')),
    title  text NOT NULL
);

CREATE TABLE users (
    id            serial PRIMARY KEY,
    role_id       smallint NOT NULL REFERENCES roles (id),
    login         text NOT NULL UNIQUE,
    password_hash text NOT NULL,
    is_active     boolean NOT NULL DEFAULT true,
    created_at    timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE departments (
    id    serial PRIMARY KEY,
    name  text NOT NULL UNIQUE
);

-- 1:1 с users. Только врач, зав. отделения и ресепшн.
CREATE TABLE staff (
    id        serial PRIMARY KEY,
    user_id   int NOT NULL UNIQUE REFERENCES users (id),
    full_name text NOT NULL,
    phone_ext text
);

-- M:M сотрудник — отделение.
CREATE TABLE staff_departments (
    staff_id      int NOT NULL REFERENCES staff (id),
    department_id int NOT NULL REFERENCES departments (id),
    PRIMARY KEY (staff_id, department_id)
);

-- 1:1 с users, если пациенту завели вход на сайт.
CREATE TABLE patients (
    id                 serial PRIMARY KEY,
    user_id            int UNIQUE REFERENCES users (id),
    full_name          text NOT NULL,
    birth_date         date NOT NULL,
    phone              text,
    oms_policy         text NOT NULL UNIQUE,
    registered_on      date NOT NULL,
    gestational_weeks  smallint CHECK (gestational_weeks BETWEEN 1 AND 45),
    blood_group        text,
    allergy_note       text
);

CREATE TABLE wards (
    id             serial PRIMARY KEY,
    department_id  int NOT NULL REFERENCES departments (id),
    number         text NOT NULL,
    UNIQUE (department_id, number)
);

CREATE TABLE beds (
    id       serial PRIMARY KEY,
    ward_id  int NOT NULL REFERENCES wards (id),
    number   text NOT NULL,
    status   text NOT NULL DEFAULT 'free' CHECK (status IN ('free', 'occupied', 'sanitation')),
    UNIQUE (ward_id, number)
);

CREATE TABLE rooms (
    id             serial PRIMARY KEY,
    department_id  int NOT NULL REFERENCES departments (id),
    number         text NOT NULL,
    UNIQUE (department_id, number)
);

CREATE TABLE shifts (
    id             serial PRIMARY KEY,
    staff_id       int NOT NULL REFERENCES staff (id),
    department_id  int NOT NULL REFERENCES departments (id),
    starts_at      timestamptz NOT NULL,
    ends_at        timestamptz NOT NULL,
    CHECK (ends_at > starts_at)
);

CREATE TABLE appointments (
    id            serial PRIMARY KEY,
    doctor_id     int NOT NULL REFERENCES staff (id),
    room_id       int NOT NULL REFERENCES rooms (id),
    patient_id    int REFERENCES patients (id),
    starts_at     timestamptz NOT NULL,
    duration_min  smallint NOT NULL DEFAULT 20 CHECK (duration_min > 0),
    status        text NOT NULL DEFAULT 'free' CHECK (status IN ('free', 'booked', 'cancelled')),
    CHECK (
        (status = 'booked' AND patient_id IS NOT NULL)
        OR (status = 'free' AND patient_id IS NULL)
        OR status = 'cancelled'
    )
);

CREATE UNIQUE INDEX appointments_doctor_slot
    ON appointments (doctor_id, starts_at)
    WHERE status <> 'cancelled';

CREATE TABLE hospitalizations (
    id             serial PRIMARY KEY,
    patient_id     int NOT NULL REFERENCES patients (id),
    department_id  int NOT NULL REFERENCES departments (id),
    bed_id         int NOT NULL REFERENCES beds (id),
    admitted_at    timestamptz NOT NULL DEFAULT now(),
    discharged_at  timestamptz,
    status         text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'discharged')),
    CHECK (
        (status = 'active' AND discharged_at IS NULL)
        OR (status = 'discharged' AND discharged_at IS NOT NULL AND discharged_at >= admitted_at)
    )
);

CREATE UNIQUE INDEX one_active_stay_per_patient
    ON hospitalizations (patient_id)
    WHERE status = 'active';

CREATE UNIQUE INDEX one_active_patient_per_bed
    ON hospitalizations (bed_id)
    WHERE status = 'active';

-- 1:1 с госпитализацией: одни роды на одно пребывание.
CREATE TABLE births (
    id                  serial PRIMARY KEY,
    hospitalization_id  int NOT NULL UNIQUE REFERENCES hospitalizations (id),
    doctor_id           int NOT NULL REFERENCES staff (id),
    started_at          timestamptz NOT NULL,
    finished_at         timestamptz,
    CHECK (finished_at IS NULL OR finished_at >= started_at)
);

CREATE TABLE newborns (
    id         serial PRIMARY KEY,
    birth_id   int NOT NULL REFERENCES births (id),
    sex        text NOT NULL CHECK (sex IN ('female', 'male')),
    weight_g   int NOT NULL CHECK (weight_g BETWEEN 400 AND 7000),
    height_cm  numeric(4, 1) NOT NULL CHECK (height_cm BETWEEN 20 AND 70),
    born_at    timestamptz NOT NULL
);

CREATE TABLE audit_log (
    id          bigserial PRIMARY KEY,
    user_id     int REFERENCES users (id),
    happened_at timestamptz NOT NULL DEFAULT now(),
    entity      text NOT NULL,
    entity_id   int,
    action      text NOT NULL,
    old_data    jsonb,
    new_data    jsonb
);

CREATE TABLE backup_records (
    id          serial PRIMARY KEY,
    created_by  int NOT NULL REFERENCES users (id),
    created_at  timestamptz NOT NULL DEFAULT now(),
    file_name   text NOT NULL,
    note        text
);

CREATE OR REPLACE FUNCTION app_user_id()
RETURNS int
LANGUAGE sql
STABLE
AS $$
    SELECT NULLIF(current_setting('app.user_id', true), '')::int
$$;

CREATE OR REPLACE FUNCTION app_role()
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT r.code
    FROM users u
    JOIN roles r ON r.id = u.role_id
    WHERE u.id = app_user_id()
      AND u.is_active
$$;

CREATE OR REPLACE FUNCTION assert_role(VARIADIC allowed text[])
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF app_role() IS NULL OR NOT (app_role() = ANY (allowed)) THEN
        RAISE EXCEPTION 'Недостаточно прав: требуется одна из ролей %', allowed;
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION staff_matches_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM users u
        JOIN roles r ON r.id = u.role_id
        WHERE u.id = NEW.user_id
          AND r.code IN ('doctor', 'head', 'reception')
    ) THEN
        RAISE EXCEPTION 'Карточка сотрудника допустима только для врача, зав. отделения и ресепшн';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER staff_role_check
BEFORE INSERT OR UPDATE OF user_id ON staff
FOR EACH ROW EXECUTE FUNCTION staff_matches_user();

CREATE OR REPLACE FUNCTION patient_matches_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF NEW.user_id IS NOT NULL AND NOT EXISTS (
        SELECT 1
        FROM users u
        JOIN roles r ON r.id = u.role_id
        WHERE u.id = NEW.user_id
          AND r.code = 'patient'
    ) THEN
        RAISE EXCEPTION 'Вход пациента можно связать только с ролью «пациент»';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER patient_role_check
BEFORE INSERT OR UPDATE OF user_id ON patients
FOR EACH ROW EXECUTE FUNCTION patient_matches_user();

CREATE OR REPLACE FUNCTION write_audit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    payload_old jsonb;
    payload_new jsonb;
    row_id int;
BEGIN
    IF TG_OP = 'DELETE' THEN
        payload_old := to_jsonb(OLD);
        row_id := OLD.id;
    ELSIF TG_OP = 'UPDATE' THEN
        payload_old := to_jsonb(OLD);
        payload_new := to_jsonb(NEW);
        row_id := NEW.id;
    ELSE
        payload_new := to_jsonb(NEW);
        row_id := NEW.id;
    END IF;

    INSERT INTO audit_log (user_id, entity, entity_id, action, old_data, new_data)
    VALUES (app_user_id(), TG_TABLE_NAME, row_id, TG_OP, payload_old, payload_new);

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER audit_patients
AFTER INSERT OR UPDATE OR DELETE ON patients
FOR EACH ROW EXECUTE FUNCTION write_audit();

CREATE TRIGGER audit_appointments
AFTER INSERT OR UPDATE OR DELETE ON appointments
FOR EACH ROW EXECUTE FUNCTION write_audit();

CREATE TRIGGER audit_hospitalizations
AFTER INSERT OR UPDATE OR DELETE ON hospitalizations
FOR EACH ROW EXECUTE FUNCTION write_audit();

CREATE TRIGGER audit_births
AFTER INSERT OR UPDATE OR DELETE ON births
FOR EACH ROW EXECUTE FUNCTION write_audit();

CREATE TRIGGER audit_newborns
AFTER INSERT OR UPDATE OR DELETE ON newborns
FOR EACH ROW EXECUTE FUNCTION write_audit();

CREATE TRIGGER audit_users
AFTER INSERT OR UPDATE OR DELETE ON users
FOR EACH ROW EXECUTE FUNCTION write_audit();

-- Запись на прием. Ресепшн записывает любого пациента, пациент — только себя.
CREATE OR REPLACE FUNCTION book_appointment(p_appointment_id int, p_patient_id int)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_doctor int;
    v_start timestamptz;
    v_status text;
    v_own int;
BEGIN
    PERFORM assert_role('reception', 'patient');

    IF app_role() = 'patient' THEN
        SELECT id INTO v_own FROM patients WHERE user_id = app_user_id();
        IF v_own IS DISTINCT FROM p_patient_id THEN
            RAISE EXCEPTION 'Пациент может записать только себя';
        END IF;
    END IF;

    SELECT doctor_id, starts_at, status
      INTO v_doctor, v_start, v_status
    FROM appointments
    WHERE id = p_appointment_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Слот не найден';
    END IF;
    IF v_status <> 'free' THEN
        RAISE EXCEPTION 'Слот уже занят или отменен';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM shifts s
        WHERE s.staff_id = v_doctor
          AND v_start >= s.starts_at
          AND v_start < s.ends_at
    ) THEN
        RAISE EXCEPTION 'Врач не на смене в это время';
    END IF;

    UPDATE appointments
    SET patient_id = p_patient_id,
        status = 'booked'
    WHERE id = p_appointment_id;
END;
$$;

-- Госпитализация. Только ресепшн. Койка, палата и отделение меняются одной транзакцией.
CREATE OR REPLACE FUNCTION admit_patient(p_patient_id int, p_bed_id int)
RETURNS int
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_status text;
    v_department int;
    v_id int;
BEGIN
    PERFORM assert_role('reception');

    SELECT b.status, w.department_id
      INTO v_status, v_department
    FROM beds b
    JOIN wards w ON w.id = b.ward_id
    WHERE b.id = p_bed_id
    FOR UPDATE OF b;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Койка не найдена';
    END IF;
    IF v_status <> 'free' THEN
        RAISE EXCEPTION 'Койка занята или на санитарной обработке';
    END IF;

    IF EXISTS (
        SELECT 1 FROM hospitalizations
        WHERE patient_id = p_patient_id AND status = 'active'
    ) THEN
        RAISE EXCEPTION 'У пациента уже есть открытая госпитализация';
    END IF;

    INSERT INTO hospitalizations (patient_id, department_id, bed_id)
    VALUES (p_patient_id, v_department, p_bed_id)
    RETURNING id INTO v_id;

    UPDATE beds SET status = 'occupied' WHERE id = p_bed_id;
    RETURN v_id;
END;
$$;

-- Перевод между отделениями. Только врач. Старая койка уходит на обработку.
CREATE OR REPLACE FUNCTION transfer_patient(p_hospitalization_id int, p_new_bed_id int)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_old_bed int;
    v_status text;
    v_department int;
    v_hosp_status text;
BEGIN
    PERFORM assert_role('doctor');

    SELECT bed_id, status
      INTO v_old_bed, v_hosp_status
    FROM hospitalizations
    WHERE id = p_hospitalization_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Госпитализация не найдена';
    END IF;
    IF v_hosp_status <> 'active' THEN
        RAISE EXCEPTION 'Переводить можно только открытое пребывание';
    END IF;
    IF v_old_bed = p_new_bed_id THEN
        RAISE EXCEPTION 'Пациент уже лежит на этой койке';
    END IF;

    SELECT b.status, w.department_id
      INTO v_status, v_department
    FROM beds b
    JOIN wards w ON w.id = b.ward_id
    WHERE b.id = p_new_bed_id
    FOR UPDATE OF b;

    IF v_status <> 'free' THEN
        RAISE EXCEPTION 'Новая койка занята или на санитарной обработке';
    END IF;

    UPDATE hospitalizations
    SET bed_id = p_new_bed_id,
        department_id = v_department
    WHERE id = p_hospitalization_id;

    UPDATE beds SET status = 'sanitation' WHERE id = v_old_bed;
    UPDATE beds SET status = 'occupied' WHERE id = p_new_bed_id;
END;
$$;

-- Выписка. Только ресепшн.
CREATE OR REPLACE FUNCTION discharge_patient(p_hospitalization_id int)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_bed int;
    v_status text;
BEGIN
    PERFORM assert_role('reception');

    SELECT bed_id, status
      INTO v_bed, v_status
    FROM hospitalizations
    WHERE id = p_hospitalization_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Госпитализация не найдена';
    END IF;
    IF v_status <> 'active' THEN
        RAISE EXCEPTION 'Пребывание уже закрыто';
    END IF;

    UPDATE hospitalizations
    SET status = 'discharged',
        discharged_at = now()
    WHERE id = p_hospitalization_id;

    UPDATE beds SET status = 'sanitation' WHERE id = v_bed;
END;
$$;

-- После уборки ресепшн возвращает койку в свободные.
CREATE OR REPLACE FUNCTION release_bed(p_bed_id int)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    PERFORM assert_role('reception');
    UPDATE beds
    SET status = 'free'
    WHERE id = p_bed_id
      AND status = 'sanitation';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Освободить можно только койку на санитарной обработке';
    END IF;
END;
$$;

-- Роды и новорожденный одной транзакцией. Только врач.
CREATE OR REPLACE FUNCTION register_birth(
    p_hospitalization_id int,
    p_started_at timestamptz,
    p_finished_at timestamptz,
    p_sex text,
    p_weight_g int,
    p_height_cm numeric,
    p_born_at timestamptz
)
RETURNS int
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_doctor int;
    v_birth int;
    v_status text;
BEGIN
    PERFORM assert_role('doctor');

    SELECT s.id
      INTO v_doctor
    FROM staff s
    WHERE s.user_id = app_user_id();

    SELECT status INTO v_status
    FROM hospitalizations
    WHERE id = p_hospitalization_id;

    IF v_status IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION 'Роды фиксируются только при открытой госпитализации';
    END IF;

    INSERT INTO births (hospitalization_id, doctor_id, started_at, finished_at)
    VALUES (p_hospitalization_id, v_doctor, p_started_at, p_finished_at)
    RETURNING id INTO v_birth;

    INSERT INTO newborns (birth_id, sex, weight_g, height_cm, born_at)
    VALUES (v_birth, p_sex, p_weight_g, p_height_cm, p_born_at);

    RETURN v_birth;
END;
$$;

-- Пользователи. Только админ БД.
CREATE OR REPLACE FUNCTION create_user(p_login text, p_password text, p_role text)
RETURNS int
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_role smallint;
    v_id int;
BEGIN
    PERFORM assert_role('admin_db');
    SELECT id INTO v_role FROM roles WHERE code = p_role;
    IF v_role IS NULL THEN
        RAISE EXCEPTION 'Неизвестная роль %', p_role;
    END IF;

    INSERT INTO users (role_id, login, password_hash)
    VALUES (v_role, p_login, crypt(p_password, gen_salt('bf')))
    RETURNING id INTO v_id;
    RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION register_backup(p_file_name text, p_note text)
RETURNS int
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_id int;
BEGIN
    PERFORM assert_role('admin_db');
    INSERT INTO backup_records (created_by, file_name, note)
    VALUES (app_user_id(), p_file_name, p_note)
    RETURNING id INTO v_id;
    RETURN v_id;
END;
$$;

-- Представления.
CREATE VIEW v_bed_board
WITH (security_invoker = true) AS
SELECT
    d.name AS department_name,
    w.number AS ward_number,
    b.id AS bed_id,
    b.number AS bed_number,
    b.status,
    p.full_name AS patient_name
FROM beds b
JOIN wards w ON w.id = b.ward_id
JOIN departments d ON d.id = w.department_id
LEFT JOIN hospitalizations h ON h.bed_id = b.id AND h.status = 'active'
LEFT JOIN patients p ON p.id = h.patient_id;

CREATE VIEW v_head_summary AS
SELECT
    d.id AS department_id,
    d.name AS department_name,
    count(DISTINCT b.id) FILTER (WHERE b.status = 'free') AS free_beds,
    count(DISTINCT b.id) FILTER (WHERE b.status = 'occupied') AS occupied_beds,
    count(DISTINCT h.id) FILTER (WHERE h.status = 'active') AS active_stays,
    count(DISTINCT bi.id) AS births_total
FROM departments d
LEFT JOIN wards w ON w.department_id = d.id
LEFT JOIN beds b ON b.ward_id = w.id
LEFT JOIN hospitalizations h ON h.department_id = d.id
LEFT JOIN births bi ON bi.hospitalization_id = h.id
GROUP BY d.id, d.name;

CREATE VIEW v_today_appointments
WITH (security_invoker = true) AS
SELECT
    a.id,
    a.starts_at,
    a.status,
    a.duration_min,
    s.full_name AS doctor_name,
    r.number AS room_number,
    p.full_name AS patient_name,
    p.id AS patient_id
FROM appointments a
JOIN staff s ON s.id = a.doctor_id
JOIN rooms r ON r.id = a.room_id
LEFT JOIN patients p ON p.id = a.patient_id
WHERE a.starts_at::date = CURRENT_DATE;

-- Вход в базу. Пароль демо-пользователей задается в 02_seed.sql, не здесь.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'zarya_admin_db') THEN
        CREATE ROLE zarya_admin_db LOGIN PASSWORD 'Zarya-admin-2026';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'zarya_doctor') THEN
        CREATE ROLE zarya_doctor LOGIN PASSWORD 'Zarya-doctor-2026';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'zarya_head') THEN
        CREATE ROLE zarya_head LOGIN PASSWORD 'Zarya-head-2026';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'zarya_patient') THEN
        CREATE ROLE zarya_patient LOGIN PASSWORD 'Zarya-patient-2026';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'zarya_reception') THEN
        CREATE ROLE zarya_reception LOGIN PASSWORD 'Zarya-reception-2026';
    END IF;
END
$$;

GRANT USAGE ON SCHEMA public TO zarya_admin_db, zarya_doctor, zarya_head, zarya_patient, zarya_reception;

GRANT SELECT ON roles TO zarya_admin_db, zarya_doctor, zarya_head, zarya_patient, zarya_reception;
GRANT SELECT, INSERT, UPDATE ON users TO zarya_admin_db;
GRANT USAGE, SELECT ON SEQUENCE users_id_seq TO zarya_admin_db;
GRANT SELECT ON audit_log TO zarya_admin_db;
GRANT SELECT, INSERT ON backup_records TO zarya_admin_db;
GRANT USAGE, SELECT ON SEQUENCE backup_records_id_seq TO zarya_admin_db;

GRANT SELECT, INSERT, UPDATE ON patients, appointments, hospitalizations, births, newborns TO zarya_doctor;
GRANT SELECT, UPDATE ON beds, shifts, staff, staff_departments, departments, wards, rooms TO zarya_doctor;
GRANT USAGE, SELECT ON SEQUENCE births_id_seq, newborns_id_seq TO zarya_doctor;

GRANT SELECT ON v_head_summary, shifts, staff, departments, staff_departments TO zarya_head;
GRANT SELECT ON v_bed_board, v_today_appointments TO zarya_doctor, zarya_reception;

GRANT SELECT ON patients TO zarya_patient;
GRANT SELECT, UPDATE ON appointments TO zarya_patient;

GRANT SELECT, INSERT, UPDATE, DELETE ON patients TO zarya_reception;
GRANT SELECT, INSERT, UPDATE ON appointments, hospitalizations, beds TO zarya_reception;
GRANT SELECT ON departments, wards, rooms, staff, shifts, staff_departments TO zarya_reception;
GRANT USAGE, SELECT ON SEQUENCE patients_id_seq, appointments_id_seq, hospitalizations_id_seq TO zarya_reception;

GRANT EXECUTE ON FUNCTION book_appointment(int, int) TO zarya_reception, zarya_patient;
GRANT EXECUTE ON FUNCTION admit_patient(int, int) TO zarya_reception;
GRANT EXECUTE ON FUNCTION discharge_patient(int) TO zarya_reception;
GRANT EXECUTE ON FUNCTION release_bed(int) TO zarya_reception;
GRANT EXECUTE ON FUNCTION transfer_patient(int, int) TO zarya_doctor;
GRANT EXECUTE ON FUNCTION register_birth(int, timestamptz, timestamptz, text, int, numeric, timestamptz) TO zarya_doctor;
GRANT EXECUTE ON FUNCTION create_user(text, text, text) TO zarya_admin_db;
GRANT EXECUTE ON FUNCTION register_backup(text, text) TO zarya_admin_db;

REVOKE ALL ON FUNCTION book_appointment(int, int) FROM PUBLIC;
REVOKE ALL ON FUNCTION admit_patient(int, int) FROM PUBLIC;
REVOKE ALL ON FUNCTION transfer_patient(int, int) FROM PUBLIC;
REVOKE ALL ON FUNCTION discharge_patient(int) FROM PUBLIC;
REVOKE ALL ON FUNCTION release_bed(int) FROM PUBLIC;
REVOKE ALL ON FUNCTION register_birth(int, timestamptz, timestamptz, text, int, numeric, timestamptz) FROM PUBLIC;
REVOKE ALL ON FUNCTION create_user(text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION register_backup(text, text) FROM PUBLIC;

ALTER TABLE patients ENABLE ROW LEVEL SECURITY;
ALTER TABLE patients FORCE ROW LEVEL SECURITY;
ALTER TABLE hospitalizations ENABLE ROW LEVEL SECURITY;
ALTER TABLE hospitalizations FORCE ROW LEVEL SECURITY;
ALTER TABLE appointments ENABLE ROW LEVEL SECURITY;
ALTER TABLE appointments FORCE ROW LEVEL SECURITY;

CREATE POLICY patient_self ON patients
FOR SELECT TO zarya_patient
USING (user_id = app_user_id());

CREATE POLICY reception_patients ON patients
FOR ALL TO zarya_reception
USING (true)
WITH CHECK (true);

CREATE POLICY doctor_patients ON patients
FOR SELECT TO zarya_doctor
USING (
    EXISTS (
        SELECT 1
        FROM appointments a
        JOIN staff s ON s.id = a.doctor_id
        WHERE a.patient_id = patients.id
          AND s.user_id = app_user_id()
    )
    OR EXISTS (
        SELECT 1
        FROM hospitalizations h
        JOIN staff_departments sd ON sd.department_id = h.department_id
        JOIN staff s ON s.id = sd.staff_id
        WHERE h.patient_id = patients.id
          AND s.user_id = app_user_id()
    )
);

CREATE POLICY reception_hosp ON hospitalizations
FOR ALL TO zarya_reception
USING (true)
WITH CHECK (true);

CREATE POLICY doctor_hosp ON hospitalizations
FOR SELECT TO zarya_doctor
USING (
    EXISTS (
        SELECT 1
        FROM staff_departments sd
        JOIN staff s ON s.id = sd.staff_id
        WHERE sd.department_id = hospitalizations.department_id
          AND s.user_id = app_user_id()
    )
);

CREATE POLICY doctor_hosp_update ON hospitalizations
FOR UPDATE TO zarya_doctor
USING (
    EXISTS (
        SELECT 1
        FROM staff_departments sd
        JOIN staff s ON s.id = sd.staff_id
        WHERE sd.department_id = hospitalizations.department_id
          AND s.user_id = app_user_id()
    )
)
WITH CHECK (true);

CREATE POLICY patient_own_appointments ON appointments
FOR SELECT TO zarya_patient
USING (
    status = 'free'
    OR patient_id = (SELECT id FROM patients WHERE user_id = app_user_id())
);

CREATE POLICY patient_book ON appointments
FOR UPDATE TO zarya_patient
USING (status = 'free')
WITH CHECK (
    patient_id = (SELECT id FROM patients WHERE user_id = app_user_id())
);

CREATE POLICY patient_cancel ON appointments
FOR UPDATE TO zarya_patient
USING (
    status = 'booked'
    AND patient_id = (SELECT id FROM patients WHERE user_id = app_user_id())
)
WITH CHECK (
    status = 'cancelled'
    AND patient_id = (SELECT id FROM patients WHERE user_id = app_user_id())
);

CREATE POLICY reception_appointments ON appointments
FOR ALL TO zarya_reception
USING (true)
WITH CHECK (true);

CREATE POLICY doctor_appointments ON appointments
FOR SELECT TO zarya_doctor
USING (
    doctor_id = (SELECT id FROM staff WHERE user_id = app_user_id())
);
