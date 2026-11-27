--
-- PostgreSQL database dump
--

\restrict MQm6LuTBkDS0nAfX4I1eflv1VeNQcUFsJExA3mRq8ZM88y073uu9GW5amYWYgla

-- Dumped from database version 16.14 (Debian 16.14-1.pgdg13+1)
-- Dumped by pg_dump version 16.14 (Debian 16.14-1.pgdg13+1)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: pgcrypto; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;


--
-- Name: EXTENSION pgcrypto; Type: COMMENT; Schema: -; Owner: 
--

COMMENT ON EXTENSION pgcrypto IS 'cryptographic functions';


--
-- Name: admit_patient(integer, integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.admit_patient(p_patient_id integer, p_bed_id integer) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


ALTER FUNCTION public.admit_patient(p_patient_id integer, p_bed_id integer) OWNER TO postgres;

--
-- Name: app_role(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.app_role() RETURNS text
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT r.code
    FROM users u
    JOIN roles r ON r.id = u.role_id
    WHERE u.id = app_user_id()
      AND u.is_active
$$;


ALTER FUNCTION public.app_role() OWNER TO postgres;

--
-- Name: app_user_id(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.app_user_id() RETURNS integer
    LANGUAGE sql STABLE
    AS $$
    SELECT NULLIF(current_setting('app.user_id', true), '')::int
$$;


ALTER FUNCTION public.app_user_id() OWNER TO postgres;

--
-- Name: assert_role(text[]); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.assert_role(VARIADIC allowed text[]) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
    IF app_role() IS NULL OR NOT (app_role() = ANY (allowed)) THEN
        RAISE EXCEPTION 'Недостаточно прав: требуется одна из ролей %', allowed;
    END IF;
END;
$$;


ALTER FUNCTION public.assert_role(VARIADIC allowed text[]) OWNER TO postgres;

--
-- Name: bed_status_counts(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.bed_status_counts() RETURNS TABLE(status text, total integer)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
    PERFORM assert_role('head', 'reception');
    RETURN QUERY
    SELECT b.status, count(*)::int
    FROM beds b
    GROUP BY b.status
    ORDER BY b.status;
END;
$$;


ALTER FUNCTION public.bed_status_counts() OWNER TO postgres;

--
-- Name: book_appointment(integer, integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.book_appointment(p_appointment_id integer, p_patient_id integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


ALTER FUNCTION public.book_appointment(p_appointment_id integer, p_patient_id integer) OWNER TO postgres;

--
-- Name: create_user(text, text, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.create_user(p_login text, p_password text, p_role text) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


ALTER FUNCTION public.create_user(p_login text, p_password text, p_role text) OWNER TO postgres;

--
-- Name: discharge_patient(integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.discharge_patient(p_hospitalization_id integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


ALTER FUNCTION public.discharge_patient(p_hospitalization_id integer) OWNER TO postgres;

--
-- Name: list_open_slots(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.list_open_slots() RETURNS TABLE(id integer, starts_at timestamp with time zone, duration_min smallint, doctor_name text, room_number text, status text, patient_id integer)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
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


ALTER FUNCTION public.list_open_slots() OWNER TO postgres;

--
-- Name: my_stays(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.my_stays() RETURNS TABLE(id integer, status text, admitted_at timestamp with time zone, discharged_at timestamp with time zone, department_name text, ward_number text, bed_number text)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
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


ALTER FUNCTION public.my_stays() OWNER TO postgres;

--
-- Name: patient_matches_user(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.patient_matches_user() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


ALTER FUNCTION public.patient_matches_user() OWNER TO postgres;

--
-- Name: register_backup(text, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.register_backup(p_file_name text, p_note text) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


ALTER FUNCTION public.register_backup(p_file_name text, p_note text) OWNER TO postgres;

--
-- Name: register_birth(integer, timestamp with time zone, timestamp with time zone, text, integer, numeric, timestamp with time zone); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.register_birth(p_hospitalization_id integer, p_started_at timestamp with time zone, p_finished_at timestamp with time zone, p_sex text, p_weight_g integer, p_height_cm numeric, p_born_at timestamp with time zone) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


ALTER FUNCTION public.register_birth(p_hospitalization_id integer, p_started_at timestamp with time zone, p_finished_at timestamp with time zone, p_sex text, p_weight_g integer, p_height_cm numeric, p_born_at timestamp with time zone) OWNER TO postgres;

--
-- Name: release_bed(integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.release_bed(p_bed_id integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


ALTER FUNCTION public.release_bed(p_bed_id integer) OWNER TO postgres;

--
-- Name: staff_matches_user(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.staff_matches_user() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


ALTER FUNCTION public.staff_matches_user() OWNER TO postgres;

--
-- Name: summary_period(date, date); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.summary_period(p_from date, p_to date) RETURNS TABLE(department_name text, free_beds bigint, occupied_beds bigint, active_stays bigint, births_in_period bigint)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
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


ALTER FUNCTION public.summary_period(p_from date, p_to date) OWNER TO postgres;

--
-- Name: transfer_patient(integer, integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.transfer_patient(p_hospitalization_id integer, p_new_bed_id integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


ALTER FUNCTION public.transfer_patient(p_hospitalization_id integer, p_new_bed_id integer) OWNER TO postgres;

--
-- Name: write_audit(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.write_audit() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

    INSERT INTO audit_log (user_id, entity, entity_id, action, old_data, new_data, client_ip, user_agent)
    VALUES (
        app_user_id(), TG_TABLE_NAME, row_id, TG_OP, payload_old, payload_new,
        NULLIF(current_setting('app.client_ip', true), ''),
        NULLIF(current_setting('app.user_agent', true), '')
    );

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$$;


ALTER FUNCTION public.write_audit() OWNER TO postgres;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: appointments; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.appointments (
    id integer NOT NULL,
    doctor_id integer NOT NULL,
    room_id integer NOT NULL,
    patient_id integer,
    starts_at timestamp with time zone NOT NULL,
    duration_min smallint DEFAULT 20 NOT NULL,
    status text DEFAULT 'free'::text NOT NULL,
    CONSTRAINT appointments_check CHECK ((((status = 'booked'::text) AND (patient_id IS NOT NULL)) OR ((status = 'free'::text) AND (patient_id IS NULL)) OR (status = 'cancelled'::text))),
    CONSTRAINT appointments_duration_min_check CHECK ((duration_min > 0)),
    CONSTRAINT appointments_status_check CHECK ((status = ANY (ARRAY['free'::text, 'booked'::text, 'cancelled'::text])))
);

ALTER TABLE ONLY public.appointments FORCE ROW LEVEL SECURITY;


ALTER TABLE public.appointments OWNER TO postgres;

--
-- Name: appointments_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.appointments_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.appointments_id_seq OWNER TO postgres;

--
-- Name: appointments_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.appointments_id_seq OWNED BY public.appointments.id;


--
-- Name: audit_log; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.audit_log (
    id bigint NOT NULL,
    user_id integer,
    happened_at timestamp with time zone DEFAULT now() NOT NULL,
    entity text NOT NULL,
    entity_id integer,
    action text NOT NULL,
    old_data jsonb,
    new_data jsonb,
    client_ip text,
    user_agent text
);


ALTER TABLE public.audit_log OWNER TO postgres;

--
-- Name: audit_log_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.audit_log_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.audit_log_id_seq OWNER TO postgres;

--
-- Name: audit_log_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.audit_log_id_seq OWNED BY public.audit_log.id;


--
-- Name: backup_records; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.backup_records (
    id integer NOT NULL,
    created_by integer NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    file_name text NOT NULL,
    note text
);


ALTER TABLE public.backup_records OWNER TO postgres;

--
-- Name: backup_records_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.backup_records_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.backup_records_id_seq OWNER TO postgres;

--
-- Name: backup_records_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.backup_records_id_seq OWNED BY public.backup_records.id;


--
-- Name: beds; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.beds (
    id integer NOT NULL,
    ward_id integer NOT NULL,
    number text NOT NULL,
    status text DEFAULT 'free'::text NOT NULL,
    CONSTRAINT beds_status_check CHECK ((status = ANY (ARRAY['free'::text, 'occupied'::text, 'sanitation'::text])))
);


ALTER TABLE public.beds OWNER TO postgres;

--
-- Name: beds_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.beds_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.beds_id_seq OWNER TO postgres;

--
-- Name: beds_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.beds_id_seq OWNED BY public.beds.id;


--
-- Name: births; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.births (
    id integer NOT NULL,
    hospitalization_id integer NOT NULL,
    doctor_id integer NOT NULL,
    started_at timestamp with time zone NOT NULL,
    finished_at timestamp with time zone,
    CONSTRAINT births_check CHECK (((finished_at IS NULL) OR (finished_at >= started_at)))
);


ALTER TABLE public.births OWNER TO postgres;

--
-- Name: births_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.births_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.births_id_seq OWNER TO postgres;

--
-- Name: births_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.births_id_seq OWNED BY public.births.id;


--
-- Name: departments; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.departments (
    id integer NOT NULL,
    name text NOT NULL
);


ALTER TABLE public.departments OWNER TO postgres;

--
-- Name: departments_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.departments_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.departments_id_seq OWNER TO postgres;

--
-- Name: departments_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.departments_id_seq OWNED BY public.departments.id;


--
-- Name: hospitalizations; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.hospitalizations (
    id integer NOT NULL,
    patient_id integer NOT NULL,
    department_id integer NOT NULL,
    bed_id integer NOT NULL,
    admitted_at timestamp with time zone DEFAULT now() NOT NULL,
    discharged_at timestamp with time zone,
    status text DEFAULT 'active'::text NOT NULL,
    CONSTRAINT hospitalizations_check CHECK ((((status = 'active'::text) AND (discharged_at IS NULL)) OR ((status = 'discharged'::text) AND (discharged_at IS NOT NULL) AND (discharged_at >= admitted_at)))),
    CONSTRAINT hospitalizations_status_check CHECK ((status = ANY (ARRAY['active'::text, 'discharged'::text])))
);

ALTER TABLE ONLY public.hospitalizations FORCE ROW LEVEL SECURITY;


ALTER TABLE public.hospitalizations OWNER TO postgres;

--
-- Name: hospitalizations_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.hospitalizations_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.hospitalizations_id_seq OWNER TO postgres;

--
-- Name: hospitalizations_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.hospitalizations_id_seq OWNED BY public.hospitalizations.id;


--
-- Name: newborns; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.newborns (
    id integer NOT NULL,
    birth_id integer NOT NULL,
    sex text NOT NULL,
    weight_g integer NOT NULL,
    height_cm numeric(4,1) NOT NULL,
    born_at timestamp with time zone NOT NULL,
    CONSTRAINT newborns_height_cm_check CHECK (((height_cm >= (20)::numeric) AND (height_cm <= (70)::numeric))),
    CONSTRAINT newborns_sex_check CHECK ((sex = ANY (ARRAY['female'::text, 'male'::text]))),
    CONSTRAINT newborns_weight_g_check CHECK (((weight_g >= 400) AND (weight_g <= 7000)))
);


ALTER TABLE public.newborns OWNER TO postgres;

--
-- Name: newborns_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.newborns_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.newborns_id_seq OWNER TO postgres;

--
-- Name: newborns_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.newborns_id_seq OWNED BY public.newborns.id;


--
-- Name: patients; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.patients (
    id integer NOT NULL,
    user_id integer,
    full_name text NOT NULL,
    birth_date date NOT NULL,
    phone text,
    oms_policy text NOT NULL,
    registered_on date NOT NULL,
    gestational_weeks smallint,
    blood_group text,
    allergy_note text,
    CONSTRAINT patients_gestational_weeks_check CHECK (((gestational_weeks >= 1) AND (gestational_weeks <= 45)))
);

ALTER TABLE ONLY public.patients FORCE ROW LEVEL SECURITY;


ALTER TABLE public.patients OWNER TO postgres;

--
-- Name: patients_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.patients_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.patients_id_seq OWNER TO postgres;

--
-- Name: patients_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.patients_id_seq OWNED BY public.patients.id;


--
-- Name: roles; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.roles (
    id smallint NOT NULL,
    code text NOT NULL,
    title text NOT NULL,
    CONSTRAINT roles_code_check CHECK ((code = ANY (ARRAY['admin_db'::text, 'doctor'::text, 'head'::text, 'patient'::text, 'reception'::text])))
);


ALTER TABLE public.roles OWNER TO postgres;

--
-- Name: roles_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.roles_id_seq
    AS smallint
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.roles_id_seq OWNER TO postgres;

--
-- Name: roles_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.roles_id_seq OWNED BY public.roles.id;


--
-- Name: rooms; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.rooms (
    id integer NOT NULL,
    department_id integer NOT NULL,
    number text NOT NULL
);


ALTER TABLE public.rooms OWNER TO postgres;

--
-- Name: rooms_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.rooms_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.rooms_id_seq OWNER TO postgres;

--
-- Name: rooms_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.rooms_id_seq OWNED BY public.rooms.id;


--
-- Name: shifts; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.shifts (
    id integer NOT NULL,
    staff_id integer NOT NULL,
    department_id integer NOT NULL,
    starts_at timestamp with time zone NOT NULL,
    ends_at timestamp with time zone NOT NULL,
    CONSTRAINT shifts_check CHECK ((ends_at > starts_at))
);


ALTER TABLE public.shifts OWNER TO postgres;

--
-- Name: shifts_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.shifts_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.shifts_id_seq OWNER TO postgres;

--
-- Name: shifts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.shifts_id_seq OWNED BY public.shifts.id;


--
-- Name: staff; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.staff (
    id integer NOT NULL,
    user_id integer NOT NULL,
    full_name text NOT NULL,
    phone_ext text
);


ALTER TABLE public.staff OWNER TO postgres;

--
-- Name: staff_departments; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.staff_departments (
    staff_id integer NOT NULL,
    department_id integer NOT NULL
);


ALTER TABLE public.staff_departments OWNER TO postgres;

--
-- Name: staff_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.staff_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.staff_id_seq OWNER TO postgres;

--
-- Name: staff_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.staff_id_seq OWNED BY public.staff.id;


--
-- Name: user_settings; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.user_settings (
    user_id integer NOT NULL,
    theme text DEFAULT 'light'::text NOT NULL,
    date_format text DEFAULT 'DD.MM.YYYY'::text NOT NULL,
    page_size integer DEFAULT 20 NOT NULL,
    saved_filter text DEFAULT ''::text NOT NULL,
    lang text DEFAULT 'ru'::text NOT NULL,
    CONSTRAINT user_settings_date_format_check CHECK ((date_format = ANY (ARRAY['DD.MM.YYYY'::text, 'YYYY-MM-DD'::text]))),
    CONSTRAINT user_settings_lang_check CHECK ((lang = ANY (ARRAY['ru'::text, 'en'::text]))),
    CONSTRAINT user_settings_page_size_check CHECK ((page_size = ANY (ARRAY[10, 20, 50]))),
    CONSTRAINT user_settings_theme_check CHECK ((theme = ANY (ARRAY['light'::text, 'dark'::text])))
);

ALTER TABLE ONLY public.user_settings FORCE ROW LEVEL SECURITY;


ALTER TABLE public.user_settings OWNER TO postgres;

--
-- Name: users; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.users (
    id integer NOT NULL,
    role_id smallint NOT NULL,
    login text NOT NULL,
    password_hash text NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.users OWNER TO postgres;

--
-- Name: users_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.users_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.users_id_seq OWNER TO postgres;

--
-- Name: users_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.users_id_seq OWNED BY public.users.id;


--
-- Name: wards; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.wards (
    id integer NOT NULL,
    department_id integer NOT NULL,
    number text NOT NULL
);


ALTER TABLE public.wards OWNER TO postgres;

--
-- Name: v_bed_board; Type: VIEW; Schema: public; Owner: postgres
--

CREATE VIEW public.v_bed_board WITH (security_invoker='true') AS
 SELECT d.name AS department_name,
    w.number AS ward_number,
    b.id AS bed_id,
    b.number AS bed_number,
    b.status,
    p.full_name AS patient_name
   FROM ((((public.beds b
     JOIN public.wards w ON ((w.id = b.ward_id)))
     JOIN public.departments d ON ((d.id = w.department_id)))
     LEFT JOIN public.hospitalizations h ON (((h.bed_id = b.id) AND (h.status = 'active'::text))))
     LEFT JOIN public.patients p ON ((p.id = h.patient_id)));


ALTER VIEW public.v_bed_board OWNER TO postgres;

--
-- Name: v_head_summary; Type: VIEW; Schema: public; Owner: postgres
--

CREATE VIEW public.v_head_summary AS
 SELECT d.id AS department_id,
    d.name AS department_name,
    count(DISTINCT b.id) FILTER (WHERE (b.status = 'free'::text)) AS free_beds,
    count(DISTINCT b.id) FILTER (WHERE (b.status = 'occupied'::text)) AS occupied_beds,
    count(DISTINCT h.id) FILTER (WHERE (h.status = 'active'::text)) AS active_stays,
    count(DISTINCT bi.id) AS births_total
   FROM ((((public.departments d
     LEFT JOIN public.wards w ON ((w.department_id = d.id)))
     LEFT JOIN public.beds b ON ((b.ward_id = w.id)))
     LEFT JOIN public.hospitalizations h ON ((h.department_id = d.id)))
     LEFT JOIN public.births bi ON ((bi.hospitalization_id = h.id)))
  GROUP BY d.id, d.name;


ALTER VIEW public.v_head_summary OWNER TO postgres;

--
-- Name: v_today_appointments; Type: VIEW; Schema: public; Owner: postgres
--

CREATE VIEW public.v_today_appointments WITH (security_invoker='true') AS
 SELECT a.id,
    a.starts_at,
    a.status,
    a.duration_min,
    s.full_name AS doctor_name,
    r.number AS room_number,
    p.full_name AS patient_name,
    p.id AS patient_id
   FROM (((public.appointments a
     JOIN public.staff s ON ((s.id = a.doctor_id)))
     JOIN public.rooms r ON ((r.id = a.room_id)))
     LEFT JOIN public.patients p ON ((p.id = a.patient_id)))
  WHERE ((a.starts_at)::date = CURRENT_DATE);


ALTER VIEW public.v_today_appointments OWNER TO postgres;

--
-- Name: wards_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.wards_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.wards_id_seq OWNER TO postgres;

--
-- Name: wards_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.wards_id_seq OWNED BY public.wards.id;


--
-- Name: appointments id; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.appointments ALTER COLUMN id SET DEFAULT nextval('public.appointments_id_seq'::regclass);


--
-- Name: audit_log id; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.audit_log ALTER COLUMN id SET DEFAULT nextval('public.audit_log_id_seq'::regclass);


--
-- Name: backup_records id; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.backup_records ALTER COLUMN id SET DEFAULT nextval('public.backup_records_id_seq'::regclass);


--
-- Name: beds id; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.beds ALTER COLUMN id SET DEFAULT nextval('public.beds_id_seq'::regclass);


--
-- Name: births id; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.births ALTER COLUMN id SET DEFAULT nextval('public.births_id_seq'::regclass);


--
-- Name: departments id; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.departments ALTER COLUMN id SET DEFAULT nextval('public.departments_id_seq'::regclass);


--
-- Name: hospitalizations id; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.hospitalizations ALTER COLUMN id SET DEFAULT nextval('public.hospitalizations_id_seq'::regclass);


--
-- Name: newborns id; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.newborns ALTER COLUMN id SET DEFAULT nextval('public.newborns_id_seq'::regclass);


--
-- Name: patients id; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.patients ALTER COLUMN id SET DEFAULT nextval('public.patients_id_seq'::regclass);


--
-- Name: roles id; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.roles ALTER COLUMN id SET DEFAULT nextval('public.roles_id_seq'::regclass);


--
-- Name: rooms id; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.rooms ALTER COLUMN id SET DEFAULT nextval('public.rooms_id_seq'::regclass);


--
-- Name: shifts id; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.shifts ALTER COLUMN id SET DEFAULT nextval('public.shifts_id_seq'::regclass);


--
-- Name: staff id; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.staff ALTER COLUMN id SET DEFAULT nextval('public.staff_id_seq'::regclass);


--
-- Name: users id; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.users ALTER COLUMN id SET DEFAULT nextval('public.users_id_seq'::regclass);


--
-- Name: wards id; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.wards ALTER COLUMN id SET DEFAULT nextval('public.wards_id_seq'::regclass);


--
-- Data for Name: appointments; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.appointments (id, doctor_id, room_id, patient_id, starts_at, duration_min, status) FROM stdin;
3	2	1	\N	2026-11-27 09:40:00+00	20	free
1	2	1	3	2026-11-27 09:00:00+00	20	booked
2	2	1	3	2026-11-27 09:20:00+00	20	cancelled
\.


--
-- Data for Name: audit_log; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.audit_log (id, user_id, happened_at, entity, entity_id, action, old_data, new_data, client_ip, user_agent) FROM stdin;
1	\N	2026-11-27 09:16:12.649845+00	users	1	INSERT	\N	{"id": 1, "login": "admin", "role_id": 1, "is_active": true, "created_at": "2026-11-27T09:16:12.649845+00:00", "password_hash": "$2a$06$6aGy8dta6B5ejSYhKYzL1eY1KIm0ySxAcAl8ejsZtb8/Pa8DgOgje"}	\N	\N
2	\N	2026-11-27 09:16:12.649845+00	users	2	INSERT	\N	{"id": 2, "login": "kuznetsova", "role_id": 2, "is_active": true, "created_at": "2026-11-27T09:16:12.649845+00:00", "password_hash": "$2a$06$B1udWb/Mr0Lqpx.LxjUXeeShK/yOpRMJo7ALWXwi/Bd86tWyUeBOe"}	\N	\N
3	\N	2026-11-27 09:16:12.649845+00	users	3	INSERT	\N	{"id": 3, "login": "smirnova", "role_id": 2, "is_active": true, "created_at": "2026-11-27T09:16:12.649845+00:00", "password_hash": "$2a$06$00QdLuUE0dX4tdlomjJqNudbaqv0bCe5nS9XLX4WYgAQZl.oedN2C"}	\N	\N
4	\N	2026-11-27 09:16:12.649845+00	users	4	INSERT	\N	{"id": 4, "login": "orlova", "role_id": 3, "is_active": true, "created_at": "2026-11-27T09:16:12.649845+00:00", "password_hash": "$2a$06$Pon1aI8nmWjd7mOrOLydS.otDCeyeCmUAj4xpb5KJlz2NAdp3jO52"}	\N	\N
5	\N	2026-11-27 09:16:12.649845+00	users	5	INSERT	\N	{"id": 5, "login": "lebedeva", "role_id": 4, "is_active": true, "created_at": "2026-11-27T09:16:12.649845+00:00", "password_hash": "$2a$06$nwKIaC/CMAbGDWuej2EWzudYyFy483jyun3GkrKCyfHr9GAY5bdCW"}	\N	\N
6	\N	2026-11-27 09:16:12.649845+00	users	6	INSERT	\N	{"id": 6, "login": "sokolova_p", "role_id": 4, "is_active": true, "created_at": "2026-11-27T09:16:12.649845+00:00", "password_hash": "$2a$06$jxOOiDP.4a1WzFYO8yhALOoZG2egsIX2YAcpQRq.BsGqRnOouPll6"}	\N	\N
7	\N	2026-11-27 09:16:12.649845+00	users	7	INSERT	\N	{"id": 7, "login": "morozova", "role_id": 4, "is_active": true, "created_at": "2026-11-27T09:16:12.649845+00:00", "password_hash": "$2a$06$peru9EWROf57yVnvsQlPYOAboChkgEJjIco.Xi1v31eJEp/kd9gK6"}	\N	\N
8	\N	2026-11-27 09:16:12.649845+00	users	8	INSERT	\N	{"id": 8, "login": "belova", "role_id": 5, "is_active": true, "created_at": "2026-11-27T09:16:12.649845+00:00", "password_hash": "$2a$06$EWfpOPcQRT7QmmdKsdhSyuBVBf5FPKKs64I/0uIFKSAQvqid9Pzh."}	\N	\N
9	\N	2026-11-27 09:16:12.683971+00	patients	1	INSERT	\N	{"id": 1, "phone": "+7-900-100-00-03", "user_id": 5, "full_name": "Лебедева Мария Андреевна", "birth_date": "1994-01-20", "oms_policy": "7700000000000003", "blood_group": "B(III) Rh-", "allergy_note": null, "registered_on": "2026-05-20", "gestational_weeks": 36}	\N	\N
10	\N	2026-11-27 09:16:12.683971+00	patients	2	INSERT	\N	{"id": 2, "phone": "+7-900-100-00-02", "user_id": 6, "full_name": "Васильева Дарья Олеговна", "birth_date": "1998-11-03", "oms_policy": "7700000000000002", "blood_group": "O(I) Rh+", "allergy_note": "пенициллин", "registered_on": "2026-07-15", "gestational_weeks": 28}	\N	\N
11	\N	2026-11-27 09:16:12.683971+00	patients	3	INSERT	\N	{"id": 3, "phone": "+7-900-100-00-01", "user_id": 7, "full_name": "Морозова Ирина Сергеевна", "birth_date": "1996-04-12", "oms_policy": "7700000000000001", "blood_group": "A(II) Rh+", "allergy_note": null, "registered_on": "2026-06-02", "gestational_weeks": 32}	\N	\N
12	\N	2026-11-27 09:16:12.696277+00	appointments	1	INSERT	\N	{"id": 1, "status": "free", "room_id": 1, "doctor_id": 2, "starts_at": "2026-11-27T09:00:00+00:00", "patient_id": null, "duration_min": 20}	\N	\N
13	\N	2026-11-27 09:16:12.696277+00	appointments	2	INSERT	\N	{"id": 2, "status": "free", "room_id": 1, "doctor_id": 2, "starts_at": "2026-11-27T09:20:00+00:00", "patient_id": null, "duration_min": 20}	\N	\N
14	\N	2026-11-27 09:16:12.696277+00	appointments	3	INSERT	\N	{"id": 3, "status": "free", "room_id": 1, "doctor_id": 2, "starts_at": "2026-11-27T09:40:00+00:00", "patient_id": null, "duration_min": 20}	\N	\N
15	8	2026-11-27 09:16:12.849958+00	appointments	1	UPDATE	{"id": 1, "status": "free", "room_id": 1, "doctor_id": 2, "starts_at": "2026-11-27T09:00:00+00:00", "patient_id": null, "duration_min": 20}	{"id": 1, "status": "booked", "room_id": 1, "doctor_id": 2, "starts_at": "2026-11-27T09:00:00+00:00", "patient_id": 3, "duration_min": 20}	\N	\N
16	8	2026-11-27 09:16:12.854675+00	hospitalizations	1	INSERT	\N	{"id": 1, "bed_id": 3, "status": "active", "patient_id": 1, "admitted_at": "2026-11-27T09:16:12.854675+00:00", "department_id": 3, "discharged_at": null}	\N	\N
17	2	2026-11-27 09:16:12.860372+00	hospitalizations	1	UPDATE	{"id": 1, "bed_id": 3, "status": "active", "patient_id": 1, "admitted_at": "2026-11-27T09:16:12.854675+00:00", "department_id": 3, "discharged_at": null}	{"id": 1, "bed_id": 5, "status": "active", "patient_id": 1, "admitted_at": "2026-11-27T09:16:12.854675+00:00", "department_id": 4, "discharged_at": null}	\N	\N
18	3	2026-11-27 09:16:12.864567+00	births	1	INSERT	\N	{"id": 1, "doctor_id": 2, "started_at": "2026-11-27T05:16:12.864567+00:00", "finished_at": "2026-11-27T08:16:12.864567+00:00", "hospitalization_id": 1}	\N	\N
19	3	2026-11-27 09:16:12.864567+00	newborns	1	INSERT	\N	{"id": 1, "sex": "female", "born_at": "2026-11-27T08:16:12.864567+00:00", "birth_id": 1, "weight_g": 3250, "height_cm": 50.0}	\N	\N
20	8	2026-11-27 09:16:12.869279+00	hospitalizations	1	UPDATE	{"id": 1, "bed_id": 5, "status": "active", "patient_id": 1, "admitted_at": "2026-11-27T09:16:12.854675+00:00", "department_id": 4, "discharged_at": null}	{"id": 1, "bed_id": 5, "status": "discharged", "patient_id": 1, "admitted_at": "2026-11-27T09:16:12.854675+00:00", "department_id": 4, "discharged_at": "2026-11-27T09:16:12.869279+00:00"}	\N	\N
21	8	2026-11-27 09:33:55.981811+00	patients	4	INSERT	\N	{"id": 4, "phone": "+70000000000", "user_id": null, "full_name": "Тестова Реда Удаловна", "birth_date": "2000-01-02", "oms_policy": "775772035976", "blood_group": "I", "allergy_note": "нет", "registered_on": "2026-01-01", "gestational_weeks": 12}	\N	\N
22	8	2026-11-27 09:33:56.002609+00	patients	4	UPDATE	{"id": 4, "phone": "+70000000000", "user_id": null, "full_name": "Тестова Реда Удаловна", "birth_date": "2000-01-02", "oms_policy": "775772035976", "blood_group": "I", "allergy_note": "нет", "registered_on": "2026-01-01", "gestational_weeks": 12}	{"id": 4, "phone": "+70000000001", "user_id": null, "full_name": "Тестова Реда Удаловна", "birth_date": "2000-01-02", "oms_policy": "775772035976", "blood_group": "I", "allergy_note": "нет", "registered_on": "2026-01-01", "gestational_weeks": 13}	\N	\N
23	\N	2026-11-27 09:34:43.68019+00	patients	4	DELETE	{"id": 4, "phone": "+70000000001", "user_id": null, "full_name": "Тестова Реда Удаловна", "birth_date": "2000-01-02", "oms_policy": "775772035976", "blood_group": "I", "allergy_note": "нет", "registered_on": "2026-01-01", "gestational_weeks": 13}	\N	\N	\N
24	8	2026-11-27 09:34:45.019967+00	patients	5	INSERT	\N	{"id": 5, "phone": "+70000000000", "user_id": null, "full_name": "Тестова Реда Удаловна", "birth_date": "2000-01-02", "oms_policy": "775772085016", "blood_group": "I", "allergy_note": "нет", "registered_on": "2026-01-01", "gestational_weeks": 12}	\N	\N
25	8	2026-11-27 09:34:45.038163+00	patients	5	UPDATE	{"id": 5, "phone": "+70000000000", "user_id": null, "full_name": "Тестова Реда Удаловна", "birth_date": "2000-01-02", "oms_policy": "775772085016", "blood_group": "I", "allergy_note": "нет", "registered_on": "2026-01-01", "gestational_weeks": 12}	{"id": 5, "phone": "+70000000001", "user_id": null, "full_name": "Тестова Реда Удаловна", "birth_date": "2000-01-02", "oms_policy": "775772085016", "blood_group": "I", "allergy_note": "нет", "registered_on": "2026-01-01", "gestational_weeks": 13}	\N	\N
26	8	2026-11-27 09:34:45.792057+00	patients	5	DELETE	{"id": 5, "phone": "+70000000001", "user_id": null, "full_name": "Тестова Реда Удаловна", "birth_date": "2000-01-02", "oms_policy": "775772085016", "blood_group": "I", "allergy_note": "нет", "registered_on": "2026-01-01", "gestational_weeks": 13}	\N	\N	\N
27	8	2026-11-27 09:34:45.816396+00	appointments	2	UPDATE	{"id": 2, "status": "free", "room_id": 1, "doctor_id": 2, "starts_at": "2026-11-27T09:20:00+00:00", "patient_id": null, "duration_min": 20}	{"id": 2, "status": "booked", "room_id": 1, "doctor_id": 2, "starts_at": "2026-11-27T09:20:00+00:00", "patient_id": 3, "duration_min": 20}	\N	\N
28	8	2026-11-27 09:34:45.825658+00	appointments	2	UPDATE	{"id": 2, "status": "booked", "room_id": 1, "doctor_id": 2, "starts_at": "2026-11-27T09:20:00+00:00", "patient_id": 3, "duration_min": 20}	{"id": 2, "status": "cancelled", "room_id": 1, "doctor_id": 2, "starts_at": "2026-11-27T09:20:00+00:00", "patient_id": 3, "duration_min": 20}	\N	\N
\.


--
-- Data for Name: backup_records; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.backup_records (id, created_by, created_at, file_name, note) FROM stdin;
1	1	2026-11-27 09:16:12.872302+00	zarya-2026-11-27.dump	учебный полный дамп
2	1	2026-11-27 09:16:19.538289+00	zarya-2026-11-27T09-16-19-296Z.sql	дамп pg_dump
3	1	2026-11-27 09:33:55.90286+00	zarya-2026-11-27T09-33-55-657Z.sql	дамп pg_dump
4	1	2026-11-27 09:34:44.944643+00	zarya-2026-11-27T09-34-44-704Z.sql	дамп pg_dump
\.


--
-- Data for Name: beds; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.beds (id, ward_id, number, status) FROM stdin;
1	2	1	free
2	1	2	free
4	3	2	free
6	4	2	free
7	4	1	free
8	5	1	free
3	1	1	sanitation
5	3	1	sanitation
\.


--
-- Data for Name: births; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.births (id, hospitalization_id, doctor_id, started_at, finished_at) FROM stdin;
1	1	2	2026-11-27 05:16:12.864567+00	2026-11-27 08:16:12.864567+00
\.


--
-- Data for Name: departments; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.departments (id, name) FROM stdin;
1	Женская консультация
2	Приемное отделение
3	Отделение патологии беременности
4	Родильное отделение
5	Послеродовое отделение
6	Отделение новорожденных
\.


--
-- Data for Name: hospitalizations; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.hospitalizations (id, patient_id, department_id, bed_id, admitted_at, discharged_at, status) FROM stdin;
1	1	4	5	2026-11-27 09:16:12.854675+00	2026-11-27 09:16:12.869279+00	discharged
\.


--
-- Data for Name: newborns; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.newborns (id, birth_id, sex, weight_g, height_cm, born_at) FROM stdin;
1	1	female	3250	50.0	2026-11-27 08:16:12.864567+00
\.


--
-- Data for Name: patients; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.patients (id, user_id, full_name, birth_date, phone, oms_policy, registered_on, gestational_weeks, blood_group, allergy_note) FROM stdin;
1	5	Лебедева Мария Андреевна	1994-01-20	+7-900-100-00-03	7700000000000003	2026-05-20	36	B(III) Rh-	\N
2	6	Васильева Дарья Олеговна	1998-11-03	+7-900-100-00-02	7700000000000002	2026-07-15	28	O(I) Rh+	пенициллин
3	7	Морозова Ирина Сергеевна	1996-04-12	+7-900-100-00-01	7700000000000001	2026-06-02	32	A(II) Rh+	\N
\.


--
-- Data for Name: roles; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.roles (id, code, title) FROM stdin;
1	admin_db	Админ БД
2	doctor	Врач
3	head	Зав. отделения
4	patient	Пациент
5	reception	Ресепшн
\.


--
-- Data for Name: rooms; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.rooms (id, department_id, number) FROM stdin;
1	1	12
2	1	14
\.


--
-- Data for Name: shifts; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.shifts (id, staff_id, department_id, starts_at, ends_at) FROM stdin;
1	1	3	2026-11-27 08:00:00+00	2026-11-27 20:00:00+00
2	2	4	2026-11-27 14:00:00+00	2026-11-27 20:00:00+00
3	2	1	2026-11-27 08:00:00+00	2026-11-27 14:00:00+00
4	4	1	2026-11-27 08:00:00+00	2026-11-27 20:00:00+00
\.


--
-- Data for Name: staff; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.staff (id, user_id, full_name, phone_ext) FROM stdin;
1	2	Кузнецова Елена Павловна	102
2	3	Смирнова Анна Игоревна	101
3	4	Орлова Наталья Викторовна	201
4	8	Белова Ольга Дмитриевна	301
\.


--
-- Data for Name: staff_departments; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.staff_departments (staff_id, department_id) FROM stdin;
4	1
2	1
4	2
1	3
3	4
2	4
1	5
\.


--
-- Data for Name: user_settings; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.user_settings (user_id, theme, date_format, page_size, saved_filter, lang) FROM stdin;
\.


--
-- Data for Name: users; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.users (id, role_id, login, password_hash, is_active, created_at) FROM stdin;
1	1	admin	$2a$06$6aGy8dta6B5ejSYhKYzL1eY1KIm0ySxAcAl8ejsZtb8/Pa8DgOgje	t	2026-11-27 09:16:12.649845+00
2	2	kuznetsova	$2a$06$B1udWb/Mr0Lqpx.LxjUXeeShK/yOpRMJo7ALWXwi/Bd86tWyUeBOe	t	2026-11-27 09:16:12.649845+00
3	2	smirnova	$2a$06$00QdLuUE0dX4tdlomjJqNudbaqv0bCe5nS9XLX4WYgAQZl.oedN2C	t	2026-11-27 09:16:12.649845+00
4	3	orlova	$2a$06$Pon1aI8nmWjd7mOrOLydS.otDCeyeCmUAj4xpb5KJlz2NAdp3jO52	t	2026-11-27 09:16:12.649845+00
5	4	lebedeva	$2a$06$nwKIaC/CMAbGDWuej2EWzudYyFy483jyun3GkrKCyfHr9GAY5bdCW	t	2026-11-27 09:16:12.649845+00
6	4	sokolova_p	$2a$06$jxOOiDP.4a1WzFYO8yhALOoZG2egsIX2YAcpQRq.BsGqRnOouPll6	t	2026-11-27 09:16:12.649845+00
7	4	morozova	$2a$06$peru9EWROf57yVnvsQlPYOAboChkgEJjIco.Xi1v31eJEp/kd9gK6	t	2026-11-27 09:16:12.649845+00
8	5	belova	$2a$06$EWfpOPcQRT7QmmdKsdhSyuBVBf5FPKKs64I/0uIFKSAQvqid9Pzh.	t	2026-11-27 09:16:12.649845+00
\.


--
-- Data for Name: wards; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.wards (id, department_id, number) FROM stdin;
1	3	201
2	3	202
3	4	301
4	5	401
5	6	501
\.


--
-- Name: appointments_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.appointments_id_seq', 3, true);


--
-- Name: audit_log_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.audit_log_id_seq', 28, true);


--
-- Name: backup_records_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.backup_records_id_seq', 4, true);


--
-- Name: beds_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.beds_id_seq', 8, true);


--
-- Name: births_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.births_id_seq', 1, true);


--
-- Name: departments_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.departments_id_seq', 6, true);


--
-- Name: hospitalizations_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.hospitalizations_id_seq', 1, true);


--
-- Name: newborns_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.newborns_id_seq', 1, true);


--
-- Name: patients_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.patients_id_seq', 5, true);


--
-- Name: roles_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.roles_id_seq', 5, true);


--
-- Name: rooms_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.rooms_id_seq', 2, true);


--
-- Name: shifts_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.shifts_id_seq', 4, true);


--
-- Name: staff_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.staff_id_seq', 4, true);


--
-- Name: users_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.users_id_seq', 8, true);


--
-- Name: wards_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.wards_id_seq', 5, true);


--
-- Name: appointments appointments_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.appointments
    ADD CONSTRAINT appointments_pkey PRIMARY KEY (id);


--
-- Name: audit_log audit_log_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.audit_log
    ADD CONSTRAINT audit_log_pkey PRIMARY KEY (id);


--
-- Name: backup_records backup_records_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.backup_records
    ADD CONSTRAINT backup_records_pkey PRIMARY KEY (id);


--
-- Name: beds beds_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.beds
    ADD CONSTRAINT beds_pkey PRIMARY KEY (id);


--
-- Name: beds beds_ward_id_number_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.beds
    ADD CONSTRAINT beds_ward_id_number_key UNIQUE (ward_id, number);


--
-- Name: births births_hospitalization_id_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.births
    ADD CONSTRAINT births_hospitalization_id_key UNIQUE (hospitalization_id);


--
-- Name: births births_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.births
    ADD CONSTRAINT births_pkey PRIMARY KEY (id);


--
-- Name: departments departments_name_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.departments
    ADD CONSTRAINT departments_name_key UNIQUE (name);


--
-- Name: departments departments_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.departments
    ADD CONSTRAINT departments_pkey PRIMARY KEY (id);


--
-- Name: hospitalizations hospitalizations_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.hospitalizations
    ADD CONSTRAINT hospitalizations_pkey PRIMARY KEY (id);


--
-- Name: newborns newborns_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.newborns
    ADD CONSTRAINT newborns_pkey PRIMARY KEY (id);


--
-- Name: patients patients_oms_policy_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.patients
    ADD CONSTRAINT patients_oms_policy_key UNIQUE (oms_policy);


--
-- Name: patients patients_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.patients
    ADD CONSTRAINT patients_pkey PRIMARY KEY (id);


--
-- Name: patients patients_user_id_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.patients
    ADD CONSTRAINT patients_user_id_key UNIQUE (user_id);


--
-- Name: roles roles_code_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.roles
    ADD CONSTRAINT roles_code_key UNIQUE (code);


--
-- Name: roles roles_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.roles
    ADD CONSTRAINT roles_pkey PRIMARY KEY (id);


--
-- Name: rooms rooms_department_id_number_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.rooms
    ADD CONSTRAINT rooms_department_id_number_key UNIQUE (department_id, number);


--
-- Name: rooms rooms_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.rooms
    ADD CONSTRAINT rooms_pkey PRIMARY KEY (id);


--
-- Name: shifts shifts_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.shifts
    ADD CONSTRAINT shifts_pkey PRIMARY KEY (id);


--
-- Name: staff_departments staff_departments_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.staff_departments
    ADD CONSTRAINT staff_departments_pkey PRIMARY KEY (staff_id, department_id);


--
-- Name: staff staff_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.staff
    ADD CONSTRAINT staff_pkey PRIMARY KEY (id);


--
-- Name: staff staff_user_id_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.staff
    ADD CONSTRAINT staff_user_id_key UNIQUE (user_id);


--
-- Name: user_settings user_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_settings
    ADD CONSTRAINT user_settings_pkey PRIMARY KEY (user_id);


--
-- Name: users users_login_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_login_key UNIQUE (login);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);


--
-- Name: wards wards_department_id_number_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.wards
    ADD CONSTRAINT wards_department_id_number_key UNIQUE (department_id, number);


--
-- Name: wards wards_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.wards
    ADD CONSTRAINT wards_pkey PRIMARY KEY (id);


--
-- Name: appointments_doctor_slot; Type: INDEX; Schema: public; Owner: postgres
--

CREATE UNIQUE INDEX appointments_doctor_slot ON public.appointments USING btree (doctor_id, starts_at) WHERE (status <> 'cancelled'::text);


--
-- Name: one_active_patient_per_bed; Type: INDEX; Schema: public; Owner: postgres
--

CREATE UNIQUE INDEX one_active_patient_per_bed ON public.hospitalizations USING btree (bed_id) WHERE (status = 'active'::text);


--
-- Name: one_active_stay_per_patient; Type: INDEX; Schema: public; Owner: postgres
--

CREATE UNIQUE INDEX one_active_stay_per_patient ON public.hospitalizations USING btree (patient_id) WHERE (status = 'active'::text);


--
-- Name: appointments audit_appointments; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER audit_appointments AFTER INSERT OR DELETE OR UPDATE ON public.appointments FOR EACH ROW EXECUTE FUNCTION public.write_audit();


--
-- Name: births audit_births; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER audit_births AFTER INSERT OR DELETE OR UPDATE ON public.births FOR EACH ROW EXECUTE FUNCTION public.write_audit();


--
-- Name: hospitalizations audit_hospitalizations; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER audit_hospitalizations AFTER INSERT OR DELETE OR UPDATE ON public.hospitalizations FOR EACH ROW EXECUTE FUNCTION public.write_audit();


--
-- Name: newborns audit_newborns; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER audit_newborns AFTER INSERT OR DELETE OR UPDATE ON public.newborns FOR EACH ROW EXECUTE FUNCTION public.write_audit();


--
-- Name: patients audit_patients; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER audit_patients AFTER INSERT OR DELETE OR UPDATE ON public.patients FOR EACH ROW EXECUTE FUNCTION public.write_audit();


--
-- Name: users audit_users; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER audit_users AFTER INSERT OR DELETE OR UPDATE ON public.users FOR EACH ROW EXECUTE FUNCTION public.write_audit();


--
-- Name: patients patient_role_check; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER patient_role_check BEFORE INSERT OR UPDATE OF user_id ON public.patients FOR EACH ROW EXECUTE FUNCTION public.patient_matches_user();


--
-- Name: staff staff_role_check; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER staff_role_check BEFORE INSERT OR UPDATE OF user_id ON public.staff FOR EACH ROW EXECUTE FUNCTION public.staff_matches_user();


--
-- Name: appointments appointments_doctor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.appointments
    ADD CONSTRAINT appointments_doctor_id_fkey FOREIGN KEY (doctor_id) REFERENCES public.staff(id);


--
-- Name: appointments appointments_patient_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.appointments
    ADD CONSTRAINT appointments_patient_id_fkey FOREIGN KEY (patient_id) REFERENCES public.patients(id);


--
-- Name: appointments appointments_room_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.appointments
    ADD CONSTRAINT appointments_room_id_fkey FOREIGN KEY (room_id) REFERENCES public.rooms(id);


--
-- Name: audit_log audit_log_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.audit_log
    ADD CONSTRAINT audit_log_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: backup_records backup_records_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.backup_records
    ADD CONSTRAINT backup_records_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: beds beds_ward_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.beds
    ADD CONSTRAINT beds_ward_id_fkey FOREIGN KEY (ward_id) REFERENCES public.wards(id);


--
-- Name: births births_doctor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.births
    ADD CONSTRAINT births_doctor_id_fkey FOREIGN KEY (doctor_id) REFERENCES public.staff(id);


--
-- Name: births births_hospitalization_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.births
    ADD CONSTRAINT births_hospitalization_id_fkey FOREIGN KEY (hospitalization_id) REFERENCES public.hospitalizations(id);


--
-- Name: hospitalizations hospitalizations_bed_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.hospitalizations
    ADD CONSTRAINT hospitalizations_bed_id_fkey FOREIGN KEY (bed_id) REFERENCES public.beds(id);


--
-- Name: hospitalizations hospitalizations_department_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.hospitalizations
    ADD CONSTRAINT hospitalizations_department_id_fkey FOREIGN KEY (department_id) REFERENCES public.departments(id);


--
-- Name: hospitalizations hospitalizations_patient_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.hospitalizations
    ADD CONSTRAINT hospitalizations_patient_id_fkey FOREIGN KEY (patient_id) REFERENCES public.patients(id);


--
-- Name: newborns newborns_birth_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.newborns
    ADD CONSTRAINT newborns_birth_id_fkey FOREIGN KEY (birth_id) REFERENCES public.births(id);


--
-- Name: patients patients_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.patients
    ADD CONSTRAINT patients_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: rooms rooms_department_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.rooms
    ADD CONSTRAINT rooms_department_id_fkey FOREIGN KEY (department_id) REFERENCES public.departments(id);


--
-- Name: shifts shifts_department_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.shifts
    ADD CONSTRAINT shifts_department_id_fkey FOREIGN KEY (department_id) REFERENCES public.departments(id);


--
-- Name: shifts shifts_staff_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.shifts
    ADD CONSTRAINT shifts_staff_id_fkey FOREIGN KEY (staff_id) REFERENCES public.staff(id);


--
-- Name: staff_departments staff_departments_department_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.staff_departments
    ADD CONSTRAINT staff_departments_department_id_fkey FOREIGN KEY (department_id) REFERENCES public.departments(id);


--
-- Name: staff_departments staff_departments_staff_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.staff_departments
    ADD CONSTRAINT staff_departments_staff_id_fkey FOREIGN KEY (staff_id) REFERENCES public.staff(id);


--
-- Name: staff staff_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.staff
    ADD CONSTRAINT staff_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: user_settings user_settings_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_settings
    ADD CONSTRAINT user_settings_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: users users_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.roles(id);


--
-- Name: wards wards_department_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.wards
    ADD CONSTRAINT wards_department_id_fkey FOREIGN KEY (department_id) REFERENCES public.departments(id);


--
-- Name: appointments; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.appointments ENABLE ROW LEVEL SECURITY;

--
-- Name: appointments doctor_appointments; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY doctor_appointments ON public.appointments FOR SELECT TO zarya_doctor USING ((doctor_id = ( SELECT staff.id
   FROM public.staff
  WHERE (staff.user_id = public.app_user_id()))));


--
-- Name: hospitalizations doctor_hosp; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY doctor_hosp ON public.hospitalizations FOR SELECT TO zarya_doctor USING ((EXISTS ( SELECT 1
   FROM (public.staff_departments sd
     JOIN public.staff s ON ((s.id = sd.staff_id)))
  WHERE ((sd.department_id = hospitalizations.department_id) AND (s.user_id = public.app_user_id())))));


--
-- Name: hospitalizations doctor_hosp_update; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY doctor_hosp_update ON public.hospitalizations FOR UPDATE TO zarya_doctor USING ((EXISTS ( SELECT 1
   FROM (public.staff_departments sd
     JOIN public.staff s ON ((s.id = sd.staff_id)))
  WHERE ((sd.department_id = hospitalizations.department_id) AND (s.user_id = public.app_user_id()))))) WITH CHECK (true);


--
-- Name: patients doctor_patients; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY doctor_patients ON public.patients FOR SELECT TO zarya_doctor USING (((EXISTS ( SELECT 1
   FROM (public.appointments a
     JOIN public.staff s ON ((s.id = a.doctor_id)))
  WHERE ((a.patient_id = patients.id) AND (s.user_id = public.app_user_id())))) OR (EXISTS ( SELECT 1
   FROM ((public.hospitalizations h
     JOIN public.staff_departments sd ON ((sd.department_id = h.department_id)))
     JOIN public.staff s ON ((s.id = sd.staff_id)))
  WHERE ((h.patient_id = patients.id) AND (s.user_id = public.app_user_id()))))));


--
-- Name: hospitalizations; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.hospitalizations ENABLE ROW LEVEL SECURITY;

--
-- Name: user_settings own_settings; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY own_settings ON public.user_settings USING ((user_id = public.app_user_id())) WITH CHECK ((user_id = public.app_user_id()));


--
-- Name: appointments patient_book; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY patient_book ON public.appointments FOR UPDATE TO zarya_patient USING ((status = 'free'::text)) WITH CHECK ((patient_id = ( SELECT patients.id
   FROM public.patients
  WHERE (patients.user_id = public.app_user_id()))));


--
-- Name: appointments patient_cancel; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY patient_cancel ON public.appointments FOR UPDATE TO zarya_patient USING (((status = 'booked'::text) AND (patient_id = ( SELECT patients.id
   FROM public.patients
  WHERE (patients.user_id = public.app_user_id()))))) WITH CHECK (((status = 'cancelled'::text) AND (patient_id = ( SELECT patients.id
   FROM public.patients
  WHERE (patients.user_id = public.app_user_id())))));


--
-- Name: appointments patient_own_appointments; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY patient_own_appointments ON public.appointments FOR SELECT TO zarya_patient USING (((status = 'free'::text) OR (patient_id = ( SELECT patients.id
   FROM public.patients
  WHERE (patients.user_id = public.app_user_id())))));


--
-- Name: patients patient_self; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY patient_self ON public.patients FOR SELECT TO zarya_patient USING ((user_id = public.app_user_id()));


--
-- Name: patients; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.patients ENABLE ROW LEVEL SECURITY;

--
-- Name: appointments reception_appointments; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY reception_appointments ON public.appointments TO zarya_reception USING (true) WITH CHECK (true);


--
-- Name: hospitalizations reception_hosp; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY reception_hosp ON public.hospitalizations TO zarya_reception USING (true) WITH CHECK (true);


--
-- Name: patients reception_patients; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY reception_patients ON public.patients TO zarya_reception USING (true) WITH CHECK (true);


--
-- Name: user_settings; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.user_settings ENABLE ROW LEVEL SECURITY;

--
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: pg_database_owner
--

GRANT USAGE ON SCHEMA public TO zarya_admin_db;
GRANT USAGE ON SCHEMA public TO zarya_doctor;
GRANT USAGE ON SCHEMA public TO zarya_head;
GRANT USAGE ON SCHEMA public TO zarya_patient;
GRANT USAGE ON SCHEMA public TO zarya_reception;


--
-- Name: FUNCTION admit_patient(p_patient_id integer, p_bed_id integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.admit_patient(p_patient_id integer, p_bed_id integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.admit_patient(p_patient_id integer, p_bed_id integer) TO zarya_reception;


--
-- Name: FUNCTION bed_status_counts(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.bed_status_counts() FROM PUBLIC;
GRANT ALL ON FUNCTION public.bed_status_counts() TO zarya_head;
GRANT ALL ON FUNCTION public.bed_status_counts() TO zarya_reception;


--
-- Name: FUNCTION book_appointment(p_appointment_id integer, p_patient_id integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.book_appointment(p_appointment_id integer, p_patient_id integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.book_appointment(p_appointment_id integer, p_patient_id integer) TO zarya_reception;
GRANT ALL ON FUNCTION public.book_appointment(p_appointment_id integer, p_patient_id integer) TO zarya_patient;


--
-- Name: FUNCTION create_user(p_login text, p_password text, p_role text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.create_user(p_login text, p_password text, p_role text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.create_user(p_login text, p_password text, p_role text) TO zarya_admin_db;


--
-- Name: FUNCTION discharge_patient(p_hospitalization_id integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.discharge_patient(p_hospitalization_id integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.discharge_patient(p_hospitalization_id integer) TO zarya_reception;


--
-- Name: FUNCTION list_open_slots(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.list_open_slots() FROM PUBLIC;
GRANT ALL ON FUNCTION public.list_open_slots() TO zarya_reception;
GRANT ALL ON FUNCTION public.list_open_slots() TO zarya_patient;
GRANT ALL ON FUNCTION public.list_open_slots() TO zarya_doctor;


--
-- Name: FUNCTION my_stays(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.my_stays() FROM PUBLIC;
GRANT ALL ON FUNCTION public.my_stays() TO zarya_patient;


--
-- Name: FUNCTION register_backup(p_file_name text, p_note text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.register_backup(p_file_name text, p_note text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.register_backup(p_file_name text, p_note text) TO zarya_admin_db;


--
-- Name: FUNCTION register_birth(p_hospitalization_id integer, p_started_at timestamp with time zone, p_finished_at timestamp with time zone, p_sex text, p_weight_g integer, p_height_cm numeric, p_born_at timestamp with time zone); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.register_birth(p_hospitalization_id integer, p_started_at timestamp with time zone, p_finished_at timestamp with time zone, p_sex text, p_weight_g integer, p_height_cm numeric, p_born_at timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION public.register_birth(p_hospitalization_id integer, p_started_at timestamp with time zone, p_finished_at timestamp with time zone, p_sex text, p_weight_g integer, p_height_cm numeric, p_born_at timestamp with time zone) TO zarya_doctor;


--
-- Name: FUNCTION release_bed(p_bed_id integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.release_bed(p_bed_id integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.release_bed(p_bed_id integer) TO zarya_reception;


--
-- Name: FUNCTION summary_period(p_from date, p_to date); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.summary_period(p_from date, p_to date) FROM PUBLIC;
GRANT ALL ON FUNCTION public.summary_period(p_from date, p_to date) TO zarya_head;


--
-- Name: FUNCTION transfer_patient(p_hospitalization_id integer, p_new_bed_id integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.transfer_patient(p_hospitalization_id integer, p_new_bed_id integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.transfer_patient(p_hospitalization_id integer, p_new_bed_id integer) TO zarya_doctor;


--
-- Name: TABLE appointments; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,INSERT,UPDATE ON TABLE public.appointments TO zarya_doctor;
GRANT SELECT,UPDATE ON TABLE public.appointments TO zarya_patient;
GRANT SELECT,INSERT,UPDATE ON TABLE public.appointments TO zarya_reception;


--
-- Name: SEQUENCE appointments_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,USAGE ON SEQUENCE public.appointments_id_seq TO zarya_reception;


--
-- Name: TABLE audit_log; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT ON TABLE public.audit_log TO zarya_admin_db;


--
-- Name: TABLE backup_records; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,INSERT ON TABLE public.backup_records TO zarya_admin_db;


--
-- Name: SEQUENCE backup_records_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,USAGE ON SEQUENCE public.backup_records_id_seq TO zarya_admin_db;


--
-- Name: TABLE beds; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,UPDATE ON TABLE public.beds TO zarya_doctor;
GRANT SELECT,INSERT,UPDATE ON TABLE public.beds TO zarya_reception;


--
-- Name: TABLE births; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,INSERT,UPDATE ON TABLE public.births TO zarya_doctor;


--
-- Name: SEQUENCE births_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,USAGE ON SEQUENCE public.births_id_seq TO zarya_doctor;


--
-- Name: TABLE departments; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,UPDATE ON TABLE public.departments TO zarya_doctor;
GRANT SELECT ON TABLE public.departments TO zarya_head;
GRANT SELECT ON TABLE public.departments TO zarya_reception;


--
-- Name: TABLE hospitalizations; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,INSERT,UPDATE ON TABLE public.hospitalizations TO zarya_doctor;
GRANT SELECT,INSERT,UPDATE ON TABLE public.hospitalizations TO zarya_reception;


--
-- Name: SEQUENCE hospitalizations_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,USAGE ON SEQUENCE public.hospitalizations_id_seq TO zarya_reception;


--
-- Name: TABLE newborns; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,INSERT,UPDATE ON TABLE public.newborns TO zarya_doctor;


--
-- Name: SEQUENCE newborns_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,USAGE ON SEQUENCE public.newborns_id_seq TO zarya_doctor;


--
-- Name: TABLE patients; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,INSERT,UPDATE ON TABLE public.patients TO zarya_doctor;
GRANT SELECT ON TABLE public.patients TO zarya_patient;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.patients TO zarya_reception;


--
-- Name: SEQUENCE patients_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,USAGE ON SEQUENCE public.patients_id_seq TO zarya_reception;


--
-- Name: TABLE roles; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT ON TABLE public.roles TO zarya_admin_db;
GRANT SELECT ON TABLE public.roles TO zarya_doctor;
GRANT SELECT ON TABLE public.roles TO zarya_head;
GRANT SELECT ON TABLE public.roles TO zarya_patient;
GRANT SELECT ON TABLE public.roles TO zarya_reception;


--
-- Name: TABLE rooms; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,UPDATE ON TABLE public.rooms TO zarya_doctor;
GRANT SELECT ON TABLE public.rooms TO zarya_reception;


--
-- Name: TABLE shifts; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,UPDATE ON TABLE public.shifts TO zarya_doctor;
GRANT SELECT ON TABLE public.shifts TO zarya_head;
GRANT SELECT ON TABLE public.shifts TO zarya_reception;


--
-- Name: TABLE staff; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,UPDATE ON TABLE public.staff TO zarya_doctor;
GRANT SELECT ON TABLE public.staff TO zarya_head;
GRANT SELECT ON TABLE public.staff TO zarya_reception;


--
-- Name: TABLE staff_departments; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,UPDATE ON TABLE public.staff_departments TO zarya_doctor;
GRANT SELECT ON TABLE public.staff_departments TO zarya_head;
GRANT SELECT ON TABLE public.staff_departments TO zarya_reception;


--
-- Name: TABLE user_settings; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,INSERT,UPDATE ON TABLE public.user_settings TO zarya_admin_db;
GRANT SELECT,INSERT,UPDATE ON TABLE public.user_settings TO zarya_doctor;
GRANT SELECT,INSERT,UPDATE ON TABLE public.user_settings TO zarya_head;
GRANT SELECT,INSERT,UPDATE ON TABLE public.user_settings TO zarya_patient;
GRANT SELECT,INSERT,UPDATE ON TABLE public.user_settings TO zarya_reception;


--
-- Name: TABLE users; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,INSERT,UPDATE ON TABLE public.users TO zarya_admin_db;


--
-- Name: SEQUENCE users_id_seq; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,USAGE ON SEQUENCE public.users_id_seq TO zarya_admin_db;


--
-- Name: TABLE wards; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT,UPDATE ON TABLE public.wards TO zarya_doctor;
GRANT SELECT ON TABLE public.wards TO zarya_reception;


--
-- Name: TABLE v_bed_board; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT ON TABLE public.v_bed_board TO zarya_doctor;
GRANT SELECT ON TABLE public.v_bed_board TO zarya_reception;


--
-- Name: TABLE v_head_summary; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT ON TABLE public.v_head_summary TO zarya_head;


--
-- Name: TABLE v_today_appointments; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT ON TABLE public.v_today_appointments TO zarya_doctor;
GRANT SELECT ON TABLE public.v_today_appointments TO zarya_reception;


--
-- PostgreSQL database dump complete
--

\unrestrict MQm6LuTBkDS0nAfX4I1eflv1VeNQcUFsJExA3mRq8ZM88y073uu9GW5amYWYgla

