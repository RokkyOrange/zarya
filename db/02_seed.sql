-- Учебные данные. Пароль каждой учетной записи приложения: Zarya-2026
-- Пароли ролей PostgreSQL заданы в 01_schema.sql и нужны только для входа в СУБД.

INSERT INTO roles (code, title) VALUES
    ('admin_db', 'Админ БД'),
    ('doctor', 'Врач'),
    ('head', 'Зав. отделения'),
    ('patient', 'Пациент'),
    ('reception', 'Ресепшн');

INSERT INTO departments (name) VALUES
    ('Женская консультация'),
    ('Приемное отделение'),
    ('Отделение патологии беременности'),
    ('Родильное отделение'),
    ('Послеродовое отделение'),
    ('Отделение новорожденных');

INSERT INTO users (role_id, login, password_hash)
SELECT r.id, v.login, crypt('Zarya-2026', gen_salt('bf'))
FROM (VALUES
    ('admin', 'admin_db'),
    ('smirnova', 'doctor'),
    ('kuznetsova', 'doctor'),
    ('orlova', 'head'),
    ('belova', 'reception'),
    ('morozova', 'patient'),
    ('sokolova_p', 'patient'),
    ('lebedeva', 'patient')
) AS v(login, role_code)
JOIN roles r ON r.code = v.role_code;

INSERT INTO staff (user_id, full_name, phone_ext)
SELECT u.id, v.full_name, v.phone_ext
FROM (VALUES
    ('smirnova', 'Смирнова Анна Игоревна', '101'),
    ('kuznetsova', 'Кузнецова Елена Павловна', '102'),
    ('orlova', 'Орлова Наталья Викторовна', '201'),
    ('belova', 'Белова Ольга Дмитриевна', '301')
) AS v(login, full_name, phone_ext)
JOIN users u ON u.login = v.login;

INSERT INTO staff_departments (staff_id, department_id)
SELECT s.id, d.id
FROM (VALUES
    ('smirnova', 'Женская консультация'),
    ('smirnova', 'Родильное отделение'),
    ('kuznetsova', 'Отделение патологии беременности'),
    ('kuznetsova', 'Послеродовое отделение'),
    ('orlova', 'Родильное отделение'),
    ('belova', 'Приемное отделение'),
    ('belova', 'Женская консультация')
) AS v(login, department_name)
JOIN users u ON u.login = v.login
JOIN staff s ON s.user_id = u.id
JOIN departments d ON d.name = v.department_name;

INSERT INTO patients (user_id, full_name, birth_date, phone, oms_policy, registered_on, gestational_weeks, blood_group, allergy_note)
SELECT u.id, v.full_name, v.birth_date::date, v.phone, v.oms, v.registered_on::date, v.weeks, v.blood, v.allergy
FROM (VALUES
    ('morozova', 'Морозова Ирина Сергеевна', '1996-04-12', '+7-900-100-00-01', '7700000000000001', '2026-06-02', 32, 'A(II) Rh+', NULL),
    ('sokolova_p', 'Васильева Дарья Олеговна', '1998-11-03', '+7-900-100-00-02', '7700000000000002', '2026-07-15', 28, 'O(I) Rh+', 'пенициллин'),
    ('lebedeva', 'Лебедева Мария Андреевна', '1994-01-20', '+7-900-100-00-03', '7700000000000003', '2026-05-20', 36, 'B(III) Rh-', NULL)
) AS v(login, full_name, birth_date, phone, oms, registered_on, weeks, blood, allergy)
JOIN users u ON u.login = v.login;

INSERT INTO wards (department_id, number)
SELECT d.id, v.number
FROM (VALUES
    ('Отделение патологии беременности', '201'),
    ('Отделение патологии беременности', '202'),
    ('Родильное отделение', '301'),
    ('Послеродовое отделение', '401'),
    ('Отделение новорожденных', '501')
) AS v(department_name, number)
JOIN departments d ON d.name = v.department_name;

INSERT INTO beds (ward_id, number, status)
SELECT w.id, v.bed_number, 'free'
FROM (VALUES
    ('Отделение патологии беременности', '201', '1'),
    ('Отделение патологии беременности', '201', '2'),
    ('Отделение патологии беременности', '202', '1'),
    ('Родильное отделение', '301', '1'),
    ('Родильное отделение', '301', '2'),
    ('Послеродовое отделение', '401', '1'),
    ('Послеродовое отделение', '401', '2'),
    ('Отделение новорожденных', '501', '1')
) AS v(department_name, ward_number, bed_number)
JOIN departments d ON d.name = v.department_name
JOIN wards w ON w.department_id = d.id AND w.number = v.ward_number;

INSERT INTO rooms (department_id, number)
SELECT d.id, v.number
FROM (VALUES
    ('Женская консультация', '12'),
    ('Женская консультация', '14')
) AS v(department_name, number)
JOIN departments d ON d.name = v.department_name;

INSERT INTO shifts (staff_id, department_id, starts_at, ends_at)
SELECT s.id, d.id,
       date_trunc('day', now()) + v.start_at::time,
       date_trunc('day', now()) + v.end_at::time
FROM (VALUES
    ('smirnova', 'Женская консультация', '08:00', '14:00'),
    ('smirnova', 'Родильное отделение', '14:00', '20:00'),
    ('kuznetsova', 'Отделение патологии беременности', '08:00', '20:00'),
    ('belova', 'Женская консультация', '08:00', '20:00')
) AS v(login, department_name, start_at, end_at)
JOIN users u ON u.login = v.login
JOIN staff s ON s.user_id = u.id
JOIN departments d ON d.name = v.department_name;

INSERT INTO appointments (doctor_id, room_id, starts_at, duration_min, status)
SELECT s.id, rm.id,
       date_trunc('day', now()) + v.start_at::time,
       20,
       'free'
FROM (VALUES
    ('smirnova', '12', '09:00'),
    ('smirnova', '12', '09:20'),
    ('smirnova', '12', '09:40')
) AS v(login, room_number, start_at)
JOIN users u ON u.login = v.login
JOIN staff s ON s.user_id = u.id
JOIN departments d ON d.name = 'Женская консультация'
JOIN rooms rm ON rm.department_id = d.id AND rm.number = v.room_number;
