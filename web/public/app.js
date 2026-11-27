const state = {
  user: null,
  settings: { theme: "light", date_format: "DD.MM.YYYY", page_size: 20, saved_filter: "", lang: "ru" },
  tab: "",
  query: "",
  page: 0,
};

const tabsByRole = {
  reception: [
    ["board", "Койки"],
    ["appointments", "Запись"],
    ["patients", "Пациенты"],
  ],
  doctor: [
    ["stays", "Пребывания"],
    ["appointments", "Приемы"],
  ],
  head: [
    ["summary", "Сводка"],
    ["shifts", "Смены"],
  ],
  patient: [
    ["mine", "Мои данные"],
  ],
  admin_db: [
    ["users", "Пользователи"],
    ["audit", "Журнал"],
    ["backup", "Копии"],
  ],
};

const $ = (id) => document.getElementById(id);

$("login-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  const data = Object.fromEntries(new FormData(event.target));
  const response = await fetch("/api/login", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(data),
  });
  const body = await response.json();
  if (!response.ok) {
    $("login-error").hidden = false;
    $("login-error").textContent = body.error;
    return;
  }
  await boot(body);
});

$("logout").addEventListener("click", async () => {
  await fetch("/api/logout", { method: "POST" });
  location.reload();
});

$("open-settings").addEventListener("click", () => {
  const form = $("settings-form");
  form.theme.value = state.settings.theme;
  form.date_format.value = state.settings.date_format;
  form.page_size.value = String(state.settings.page_size);
  form.saved_filter.value = state.settings.saved_filter || "";
  form.lang.value = state.settings.lang || "ru";
  $("settings").showModal();
});

$("settings-form").addEventListener("submit", async (event) => {
  if (event.submitter?.value !== "save") return;
  event.preventDefault();
  const data = Object.fromEntries(new FormData(event.target));
  data.page_size = Number(data.page_size);
  const response = await fetch("/api/settings", {
    method: "PUT",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(data),
  });
  state.settings = await response.json();
  applySettings();
  $("settings").close();
  render();
});

$("search").addEventListener("input", (event) => {
  state.query = event.target.value.trim().toLowerCase();
  state.page = 0;
  render();
});

document.addEventListener("keydown", (event) => {
  const typing = ["INPUT", "TEXTAREA", "SELECT"].includes(document.activeElement?.tagName);
  if (event.key === "?" && !typing) {
    $("help").showModal();
  }
  if ((event.ctrlKey && event.key.toLowerCase() === "k") || (event.key === "/" && !typing)) {
    event.preventDefault();
    $("search").focus();
  }
  if (event.ctrlKey && event.key.toLowerCase() === "e") {
    event.preventDefault();
    document.querySelector("[data-export]")?.click();
  }
  if (event.ctrlKey && event.key.toLowerCase() === "u") {
    event.preventDefault();
    document.querySelector("[data-import]")?.click();
  }
  if (event.ctrlKey && event.key.toLowerCase() === "n") {
    event.preventDefault();
    document.querySelector("[data-create]")?.focus();
  }
  if (event.altKey && event.key === "1") activateTab(0);
  if (event.altKey && event.key === "2") activateTab(1);
});

async function boot(user) {
  state.user = user;
  state.tab = tabsByRole[user.role][0][0];
  const settings = await fetch("/api/settings").then((response) => response.json());
  state.settings = settings;
  applySettings();
  $("login").hidden = true;
  $("app").hidden = false;
  $("who").textContent = `${user.name} · ${user.title}`;
  if (settings.saved_filter) {
    state.query = settings.saved_filter.toLowerCase();
    $("search").value = settings.saved_filter;
  }
  drawNav();
  render();
}

function applySettings() {
  document.body.dataset.theme = state.settings.theme || "light";
  document.documentElement.lang = state.settings.lang === "en" ? "en" : "ru";
}

function drawNav() {
  $("nav").replaceChildren(
    ...tabsByRole[state.user.role].map(([id, label]) => {
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = labelOf(label);
      button.setAttribute("aria-current", id === state.tab ? "page" : "false");
      button.addEventListener("click", () => {
        state.tab = id;
        state.page = 0;
        drawNav();
        render();
      });
      return button;
    })
  );
}

function activateTab(index) {
  const tabs = tabsByRole[state.user?.role] || [];
  if (!tabs[index]) return;
  state.tab = tabs[index][0];
  state.page = 0;
  drawNav();
  render();
}

async function render() {
  const main = $("main");
  main.replaceChildren(panel("Загрузка…"));
  try {
    const node = await views[state.tab]();
    main.replaceChildren(node);
  } catch (err) {
    main.replaceChildren(panel(err.message));
  }
}

const views = {
  async board() {
    const [beds, stays] = await Promise.all([api("/api/beds"), api("/api/stays")]);
    const wrap = document.createElement("div");
    wrap.append(tablePanel("Коечный фонд", ["Отделение", "Палата", "Койка", "Статус", "Пациент"], filterRows(beds).map((bed) => [
      bed.department_name, bed.ward_number, bed.bed_number, statusText(bed.status), bed.patient_name || "—",
    ])));
    const sanitation = beds.filter((bed) => bed.status === "sanitation");
    if (sanitation.length) {
      const form = document.createElement("form");
      form.className = "panel form-row";
      form.innerHTML = `<label>Койка после уборки <select name="bedId">${sanitation.map((bed) => `<option value="${bed.bed_id}">${bed.department_name}, палата ${bed.ward_number}, койка ${bed.bed_number}</option>`).join("")}</select></label><button>Освободить</button>`;
      form.addEventListener("submit", async (event) => {
        event.preventDefault();
        await post("/api/beds/release", { bedId: Number(new FormData(form).get("bedId")) });
        render();
      });
      wrap.append(form);
    }
    wrap.append(tablePanel("Открытые пребывания", ["Пациент", "Отделение", "Койка", "Поступил"], filterRows(stays).map((stay) => [
      stay.patient_name, stay.department_name, `${stay.ward_number}/${stay.bed_number}`, fmt(stay.admitted_at),
    ]), stayActions(stays)));
    return wrap;
  },
  async appointments() {
    const [slots, patients] = await Promise.all([
      api("/api/slots"),
      state.user.role === "reception" ? api("/api/patients") : Promise.resolve([]),
    ]);
    const wrap = document.createElement("div");
    const free = slots.filter((slot) => slot.status === "free");
    if (state.user.role === "reception" && free.length && patients.length) {
      const form = document.createElement("form");
      form.className = "panel form-row";
      form.innerHTML = `<label>Пациент <select name="patientId">${patients.map((item) => `<option value="${item.id}">${item.full_name}</option>`).join("")}</select></label>
        <label>Слот <select name="appointmentId">${free.map((slot) => `<option value="${slot.id}">${fmt(slot.starts_at)} · ${slot.doctor_name} · каб. ${slot.room_number}</option>`).join("")}</select></label>
        <button>Записать</button>`;
      form.addEventListener("submit", async (event) => {
        event.preventDefault();
        const data = Object.fromEntries(new FormData(form));
        await post("/api/appointments/book", { patientId: Number(data.patientId), appointmentId: Number(data.appointmentId) });
        render();
      });
      wrap.append(form);
    }
    const booked = slots.filter((slot) => slot.status === "booked");
    if (state.user.role === "reception" && booked.length) {
      wrap.append(cancelForm(booked));
    }
    wrap.append(tablePanel("Слоты на сегодня", ["Время", "Врач", "Кабинет", "Статус"], filterRows(slots).map((slot) => [
      fmt(slot.starts_at), slot.doctor_name, slot.room_number, slot.status === "free" ? "свободен" : slot.status === "booked" ? "занят" : "отменен",
    ])));
    return wrap;
  },
  async patients() {
    const sort = state.patientSort === "date" ? "date" : "name";
    const rows = await api(`/api/patients?sort=${sort}`);
    const wrap = document.createElement("div");
    const tools = document.createElement("div");
    tools.className = "row";
    const exp = document.createElement("button");
    exp.type = "button";
    exp.dataset.export = "1";
    exp.textContent = "Экспорт CSV";
    exp.addEventListener("click", () => { window.location = "/api/patients.csv"; });
    const file = document.createElement("input");
    file.type = "file";
    file.accept = ".csv,text/csv";
    file.dataset.import = "1";
    file.addEventListener("change", async () => {
      const csv = await file.files[0].text();
      await post("/api/patients/import", { csv });
      render();
    });
    const sortSelect = document.createElement("select");
    sortSelect.innerHTML = `<option value="name">По фамилии</option><option value="date">По дате рождения</option>`;
    sortSelect.value = sort;
    sortSelect.addEventListener("change", () => {
      state.patientSort = sortSelect.value;
      render();
    });
    tools.append(exp, file, sortSelect);
    wrap.append(tools);
    if (state.user.role === "reception" && rows.length) wrap.append(patientForm(rows));
    wrap.append(tablePanel("Карты", ["ФИО", "Дата рождения", "Полис", "Срок", "Группа крови"], filterRows(rows).map((item) => [
      item.full_name, fmt(item.birth_date), item.oms_policy, item.gestational_weeks ?? "—", item.blood_group || "—",
    ])));
    return wrap;
  },
  async stays() {
    const [stays, beds] = await Promise.all([api("/api/stays"), api("/api/beds")]);
    const free = beds.filter((bed) => bed.status === "free");
    const wrap = document.createElement("div");
    wrap.append(tablePanel("Мои отделения", ["Пациент", "Где", "С"], filterRows(stays).map((stay) => [
      stay.patient_name, `${stay.department_name}, ${stay.ward_number}/${stay.bed_number}`, fmt(stay.admitted_at),
    ])));
    if (stays.length && free.length) {
      const form = document.createElement("form");
      form.className = "panel form-row";
      form.innerHTML = `<label>Пребывание <select name="hospitalizationId">${stays.map((stay) => `<option value="${stay.id}">${stay.patient_name}</option>`).join("")}</select></label>
        <label>Новая койка <select name="bedId">${free.map((bed) => `<option value="${bed.bed_id}">${bed.department_name} ${bed.ward_number}/${bed.bed_number}</option>`).join("")}</select></label>
        <button>Перевести</button>`;
      form.addEventListener("submit", async (event) => {
        event.preventDefault();
        const data = Object.fromEntries(new FormData(form));
        await post("/api/stays/transfer", { hospitalizationId: Number(data.hospitalizationId), bedId: Number(data.bedId) });
        render();
      });
      const birth = document.createElement("form");
      birth.className = "panel grid";
      birth.innerHTML = `<label>Пребывание <select name="hospitalizationId">${stays.map((stay) => `<option value="${stay.id}">${stay.patient_name}</option>`).join("")}</select></label>
        <label>Начало <input name="startedAt" type="datetime-local" required></label>
        <label>Окончание <input name="finishedAt" type="datetime-local" required></label>
        <label>Пол ребенка <select name="sex"><option value="female">девочка</option><option value="male">мальчик</option></select></label>
        <label>Масса, г <input name="weightG" type="number" min="400" max="7000" value="3200" required></label>
        <label>Рост, см <input name="heightCm" type="number" min="20" max="70" step="0.1" value="50" required></label>
        <button>Зафиксировать роды</button>`;
      birth.addEventListener("submit", async (event) => {
        event.preventDefault();
        const data = Object.fromEntries(new FormData(birth));
        data.bornAt = new Date(data.finishedAt).toISOString();
        data.startedAt = new Date(data.startedAt).toISOString();
        data.finishedAt = new Date(data.finishedAt).toISOString();
        await post("/api/births", data);
        render();
      });
      wrap.append(form, birth);
    }
    return wrap;
  },
  async summary() {
    const from = new Date();
    from.setMonth(from.getMonth() - 1);
    const fromValue = from.toISOString().slice(0, 10);
    const toValue = new Date().toISOString().slice(0, 10);
    const rows = await api(`/api/summary?from=${fromValue}&to=${toValue}`);
    const wrap = document.createElement("div");
    const tools = document.createElement("div");
    tools.className = "row";
    const exp = document.createElement("button");
    exp.type = "button";
    exp.dataset.export = "1";
    exp.textContent = labelOf("Экспорт CSV");
    exp.addEventListener("click", () => { window.location = `/api/summary.csv?from=${fromValue}&to=${toValue}`; });
    const png = document.createElement("button");
    png.type = "button";
    png.textContent = labelOf("Экспорт PNG");
    tools.append(exp, png);
    const chart = document.createElement("section");
    chart.className = "panel";
    chart.innerHTML = `<h2>${labelOf("Управленческий отчет: загрузка коек")}</h2><p class="muted">${fmt(fromValue)} — ${fmt(toValue)}. ${labelOf("Свободные койки зеленые, занятые терракотовые.")}</p>`;
    const bars = document.createElement("div");
    bars.className = "bars";
    const maxBeds = Math.max(1, ...rows.map((row) => Number(row.free_beds) + Number(row.occupied_beds)));
    for (const row of rows) {
      const line = document.createElement("div");
      line.className = "bar-row";
      line.innerHTML = `<span>${row.department_name}</span><div class="bar" title="свободно ${row.free_beds}, занято ${row.occupied_beds}, родов ${row.births_in_period}"><i class="free" style="width:${(Number(row.free_beds) / maxBeds) * 100}%"></i><i class="busy" style="width:${(Number(row.occupied_beds) / maxBeds) * 100}%"></i></div>`;
      bars.append(line);
    }
    chart.append(bars);
    const counts = await api("/api/beds/status");
    const pie = pieChart(labelOf("Операционный отчет: койки по статусам"), counts);
    png.addEventListener("click", () => downloadReportPng(rows, counts, fromValue, toValue));
    wrap.append(
      tools,
      chart,
      barChart(labelOf("Управленческий отчет: открытые пребывания"), rows, (row) => Number(row.active_stays), "busy"),
      barChart(labelOf("Управленческий отчет: роды за период"), rows, (row) => Number(row.births_in_period), "free"),
      pie,
      tablePanel(labelOf("Цифры"), [labelOf("Отделение"), labelOf("Свободно"), labelOf("Занято"), labelOf("Открытые"), labelOf("Роды за период")], rows.map((row) => [
        row.department_name, row.free_beds, row.occupied_beds, row.active_stays, row.births_in_period,
      ])),
    );
    return wrap;
  },
  async shifts() {
    const rows = await api("/api/shifts");
    return tablePanel(labelOf("Операционный отчет: смены"), [labelOf("Сотрудник"), labelOf("Отделение"), labelOf("Начало"), labelOf("Конец")], filterRows(rows).map((row) => [
      row.full_name, row.department_name, fmt(row.starts_at), fmt(row.ends_at),
    ]));
  },
  async mine() {
    const [slots, stays] = await Promise.all([api("/api/slots"), api("/api/stays")]);
    const wrap = document.createElement("div");
    const free = slots.filter((slot) => slot.status === "free");
    if (free.length) {
      const form = document.createElement("form");
      form.className = "panel form-row";
      form.innerHTML = `<label>Свободное окно <select name="appointmentId">${free.map((slot) => `<option value="${slot.id}">${fmt(slot.starts_at)} · ${slot.doctor_name} · каб. ${slot.room_number}</option>`).join("")}</select></label><button>Записаться</button>`;
      form.addEventListener("submit", async (event) => {
        event.preventDefault();
        await post("/api/appointments/book", { appointmentId: Number(new FormData(form).get("appointmentId")) });
        render();
      });
      wrap.append(form);
    }
    const own = slots.filter((slot) => slot.status === "booked");
    if (own.length) wrap.append(cancelForm(own));
    wrap.append(tablePanel("Мои записи и свободные окна", ["Время", "Врач", "Кабинет", "Статус"], slots.map((slot) => [
      fmt(slot.starts_at), slot.doctor_name, slot.room_number, slot.status === "booked" ? "моя запись" : "свободно",
    ])));
    wrap.append(tablePanel("Госпитализации", ["Отделение", "Койка", "Статус", "Поступил"], stays.map((stay) => [
      stay.department_name, `${stay.ward_number}/${stay.bed_number}`, stay.status === "active" ? "в отделении" : "выписка", fmt(stay.admitted_at),
    ])));
    return wrap;
  },
  async users() {
    const rows = await api("/api/users");
    const wrap = document.createElement("div");
    const form = document.createElement("form");
    form.className = "panel form-row";
    form.innerHTML = `<label>Логин <input name="login" data-create required></label><label>Пароль <input name="password" required></label><label>Роль <select name="role"><option value="doctor">врач</option><option value="head">зав. отделения</option><option value="patient">пациент</option><option value="reception">ресепшн</option><option value="admin_db">админ БД</option></select></label><button>Создать</button>`;
    form.addEventListener("submit", async (event) => {
      event.preventDefault();
      await post("/api/users", Object.fromEntries(new FormData(form)));
      render();
    });
    wrap.append(form, tablePanel("Учетные записи", ["Логин", "Роль", "Активен"], rows.map((row) => [row.login, row.title, row.is_active ? "да" : "нет"])));
    return wrap;
  },
  async audit() {
    const rows = await api("/api/audit");
    const wrap = document.createElement("div");
    const tools = document.createElement("div");
    tools.className = "row";
    const exp = document.createElement("button");
    exp.type = "button";
    exp.dataset.export = "1";
    exp.textContent = labelOf("Экспорт CSV");
    exp.addEventListener("click", () => { window.location = "/api/audit.csv"; });
    tools.append(exp);
    wrap.append(tools, tablePanel(labelOf("Журнал аудита"), [labelOf("Когда"), labelOf("Кто"), labelOf("Объект"), labelOf("Действие"), "IP"], rows.map((row) => [
      fmt(row.happened_at), row.login || labelOf("система"), `${row.entity} #${row.entity_id ?? ""}`, row.action, row.client_ip || "—",
    ])));
    return wrap;
  },
  async backup() {
    const panelNode = document.createElement("section");
    panelNode.className = "panel";
    panelNode.innerHTML = `<h2>Резервная копия</h2><p>Админ БД снимает дамп и записывает факт в учет копий. К картам пациентов эта роль не допускается.</p><button type="button">Снять копию</button><p id="backup-result"></p>`;
    panelNode.querySelector("button").addEventListener("click", async () => {
      const result = await post("/api/backup", {});
      panelNode.querySelector("#backup-result").textContent = `${result.fileName}: ${result.note}`;
    });
    return panelNode;
  },
};

const en = {
  "Койки": "Beds",
  "Запись": "Booking",
  "Пациенты": "Patients",
  "Пребывания": "Stays",
  "Приемы": "Visits",
  "Сводка": "Summary",
  "Смены": "Shifts",
  "Мои данные": "My data",
  "Пользователи": "Users",
  "Журнал": "Audit",
  "Копии": "Backups",
  "Экспорт CSV": "Export CSV",
  "Экспорт PNG": "Export PNG",
  "Управленческий отчет: загрузка коек": "Management report: bed load",
  "Управленческий отчет: открытые пребывания": "Management report: open stays",
  "Управленческий отчет: роды за период": "Management report: births",
  "Операционный отчет: койки по статусам": "Operational report: beds by status",
  "Операционный отчет: смены": "Operational report: shifts",
  "Свободные койки зеленые, занятые терракотовые.": "Free beds are green, occupied beds are clay.",
  "Цифры": "Figures",
  "Отделение": "Department",
  "Свободно": "Free",
  "Занято": "Occupied",
  "Открытые": "Open stays",
  "Роды за период": "Births",
  "Сотрудник": "Staff",
  "Начало": "Start",
  "Конец": "End",
  "Журнал аудита": "Audit log",
  "Когда": "When",
  "Кто": "Who",
  "Объект": "Object",
  "Действие": "Action",
  "система": "system",
  "Назад": "Back",
  "Дальше": "Next",
};

function labelOf(text) {
  if (state.settings.lang !== "en") return text;
  return en[text] || text;
}

function pieChart(title, counts) {
  const section = document.createElement("section");
  section.className = "panel";
  const heading = document.createElement("h2");
  heading.textContent = title;
  const total = counts.reduce((sum, row) => sum + Number(row.total), 0) || 1;
  const colors = { free: "#2f5a46", occupied: "#b85a32", sanitation: "#d7c39a" };
  let cursor = 0;
  const stops = counts.map((row) => {
    const start = cursor;
    cursor += (Number(row.total) / total) * 100;
    return `${colors[row.status] || "#5d675d"} ${start}% ${cursor}%`;
  });
  const pie = document.createElement("div");
  pie.className = "pie";
  pie.style.background = stops.length ? `conic-gradient(${stops.join(",")})` : "#ddd4c3";
  const list = document.createElement("ul");
  for (const row of counts) {
    const item = document.createElement("li");
    item.textContent = `${statusText(row.status)}: ${row.total}`;
    list.append(item);
  }
  section.append(heading, pie, list);
  return section;
}

function downloadReportPng(rows, counts, fromValue, toValue) {
  const canvas = document.createElement("canvas");
  canvas.width = 960;
  canvas.height = 720;
  const ctx = canvas.getContext("2d");
  ctx.fillStyle = "#f6f1e6";
  ctx.fillRect(0, 0, canvas.width, canvas.height);
  ctx.fillStyle = "#1f3a2e";
  ctx.font = "22px Georgia";
  ctx.fillText(`Заря, ${fromValue} — ${toValue}`, 32, 42);
  const maxBeds = Math.max(1, ...rows.map((row) => Number(row.free_beds) + Number(row.occupied_beds)));
  rows.forEach((row, index) => {
    const y = 80 + index * 28;
    ctx.font = "14px Georgia";
    ctx.fillStyle = "#1c241c";
    ctx.fillText(row.department_name, 32, y);
    const free = (Number(row.free_beds) / maxBeds) * 280;
    const busy = (Number(row.occupied_beds) / maxBeds) * 280;
    ctx.fillStyle = "#2f5a46";
    ctx.fillRect(320, y - 12, free, 14);
    ctx.fillStyle = "#b85a32";
    ctx.fillRect(320 + free, y - 12, busy, 14);
  });
  const total = counts.reduce((sum, row) => sum + Number(row.total), 0) || 1;
  const colors = { free: "#2f5a46", occupied: "#b85a32", sanitation: "#d7c39a" };
  let angle = -Math.PI / 2;
  counts.forEach((row) => {
    const next = angle + (Number(row.total) / total) * Math.PI * 2;
    ctx.beginPath();
    ctx.moveTo(760, 220);
    ctx.arc(760, 220, 80, angle, next);
    ctx.closePath();
    ctx.fillStyle = colors[row.status] || "#5d675d";
    ctx.fill();
    angle = next;
  });
  const link = document.createElement("a");
  link.href = canvas.toDataURL("image/png");
  link.download = `zarya-${fromValue}-${toValue}.png`;
  link.click();
}

function stayActions(stays) {
  if (!stays.length || state.user.role !== "reception") return null;
  const form = document.createElement("form");
  form.className = "form-row";
  form.innerHTML = `<label>Выписка <select name="hospitalizationId">${stays.map((stay) => `<option value="${stay.id}">${stay.patient_name}</option>`).join("")}</select></label><button>Выписать</button>`;
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    await post("/api/stays/discharge", { hospitalizationId: Number(new FormData(form).get("hospitalizationId")) });
    render();
  });
  return form;
}

function tablePanel(title, headers, rows, extra) {
  const section = document.createElement("section");
  section.className = "panel";
  const heading = document.createElement("h2");
  heading.textContent = title;
  const size = pageSize();
  const pages = Math.max(1, Math.ceil(rows.length / size));
  const page = Math.min(state.page, pages - 1);
  const view = rows.slice(page * size, page * size + size);
  const table = document.createElement("table");
  table.innerHTML = `<thead><tr>${headers.map((header) => `<th>${header}</th>`).join("")}</tr></thead>`;
  const body = document.createElement("tbody");
  for (const row of view) {
    const tr = document.createElement("tr");
    for (const cell of row) {
      const td = document.createElement("td");
      td.textContent = cell == null ? "" : String(cell);
      tr.append(td);
    }
    body.append(tr);
  }
  table.append(body);
  section.append(heading, table);
  if (pages > 1) {
    const nav = document.createElement("div");
    nav.className = "row";
    const prev = document.createElement("button");
    prev.type = "button";
    prev.textContent = labelOf("Назад");
    prev.disabled = page === 0;
    prev.addEventListener("click", () => { state.page = page - 1; render(); });
    const next = document.createElement("button");
    next.type = "button";
    next.textContent = labelOf("Дальше");
    next.disabled = page >= pages - 1;
    next.addEventListener("click", () => { state.page = page + 1; render(); });
    const mark = document.createElement("span");
    mark.textContent = `${page + 1} / ${pages}`;
    nav.append(prev, mark, next);
    section.append(nav);
  }
  if (extra) section.append(extra);
  return section;
}

function panel(text) {
  const node = document.createElement("section");
  node.className = "panel";
  node.textContent = text;
  return node;
}

function filterRows(rows) {
  if (!state.query) return rows;
  return rows.filter((row) => JSON.stringify(row).toLowerCase().includes(state.query));
}

function pageSize() {
  return Number(state.settings.page_size) || 20;
}

function fmt(value) {
  if (!value) return "—";
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return String(value).slice(0, 10);
  const dd = String(date.getDate()).padStart(2, "0");
  const mm = String(date.getMonth() + 1).padStart(2, "0");
  const yyyy = date.getFullYear();
  const time = value.includes?.("T") || String(value).includes(":") ? ` ${String(date.getHours()).padStart(2, "0")}:${String(date.getMinutes()).padStart(2, "0")}` : "";
  return state.settings.date_format === "YYYY-MM-DD" ? `${yyyy}-${mm}-${dd}${time}` : `${dd}.${mm}.${yyyy}${time}`;
}

function barChart(title, rows, valueOf, tone) {
  const section = document.createElement("section");
  section.className = "panel";
  const heading = document.createElement("h2");
  heading.textContent = title;
  section.append(heading);
  const bars = document.createElement("div");
  bars.className = "bars";
  const max = Math.max(1, ...rows.map(valueOf));
  for (const row of rows) {
    const line = document.createElement("div");
    line.className = "bar-row";
    const name = document.createElement("span");
    name.textContent = row.department_name;
    const bar = document.createElement("div");
    bar.className = "bar";
    const mark = document.createElement("i");
    mark.className = tone;
    mark.style.width = `${(valueOf(row) / max) * 100}%`;
    bar.append(mark);
    line.append(name, bar);
    bars.append(line);
  }
  section.append(bars);
  return section;
}

function cancelForm(slots) {
  const form = document.createElement("form");
  form.className = "panel form-row";
  const label = document.createElement("label");
  label.textContent = "Отменить запись ";
  const select = document.createElement("select");
  select.name = "appointmentId";
  for (const slot of slots) {
    const option = document.createElement("option");
    option.value = slot.id;
    option.textContent = `${fmt(slot.starts_at)} · ${slot.doctor_name}`;
    select.append(option);
  }
  label.append(select);
  const button = document.createElement("button");
  button.textContent = "Отменить";
  form.append(label, button);
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    await post("/api/appointments/cancel", { appointmentId: Number(new FormData(form).get("appointmentId")) });
    render();
  });
  return form;
}

function patientForm(rows) {
  const form = document.createElement("form");
  form.className = "panel form-row";
  form.innerHTML = `<label>Карта <select name="id">${rows.map((item) => `<option value="${item.id}">${item.full_name}</option>`).join("")}</select></label>
    <label>Телефон <input name="phone"></label>
    <label>Срок, недель <input name="gestationalWeeks" type="number" min="1" max="45" required></label>
    <label>Группа крови <input name="bloodGroup"></label>
    <label>Аллергия <input name="allergyNote"></label>
    <button name="action" value="save">Сохранить</button>
    <button name="action" value="delete" class="ghost" type="submit">Удалить карту</button>`;
  const select = form.querySelector("[name=id]");
  const fill = () => {
    const row = rows.find((item) => String(item.id) === select.value);
    if (!row) return;
    form.phone.value = row.phone || "";
    form.gestationalWeeks.value = row.gestational_weeks ?? "";
    form.bloodGroup.value = row.blood_group || "";
    form.allergyNote.value = row.allergy_note || "";
  };
  select.addEventListener("change", fill);
  fill();
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    const data = Object.fromEntries(new FormData(form));
    if (event.submitter?.value === "delete") {
      await send("DELETE", `/api/patients/${data.id}`);
    } else {
      await send("PATCH", `/api/patients/${data.id}`, data);
    }
    render();
  });
  return form;
}

function statusText(status) {
  return { free: "свободна", occupied: "занята", sanitation: "обработка" }[status] || status;
}

async function api(url) {
  const response = await fetch(url);
  const body = await response.json();
  if (!response.ok) throw new Error(body.error || "Ошибка");
  return body;
}

async function post(url, payload) {
  return send("POST", url, payload);
}

async function send(method, url, payload) {
  const response = await fetch(url, {
    method,
    headers: { "Content-Type": "application/json" },
    body: payload == null ? undefined : JSON.stringify(payload),
  });
  const body = await response.json();
  if (!response.ok) throw new Error(body.error || "Ошибка");
  return body;
}

const me = await fetch("/api/me");
if (me.ok) await boot(await me.json());
