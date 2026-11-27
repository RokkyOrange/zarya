import test from "node:test";
import assert from "node:assert/strict";
import { createApp } from "../server.js";

const port = 3099;
const base = `http://127.0.0.1:${port}`;

async function login(loginName) {
  const response = await fetch(`${base}/api/login`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ login: loginName, password: "Zarya-2026" }),
  });
  const cookie = response.headers.get("set-cookie").split(";")[0];
  const body = await response.json();
  return { cookie, status: response.status, body };
}

async function call(cookie, url, options = {}) {
  const response = await fetch(`${base}${url}`, {
    ...options,
    headers: { "Content-Type": "application/json", Cookie: cookie, ...(options.headers || {}) },
  });
  const text = await response.text();
  let body = text;
  try { body = JSON.parse(text); } catch { /* csv */ }
  return { status: response.status, body };
}

test("сайт и роли", async (t) => {
  const server = createApp().listen(port);
  t.after(() => new Promise((resolve) => server.close(resolve)));

  const bad = await fetch(`${base}/api/login`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ login: "belova", password: "нет" }),
  });
  assert.equal(bad.status, 401);

  const reception = await login("belova");
  assert.equal(reception.body.role, "reception");
  const patients = await call(reception.cookie, "/api/patients");
  assert.equal(patients.status, 200);
  assert.ok(patients.body.some((item) => item.full_name.includes("Морозова")));

  const admin = await login("admin");
  const denied = await call(admin.cookie, "/api/patients");
  assert.equal(denied.status, 403);
  const backup = await call(admin.cookie, "/api/backup", { method: "POST", body: "{}" });
  assert.equal(backup.status, 200);
  assert.ok(backup.body.fileName.endsWith(".sql"));

  const head = await login("orlova");
  const summary = await call(head.cookie, "/api/summary?from=2026-01-01&to=2026-12-31");
  assert.equal(summary.status, 200);
  assert.ok(summary.body.some((row) => row.department_name === "Родильное отделение"));
  const csv = await call(head.cookie, "/api/summary.csv?from=2026-01-01&to=2026-12-31");
  assert.equal(csv.status, 200);
  assert.match(String(csv.body), /Родильное отделение/);

  const patient = await login("morozova");
  const foreign = await call(patient.cookie, "/api/patients");
  assert.equal(foreign.status, 403);
  const slots = await call(patient.cookie, "/api/slots");
  assert.equal(slots.status, 200);
  assert.ok(slots.body.every((slot) => slot.status === "free" || slot.patient_id === patient.body.patientId));

  const doctor = await login("smirnova");
  const cannotAdmit = await call(doctor.cookie, "/api/stays/admit", {
    method: "POST",
    body: JSON.stringify({ patientId: 1, bedId: 1 }),
  });
  assert.equal(cannotAdmit.status, 403);

  const stamp = String(Date.now()).slice(-10);
  const imported = await call(reception.cookie, "/api/patients/import", {
    method: "POST",
    body: JSON.stringify({
      csv: `full_name,birth_date,phone,oms_policy,registered_on,gestational_weeks,blood_group,allergy_note\nТестова Реда Удаловна,2000-01-02,+70000000000,77${stamp},2026-01-01,12,I,нет\n`,
    }),
  });
  assert.equal(imported.status, 200);
  const cards = await call(reception.cookie, "/api/patients?sort=date");
  const card = cards.body.find((item) => item.full_name === "Тестова Реда Удаловна");
  assert.ok(card);
  assert.equal(card.oms_policy.includes("*"), false);
  const patched = await call(reception.cookie, `/api/patients/${card.id}`, {
    method: "PATCH",
    body: JSON.stringify({ phone: "+70000000001", gestationalWeeks: 13, allergyNote: "нет", bloodGroup: "I" }),
  });
  assert.equal(patched.status, 200);
  const doctorEdit = await call(doctor.cookie, `/api/patients/${card.id}`, {
    method: "PATCH",
    body: JSON.stringify({ gestationalWeeks: 14 }),
  });
  assert.equal(doctorEdit.status, 403);
  const masked = await call(doctor.cookie, "/api/patients");
  assert.equal(masked.status, 200);
  assert.ok(masked.body.length > 0);
  assert.match(masked.body[0].oms_policy, /\*/);
  const removed = await call(reception.cookie, `/api/patients/${card.id}`, { method: "DELETE" });
  assert.equal(removed.status, 200);
  const morozova = cards.body.find((item) => item.full_name.includes("Морозова"));
  const kept = await call(reception.cookie, `/api/patients/${morozova.id}`, { method: "DELETE" });
  assert.equal(kept.status, 409);

  const injection = await fetch(`${base}/api/login`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ login: "belova' OR '1'='1", password: "Zarya-2026" }),
  });
  assert.equal(injection.status, 401);

  const slotsNow = await call(reception.cookie, "/api/slots");
  const free = slotsNow.body.find((slot) => slot.status === "free");
  assert.ok(free);
  const booked = await call(reception.cookie, "/api/appointments/book", {
    method: "POST",
    body: JSON.stringify({ patientId: morozova.id, appointmentId: free.id }),
  });
  assert.equal(booked.status, 200);
  const cancelled = await call(reception.cookie, "/api/appointments/cancel", {
    method: "POST",
    body: JSON.stringify({ appointmentId: free.id }),
  });
  assert.equal(cancelled.status, 200);
});
