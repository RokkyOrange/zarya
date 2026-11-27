-- Адрес клиента в журнале, язык интерфейса и сводка коек для отчёта.

ALTER TABLE audit_log ADD COLUMN IF NOT EXISTS client_ip text;
ALTER TABLE audit_log ADD COLUMN IF NOT EXISTS user_agent text;

ALTER TABLE user_settings ADD COLUMN IF NOT EXISTS lang text NOT NULL DEFAULT 'ru';
ALTER TABLE user_settings DROP CONSTRAINT IF EXISTS user_settings_lang_check;
ALTER TABLE user_settings ADD CONSTRAINT user_settings_lang_check CHECK (lang IN ('ru', 'en'));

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

CREATE OR REPLACE FUNCTION bed_status_counts()
RETURNS TABLE (status text, total int)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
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

REVOKE ALL ON FUNCTION bed_status_counts() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION bed_status_counts() TO zarya_head, zarya_reception;
