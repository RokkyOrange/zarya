# Родильный дом «Заря»

Учебная база курсового проекта. Пять ролей: админ БД, врач, зав. отделения, пациент, ресепшн.

PostgreSQL 16 слушает порт 5433. Пароль суперпользователя `postgres` — `postgres`. Пароль каждой учетной записи приложения — `Zarya-2026`. Сайт: `npm start` в каталоге `web`, адрес http://127.0.0.1:3000.

## Запуск

Docker Desktop должен быть запущен.

```powershell
docker compose up -d
docker cp db zarya-pg:/db
docker exec zarya-pg psql -U postgres -d zarya -v ON_ERROR_STOP=1 -f /db/01_schema.sql
docker exec zarya-pg psql -U postgres -d zarya -v ON_ERROR_STOP=1 -f /db/02_seed.sql
docker exec zarya-pg psql -U postgres -d zarya -v ON_ERROR_STOP=1 -f /db/03_demo.sql
docker exec zarya-pg psql -U postgres -d zarya -v ON_ERROR_STOP=1 -f /db/04_api.sql
docker exec zarya-pg psql -U postgres -d zarya -v ON_ERROR_STOP=1 -f /db/05_crud.sql
docker exec zarya-pg psql -U postgres -d zarya -v ON_ERROR_STOP=1 -f /db/06_reports.sql
```

Скрипты рассчитаны на пустую базу. Если контейнер уже заполнен, перед повтором выполните `docker compose down` и снова `docker compose up -d`.

Скрипт `03_demo.sql` записывает пациента на прием, кладет на койку, переводит, фиксирует роды и выписывает. В конце админ БД не должен прочитать таблицу `patients`.

## Вход в СУБД по ролям

| Роль PostgreSQL | Пароль | Что можно |
| --- | --- | --- |
| zarya_admin_db | Zarya-admin-2026 | пользователи, журнал аудита, учет копий |
| zarya_doctor | Zarya-doctor-2026 | карты своих пациентов, перевод, роды |
| zarya_head | Zarya-head-2026 | сводка `v_head_summary`, смены |
| zarya_patient | Zarya-patient-2026 | свои записи |
| zarya_reception | Zarya-reception-2026 | запись, госпитализация, выписка, койки |

Перед вызовом функции нужно указать пользователя приложения:

```sql
SELECT set_config('app.user_id', id::text, false) FROM users WHERE login = 'belova';
SET ROLE zarya_reception;
```

Учетные записи приложения: `admin`, `smirnova`, `kuznetsova`, `orlova`, `belova`, `morozova`, `sokolova_p`, `lebedeva`.

## Сайт

```powershell
cd web
npm install
npm start
```

Адрес: http://127.0.0.1:3000. Рядом поднимается сервис резервных копий на порту 3001. Пароль всех учебных входов — `Zarya-2026`.

| Логин | Роль | Экран |
| --- | --- | --- |
| belova | ресепшн | койки, запись, пациенты, импорт и экспорт CSV |
| smirnova | врач | пребывания, приемы, перевод, роды |
| orlova | зав. отделения | сводка со столбцами и экспорт CSV, смены |
| morozova | пациент | свои записи и статус пребывания |
| admin | админ БД | пользователи, журнал, резервная копия |

Проверка ролей: `npm test` в каталоге `web`. Описание интерфейса — `openapi.yaml`.
