import express from "express";
import pg from "pg";
import { execFile } from "node:child_process";
import { mkdir, writeFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import crypto from "node:crypto";

const execFileAsync = promisify(execFile);
const __dirname = path.dirname(fileURLToPath(import.meta.url));
const pool = new pg.Pool({
  connectionString: process.env.DATABASE_URL || "postgres://postgres:postgres@127.0.0.1:5433/zarya",
});

const PG_ROLE = {
  admin_db: "zarya_admin_db",
  doctor: "zarya_doctor",
  head: "zarya_head",
  patient: "zarya_patient",
  reception: "zarya_reception",
};

const sessions = new Map();

function createApp() {
  const app = express();
  app.use(express.json({ limit: "8mb" }));
  app.use(express.static(path.join(__dirname, "public")));

  app.get("/api/health", async (_req, res) => {
    const row = await pool.query("SELECT 1 AS ok");
    res.json({ ok: row.rows[0].ok === 1 });
  });

  app.post("/api/login", async (req, res, next) => {
    try {
      const login = String(req.body.login || "").trim();
      const password = String(req.body.password || "");
      const found = await pool.query(
        `SELECT u.id, u.login, r.code AS role, r.title,
                COALESCE(s.full_name, p.full_name, u.login) AS display_name,
                p.id AS patient_id
         FROM users u
         JOIN roles r ON r.id = u.role_id
         LEFT JOIN staff s ON s.user_id = u.id
         LEFT JOIN patients p ON p.user_id = u.id
         WHERE u.login = $1
           AND u.is_active
           AND u.password_hash = crypt($2, u.password_hash)`,
        [login, password]
      );
      if (!found.rowCount) {
        res.status(401).json({ error: "Неверный логин или пароль" });
        return;
      }
      const user = found.rows[0];
      const token = crypto.randomBytes(24).toString("hex");
      sessions.set(token, {
        userId: user.id,
        role: user.role,
        login: user.login,
        title: user.title,
        name: user.display_name,
        patientId: user.patient_id,
      });
      res.setHeader("Set-Cookie", `zarya_sid=${token}; HttpOnly; Path=/; SameSite=Lax`);
      res.json(publicUser(sessions.get(token)));
    } catch (err) {
      next(err);
    }
  });

  app.post("/api/logout", (req, res) => {
    const token = readCookie(req, "zarya_sid");
    if (token) sessions.delete(token);
    res.setHeader("Set-Cookie", "zarya_sid=; HttpOnly; Path=/; Max-Age=0");
    res.json({ ok: true });
  });

  app.get("/api/me", auth, (req, res) => {
    res.json(publicUser(req.sessionUser));
  });

  app.get("/api/settings", auth, async (req, res, next) => {
    try {
      const rows = await withUser(req.sessionUser, (db) =>
        db.query(
          `SELECT theme, date_format, page_size, saved_filter, lang
           FROM user_settings WHERE user_id = app_user_id()`
        )
      );
      res.json(rows.rows[0] || { theme: "light", date_format: "DD.MM.YYYY", page_size: 20, saved_filter: "", lang: "ru" });
    } catch (err) {
      next(err);
    }
  });

  app.put("/api/settings", auth, async (req, res, next) => {
    try {
      const theme = req.body.theme === "dark" ? "dark" : "light";
      const dateFormat = req.body.date_format === "YYYY-MM-DD" ? "YYYY-MM-DD" : "DD.MM.YYYY";
      const pageSize = [10, 20, 50].includes(Number(req.body.page_size)) ? Number(req.body.page_size) : 20;
      const savedFilter = String(req.body.saved_filter || "").slice(0, 80);
      const lang = req.body.lang === "en" ? "en" : "ru";
      await withUser(req.sessionUser, (db) =>
        db.query(
          `INSERT INTO user_settings (user_id, theme, date_format, page_size, saved_filter, lang)
           VALUES (app_user_id(), $1, $2, $3, $4, $5)
           ON CONFLICT (user_id) DO UPDATE
           SET theme = EXCLUDED.theme,
               date_format = EXCLUDED.date_format,
               page_size = EXCLUDED.page_size,
               saved_filter = EXCLUDED.saved_filter,
               lang = EXCLUDED.lang`,
          [theme, dateFormat, pageSize, savedFilter, lang]
        )
      );
      res.json({ theme, date_format: dateFormat, page_size: pageSize, saved_filter: savedFilter, lang });
    } catch (err) {
      next(err);
    }
  });

  app.get("/api/patients", auth, allow("reception", "doctor"), async (req, res, next) => {
    try {
      const order = req.query.sort === "date" ? "birth_date, full_name" : "full_name";
      const rows = await withUser(req.sessionUser, (db) =>
        db.query(
          `SELECT id, full_name, birth_date,
                  CASE WHEN current_user = 'zarya_doctor'
                       THEN CASE WHEN phone IS NULL THEN NULL ELSE left(phone, 4) || '…' END
                       ELSE phone END AS phone,
                  CASE WHEN current_user = 'zarya_doctor'
                       THEN left(oms_policy, 4) || '********' || right(oms_policy, 2)
                       ELSE oms_policy END AS oms_policy,
                  gestational_weeks, blood_group, allergy_note
           FROM patients ORDER BY ${order}`
        )
      );
      res.json(rows.rows);
    } catch (err) {
      next(err);
    }
  });

  app.get("/api/patients.csv", auth, allow("reception"), async (req, res, next) => {
    try {
      const rows = await withUser(req.sessionUser, (db) =>
        db.query(
          `SELECT full_name, birth_date, phone, oms_policy, registered_on, gestational_weeks, blood_group
           FROM patients ORDER BY full_name`
        )
      );
      res.setHeader("Content-Type", "text/csv; charset=utf-8");
      res.send(toCsv(rows.rows));
    } catch (err) {
      next(err);
    }
  });

  app.post("/api/patients/import", auth, allow("reception"), async (req, res, next) => {
    try {
      const parsed = parsePatientCsv(String(req.body.csv || ""));
      if (parsed.errors.length) {
        res.status(400).json({ error: "Файл не загружен", errors: parsed.errors });
        return;
      }
      const inserted = await withUser(req.sessionUser, async (db) => {
        let count = 0;
        for (const row of parsed.rows) {
          await db.query(
            `INSERT INTO patients (full_name, birth_date, phone, oms_policy, registered_on, gestational_weeks, blood_group, allergy_note)
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8)`,
            [row.full_name, row.birth_date, row.phone, row.oms_policy, row.registered_on, row.gestational_weeks, row.blood_group, row.allergy_note]
          );
          count += 1;
        }
        return count;
      });
      res.json({ inserted });
    } catch (err) {
      next(err);
    }
  });

  app.patch("/api/patients/:id", auth, allow("reception"), async (req, res, next) => {
    try {
      const weeks = Number(req.body.gestationalWeeks);
      if (!Number.isInteger(weeks) || weeks < 1 || weeks > 45) {
        res.status(400).json({ error: "Срок беременности должен быть от 1 до 45" });
        return;
      }
      const rows = await withUser(req.sessionUser, (db) =>
        db.query(
          `UPDATE patients
           SET phone = $2, gestational_weeks = $3, allergy_note = $4, blood_group = $5
           WHERE id = $1
           RETURNING id`,
          [Number(req.params.id), cleanText(req.body.phone), weeks, cleanText(req.body.allergyNote), cleanText(req.body.bloodGroup)]
        )
      );
      if (!rows.rowCount) {
        res.status(404).json({ error: "Карта не найдена" });
        return;
      }
      res.json({ ok: true });
    } catch (err) {
      next(err);
    }
  });

  app.delete("/api/patients/:id", auth, allow("reception"), async (req, res, next) => {
    try {
      const rows = await withUser(req.sessionUser, (db) =>
        db.query("DELETE FROM patients WHERE id = $1 RETURNING id", [Number(req.params.id)])
      );
      if (!rows.rowCount) {
        res.status(404).json({ error: "Карта не найдена" });
        return;
      }
      res.json({ ok: true });
    } catch (err) {
      if (err.code === "23503") {
        res.status(409).json({ error: "Карту нельзя удалить: есть запись или госпитализация" });
        return;
      }
      next(err);
    }
  });

  app.get("/api/slots", auth, allow("reception", "doctor", "patient"), async (req, res, next) => {
    try {
      const rows = await withUser(req.sessionUser, (db) => db.query("SELECT * FROM list_open_slots()"));
      res.json(rows.rows);
    } catch (err) {
      next(err);
    }
  });

  app.post("/api/appointments/book", auth, allow("reception", "patient"), async (req, res, next) => {
    try {
      const patientId = req.sessionUser.role === "patient" ? req.sessionUser.patientId : Number(req.body.patientId);
      await withUser(req.sessionUser, (db) =>
        db.query("SELECT book_appointment($1, $2)", [Number(req.body.appointmentId), patientId])
      );
      res.json({ ok: true });
    } catch (err) {
      next(err);
    }
  });

  app.post("/api/appointments/cancel", auth, allow("reception", "patient"), async (req, res, next) => {
    try {
      const rows = await withUser(req.sessionUser, (db) =>
        db.query(
          "UPDATE appointments SET status = 'cancelled' WHERE id = $1 AND status = 'booked' RETURNING id",
          [Number(req.body.appointmentId)]
        )
      );
      if (!rows.rowCount) {
        res.status(404).json({ error: "Занятая запись не найдена" });
        return;
      }
      res.json({ ok: true });
    } catch (err) {
      next(err);
    }
  });

  app.get("/api/beds", auth, allow("reception", "doctor"), async (req, res, next) => {
    try {
      const rows = await withUser(req.sessionUser, (db) => db.query("SELECT * FROM v_bed_board ORDER BY department_name, ward_number, bed_number"));
      res.json(rows.rows);
    } catch (err) {
      next(err);
    }
  });

  app.get("/api/stays", auth, allow("reception", "doctor", "patient"), async (req, res, next) => {
    try {
      if (req.sessionUser.role === "patient") {
        const rows = await withUser(req.sessionUser, (db) => db.query("SELECT * FROM my_stays()"));
        res.json(rows.rows);
        return;
      }
      const rows = await withUser(req.sessionUser, (db) =>
        db.query(
          `SELECT h.id, h.status, h.admitted_at, h.discharged_at,
                  p.full_name AS patient_name, p.id AS patient_id,
                  d.name AS department_name, w.number AS ward_number, b.number AS bed_number
           FROM hospitalizations h
           JOIN patients p ON p.id = h.patient_id
           JOIN departments d ON d.id = h.department_id
           JOIN beds b ON b.id = h.bed_id
           JOIN wards w ON w.id = b.ward_id
           WHERE h.status = 'active'
           ORDER BY h.admitted_at DESC`
        )
      );
      res.json(rows.rows);
    } catch (err) {
      next(err);
    }
  });

  app.post("/api/stays/admit", auth, allow("reception"), async (req, res, next) => {
    try {
      const rows = await withUser(req.sessionUser, (db) =>
        db.query("SELECT admit_patient($1, $2) AS id", [Number(req.body.patientId), Number(req.body.bedId)])
      );
      res.json({ id: rows.rows[0].id });
    } catch (err) {
      next(err);
    }
  });

  app.post("/api/stays/transfer", auth, allow("doctor"), async (req, res, next) => {
    try {
      await withUser(req.sessionUser, (db) =>
        db.query("SELECT transfer_patient($1, $2)", [Number(req.body.hospitalizationId), Number(req.body.bedId)])
      );
      res.json({ ok: true });
    } catch (err) {
      next(err);
    }
  });

  app.post("/api/stays/discharge", auth, allow("reception"), async (req, res, next) => {
    try {
      await withUser(req.sessionUser, (db) => db.query("SELECT discharge_patient($1)", [Number(req.body.hospitalizationId)]));
      res.json({ ok: true });
    } catch (err) {
      next(err);
    }
  });

  app.post("/api/beds/release", auth, allow("reception"), async (req, res, next) => {
    try {
      await withUser(req.sessionUser, (db) => db.query("SELECT release_bed($1)", [Number(req.body.bedId)]));
      res.json({ ok: true });
    } catch (err) {
      next(err);
    }
  });

  app.post("/api/births", auth, allow("doctor"), async (req, res, next) => {
    try {
      const rows = await withUser(req.sessionUser, (db) =>
        db.query(
          "SELECT register_birth($1, $2, $3, $4, $5, $6, $7) AS id",
          [
            Number(req.body.hospitalizationId),
            req.body.startedAt,
            req.body.finishedAt,
            req.body.sex,
            Number(req.body.weightG),
            Number(req.body.heightCm),
            req.body.bornAt,
          ]
        )
      );
      res.json({ id: rows.rows[0].id });
    } catch (err) {
      next(err);
    }
  });

  app.get("/api/summary", auth, allow("head"), async (req, res, next) => {
    try {
      const from = req.query.from || "2000-01-01";
      const to = req.query.to || "2100-01-01";
      const rows = await withUser(req.sessionUser, (db) => db.query("SELECT * FROM summary_period($1::date, $2::date)", [from, to]));
      res.json(rows.rows);
    } catch (err) {
      next(err);
    }
  });

  app.get("/api/summary.csv", auth, allow("head"), async (req, res, next) => {
    try {
      const from = req.query.from || "2000-01-01";
      const to = req.query.to || "2100-01-01";
      const rows = await withUser(req.sessionUser, (db) => db.query("SELECT * FROM summary_period($1::date, $2::date)", [from, to]));
      res.setHeader("Content-Type", "text/csv; charset=utf-8");
      res.send(toCsv(rows.rows));
    } catch (err) {
      next(err);
    }
  });

  app.get("/api/shifts", auth, allow("head"), async (req, res, next) => {
    try {
      const rows = await withUser(req.sessionUser, (db) =>
        db.query(
          `SELECT s.full_name, d.name AS department_name, sh.starts_at, sh.ends_at
           FROM shifts sh
           JOIN staff s ON s.id = sh.staff_id
           JOIN departments d ON d.id = sh.department_id
           ORDER BY sh.starts_at, d.name`
        )
      );
      res.json(rows.rows);
    } catch (err) {
      next(err);
    }
  });

  app.get("/api/users", auth, allow("admin_db"), async (req, res, next) => {
    try {
      const rows = await withUser(req.sessionUser, (db) =>
        db.query(
          `SELECT u.id, u.login, u.is_active, r.code AS role, r.title, u.created_at
           FROM users u JOIN roles r ON r.id = u.role_id
           ORDER BY u.id`
        )
      );
      res.json(rows.rows);
    } catch (err) {
      next(err);
    }
  });

  app.post("/api/users", auth, allow("admin_db"), async (req, res, next) => {
    try {
      const rows = await withUser(req.sessionUser, (db) =>
        db.query("SELECT create_user($1, $2, $3) AS id", [
          String(req.body.login || "").trim(),
          String(req.body.password || ""),
          String(req.body.role || ""),
        ])
      );
      res.json({ id: rows.rows[0].id });
    } catch (err) {
      next(err);
    }
  });

  app.get("/api/beds/status", auth, allow("head", "reception"), async (req, res, next) => {
    try {
      const rows = await withUser(req.sessionUser, (db) => db.query("SELECT * FROM bed_status_counts()"));
      res.json(rows.rows);
    } catch (err) {
      next(err);
    }
  });

  app.get("/api/audit", auth, allow("admin_db"), async (req, res, next) => {
    try {
      const rows = await withUser(req.sessionUser, (db) =>
        db.query(
          `SELECT a.id, a.happened_at, a.entity, a.entity_id, a.action, a.client_ip, u.login
           FROM audit_log a
           LEFT JOIN users u ON u.id = a.user_id
           ORDER BY a.id DESC
           LIMIT 40`
        )
      );
      res.json(rows.rows);
    } catch (err) {
      next(err);
    }
  });

  app.get("/api/audit.csv", auth, allow("admin_db"), async (req, res, next) => {
    try {
      const rows = await withUser(req.sessionUser, (db) =>
        db.query(
          `SELECT a.happened_at, u.login, a.entity, a.entity_id, a.action, a.client_ip, a.user_agent
           FROM audit_log a
           LEFT JOIN users u ON u.id = a.user_id
           ORDER BY a.id DESC
           LIMIT 500`
        )
      );
      res.setHeader("Content-Type", "text/csv; charset=utf-8");
      res.send(toCsv(rows.rows));
    } catch (err) {
      next(err);
    }
  });

  app.post("/api/backup", auth, allow("admin_db"), async (req, res, next) => {
    try {
      const stamp = new Date().toISOString().replace(/[:.]/g, "-");
      const fileName = `zarya-${stamp}.sql`;
      const dir = path.join(__dirname, "..", "backups");
      await mkdir(dir, { recursive: true });
      let note = "учет копии без файла";
      try {
        const stdout = await readDump();
        await writeFile(path.join(dir, fileName), stdout);
        note = process.env.BACKUP_URL ? "дамп через сервис копий" : "дамп pg_dump";
      } catch {
        note = "docker pg_dump недоступен, записан только учет";
      }
      const rows = await withUser(req.sessionUser, (db) => db.query("SELECT register_backup($1, $2) AS id", [fileName, note]));
      res.json({ id: rows.rows[0].id, fileName, note });
    } catch (err) {
      next(err);
    }
  });

  app.use((err, _req, res, _next) => {
    const message = err.message || "Ошибка";
    const denied = /Недостаточно прав|permission denied|row-level security/i.test(message);
    res.status(denied ? 403 : 400).json({ error: message });
  });

  return app;
}

function publicUser(user) {
  return {
    login: user.login,
    role: user.role,
    title: user.title,
    name: user.name,
    patientId: user.patientId,
  };
}

function readCookie(req, name) {
  const raw = req.headers.cookie || "";
  const part = raw.split(";").map((item) => item.trim()).find((item) => item.startsWith(`${name}=`));
  return part ? part.slice(name.length + 1) : "";
}

function auth(req, res, next) {
  const token = readCookie(req, "zarya_sid");
  const user = token && sessions.get(token);
  if (!user) {
    res.status(401).json({ error: "Нужен вход" });
    return;
  }
  user.ip = req.socket?.remoteAddress || "";
  user.ua = String(req.get("user-agent") || "").slice(0, 200);
  req.sessionUser = user;
  next();
}

function allow(...roles) {
  return (req, res, next) => {
    if (!roles.includes(req.sessionUser.role)) {
      res.status(403).json({ error: "Недостаточно прав" });
      return;
    }
    next();
  };
}

async function withUser(user, fn) {
  const pgRole = PG_ROLE[user.role];
  const client = await pool.connect();
  try {
    await client.query("BEGIN");
    await client.query(
      "SELECT set_config('app.user_id', $1, true), set_config('app.client_ip', $2, true), set_config('app.user_agent', $3, true)",
      [String(user.userId), user.ip || "", user.ua || ""]
    );
    await client.query(`SET LOCAL ROLE ${pgRole}`);
    const result = await fn(client);
    await client.query("COMMIT");
    return result;
  } catch (err) {
    try {
      await client.query("ROLLBACK");
    } catch {
      /* соединение уже сброшено */
    }
    throw err;
  } finally {
    client.release();
  }
}

function toCsv(rows) {
  if (!rows.length) return "";
  const keys = Object.keys(rows[0]);
  const lines = [keys.join(",")];
  for (const row of rows) {
    lines.push(keys.map((key) => csvCell(row[key])).join(","));
  }
  return `\uFEFF${lines.join("\n")}`;
}

function cleanText(value) {
  const text = String(value ?? "").trim();
  return text || null;
}

async function readDump() {
  if (process.env.BACKUP_URL) {
    const response = await fetch(`${process.env.BACKUP_URL}/dump`, {
      method: "POST",
      headers: { "x-backup-token": process.env.BACKUP_TOKEN || "zarya-backup" },
    });
    if (!response.ok) throw new Error("сервис копий недоступен");
    return Buffer.from(await response.arrayBuffer());
  }
  const { stdout } = await execFileAsync("docker", ["exec", "zarya-pg", "pg_dump", "-U", "postgres", "zarya"], {
    maxBuffer: 32 * 1024 * 1024,
  });
  return stdout;
}

function csvCell(value) {
  if (value == null) return "";
  const text = value instanceof Date ? value.toISOString() : String(value);
  return `"${text.replaceAll('"', '""')}"`;
}

function parsePatientCsv(text) {
  const lines = text.replace(/^\uFEFF/, "").split(/\r?\n/).map((line) => line.trim()).filter(Boolean);
  const errors = [];
  const rows = [];
  if (lines.length < 2) {
    errors.push({ line: 1, message: "Нужна строка заголовка и хотя бы одна запись" });
    return { rows, errors };
  }
  const header = lines[0].split(",").map((item) => item.trim());
  const expected = ["full_name", "birth_date", "phone", "oms_policy", "registered_on", "gestational_weeks", "blood_group", "allergy_note"];
  if (expected.some((name, index) => header[index] !== name)) {
    errors.push({ line: 1, message: `Заголовок должен быть: ${expected.join(",")}` });
    return { rows, errors };
  }
  lines.slice(1).forEach((line, index) => {
    const cells = line.split(",");
    const row = {
      full_name: cells[0]?.trim(),
      birth_date: cells[1]?.trim(),
      phone: cells[2]?.trim() || null,
      oms_policy: cells[3]?.trim(),
      registered_on: cells[4]?.trim(),
      gestational_weeks: Number(cells[5]),
      blood_group: cells[6]?.trim() || null,
      allergy_note: cells[7]?.trim() || null,
    };
    const lineNo = index + 2;
    if (!row.full_name || !/^\d{4}-\d{2}-\d{2}$/.test(row.birth_date || "") || !row.oms_policy) {
      errors.push({ line: lineNo, message: "Проверьте ФИО, дату рождения ГГГГ-ММ-ДД и полис" });
      return;
    }
    if (!Number.isInteger(row.gestational_weeks) || row.gestational_weeks < 1 || row.gestational_weeks > 45) {
      errors.push({ line: lineNo, message: "Срок беременности должен быть от 1 до 45" });
      return;
    }
    rows.push(row);
  });
  return { rows, errors };
}

const app = createApp();
const isDirectRun = process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);

if (isDirectRun) {
  const { spawn } = await import("node:child_process");
  const backupPort = Number(process.env.BACKUP_PORT || 3001);
  process.env.BACKUP_URL = process.env.BACKUP_URL || `http://127.0.0.1:${backupPort}`;
  const backup = spawn(process.execPath, ["backup-service.js"], {
    cwd: __dirname,
    stdio: "inherit",
    env: { ...process.env, BACKUP_PORT: String(backupPort) },
  });
  backup.on("exit", (code) => {
    if (code) console.error(`Сервис копий остановился с кодом ${code}`);
  });
  const port = Number(process.env.PORT || 3000);
  app.listen(port, () => {
    console.log(`Заря: http://127.0.0.1:${port}`);
  });
}

export { createApp, pool };
