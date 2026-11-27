-- Функции и настройки для сайта. Повторный запуск безопасен.

CREATE TABLE IF NOT EXISTS user_settings (
    user_id      int PRIMARY KEY REFERENCES users (id),
    theme        text NOT NULL DEFAULT 'light' CHECK (theme IN ('light', 'dark')),
    date_format  text NOT NULL DEFAULT 'DD.MM.YYYY' CHECK (date_format IN ('DD.MM.YYYY', 'YYYY-MM-DD')),
    page_size    int NOT NULL DEFAULT 20 CHECK (page_size IN (10, 20, 50)),
    saved_filter text NOT NULL DEFAULT ''
);

ALTER TABLE user_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE user_settings FORCE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS own_settings ON user_settings;
CREATE POLICY own_settings ON user_settings
FOR ALL
USING (user_id = app_user_id())
WITH CHECK (user_id = app_user_id());

GRANT SELECT, INSERT, UPDATE ON user_settings TO
    zarya_admin_db, zarya_doctor, zarya_head, zarya_patient, zarya_reception;

CREATE OR REPLACE FUNCTION list_open_slots()
RETURNS TABLE (
    id int,
    starts_at timestamptz,
    duration_min smallint,
    doctor_name text,
    room_number text,
    status text,
    patient_id int
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    PERFORM assert_role('reception', 'patient', 'doctor');
    RETURN QUERY
    SELECT a.id, a.starts_at, a.duration_min, s.full_name, rm.number, a.status, a.patient_id
    FROM appointments a
    JOIN staff s ON s.id = a.doctor_id
    JOIN rooms rm ON rm.id = a.room_id
    WHERE a.starts_at::date = CURRENT_DATE
      AND (
          app_role() = 'reception'
          OR (app_role() = 'doctor' AND a.doctor_id = (SELECT st.id FROM staff st WHERE st.user_id = app_user_id()))
          OR (
              app_role() = 'patient'
              AND (
                  a.status = 'free'
                  OR a.patient_id = (SELECT p.id FROM patients p WHERE p.user_id = app_user_id())
              )
          )
      )
    ORDER BY a.starts_at;
END;
$$;

CREATE OR REPLACE FUNCTION my_stays()
RETURNS TABLE (
    id int,
    status text,
    admitted_at timestamptz,
    discharged_at timestamptz,
    department_name text,
    ward_number text,
    bed_number text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    PERFORM assert_role('patient');
    RETURN QUERY
    SELECT h.id, h.status, h.admitted_at, h.discharged_at, d.name, w.number, b.number
    FROM hospitalizations h
    JOIN departments d ON d.id = h.department_id
    JOIN beds b ON b.id = h.bed_id
    JOIN wards w ON w.id = b.ward_id
    WHERE h.patient_id = (SELECT p.id FROM patients p WHERE p.user_id = app_user_id())
    ORDER BY h.admitted_at DESC;
END;
$$;

CREATE OR REPLACE FUNCTION summary_period(p_from date, p_to date)
RETURNS TABLE (
    department_name text,
    free_beds bigint,
    occupied_beds bigint,
    active_stays bigint,
    births_in_period bigint
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    PERFORM assert_role('head');
    RETURN QUERY
    SELECT
        d.name,
        count(DISTINCT b.id) FILTER (WHERE b.status = 'free'),
        count(DISTINCT b.id) FILTER (WHERE b.status = 'occupied'),
        count(DISTINCT h.id) FILTER (WHERE h.status = 'active'),
        count(DISTINCT bi.id) FILTER (
            WHERE bi.started_at::date BETWEEN p_from AND p_to
        )
    FROM departments d
    LEFT JOIN wards w ON w.department_id = d.id
    LEFT JOIN beds b ON b.ward_id = w.id
    LEFT JOIN hospitalizations h ON h.department_id = d.id
    LEFT JOIN births bi ON bi.hospitalization_id = h.id
    GROUP BY d.name
    ORDER BY d.name;
END;
$$;

REVOKE ALL ON FUNCTION list_open_slots() FROM PUBLIC;
REVOKE ALL ON FUNCTION my_stays() FROM PUBLIC;
REVOKE ALL ON FUNCTION summary_period(date, date) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION list_open_slots() TO zarya_reception, zarya_patient, zarya_doctor;
GRANT EXECUTE ON FUNCTION my_stays() TO zarya_patient;
GRANT EXECUTE ON FUNCTION summary_period(date, date) TO zarya_head;
