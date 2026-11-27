import express from "express";
import { execFile } from "node:child_process";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);
const token = process.env.BACKUP_TOKEN || "zarya-backup";
const app = express();

app.get("/health", (_req, res) => {
  res.json({ service: "backup" });
});

app.post("/dump", async (req, res) => {
  if (req.get("x-backup-token") !== token) {
    res.status(401).json({ error: "Нет права на копию" });
    return;
  }
  try {
    const { stdout } = await execFileAsync("docker", ["exec", "zarya-pg", "pg_dump", "-U", "postgres", "zarya"], {
      maxBuffer: 32 * 1024 * 1024,
    });
    res.type("application/sql").send(stdout);
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

const port = Number(process.env.BACKUP_PORT || 3001);
app.listen(port, () => {
  console.log(`Сервис копий: http://127.0.0.1:${port}`);
});
