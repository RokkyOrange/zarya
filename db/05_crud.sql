-- Правка и удаление карты, отмена своей записи пациентом.
-- Скрипт можно выполнить повторно на уже созданной базе.

GRANT DELETE ON patients TO zarya_reception;

DROP POLICY IF EXISTS doctor_patients ON patients;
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

DROP POLICY IF EXISTS patient_cancel ON appointments;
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
