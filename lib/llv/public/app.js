(() => {
  const listEl = document.getElementById("list");
  const detailEl = document.getElementById("detail");
  const filterEl = document.getElementById("filter");
  const statusEl = document.getElementById("status");
  const rowTpl = document.getElementById("row-template");
  const kindButtons = document.querySelectorAll(".kind-toggle button");

  const state = {
    groups: new Map(),  // id -> summary
    order: [],          // newest-first
    selectedId: null,
    // Kinds the user has toggled on. Items with a kind not in this set are
    // hidden. "untagged" has no toggle and is always shown.
    enabledKinds: new Set(["http", "job", "cable"]),
    filter: ""
  };

  function statusClass(status, kind) {
    if (status === "stopped") return "err";
    if (typeof status === "number") {
      if (status >= 500) return "err";
      if (status >= 400) return "warn";
      if (status >= 200) return "ok";
    }
    if (status === "ok") return "ok";
    return "";
  }

  function fmtDuration(ms) {
    if (ms == null) return "";
    if (ms < 1) return `${ms.toFixed(2)}ms`;
    if (ms < 1000) return `${ms.toFixed(1)}ms`;
    return `${(ms / 1000).toFixed(2)}s`;
  }

  function rowMatches(summary) {
    // Untagged items have no toggle button and are always shown.
    if (summary.kind !== "untagged" && !state.enabledKinds.has(summary.kind)) return false;
    if (state.filter && !(summary.title || "").toLowerCase().includes(state.filter)) return false;
    return true;
  }

  function renderList() {
    listEl.innerHTML = "";
    for (const id of state.order) {
      const summary = state.groups.get(id);
      if (!summary) continue;
      if (!rowMatches(summary)) continue;

      const frag = rowTpl.content.cloneNode(true);
      const row = frag.querySelector(".row");
      row.dataset.id = id;
      row.dataset.kind = summary.kind;
      row.dataset.statusClass = statusClass(summary.status, summary.kind);
      if (id === state.selectedId) row.classList.add("active");

      row.querySelector(".glyph").textContent =
        summary.kind === "job" ? "⚙" :
        summary.kind === "cable" ? "≋" : "▶";
      row.querySelector(".title").textContent = summary.title || id;
      row.querySelector(".status-pill").textContent = summary.status ?? (summary.finished_at ? "" : "…");
      row.querySelector(".duration").textContent = fmtDuration(summary.duration_ms);
      row.querySelector(".count").textContent = `${summary.line_count} lines`;
      row.addEventListener("click", () => selectGroup(id));
      listEl.appendChild(row);
    }
  }

  function updateRow(summary) {
    const row = listEl.querySelector(`.row[data-id="${CSS.escape(summary.id)}"]`);
    if (!row) return;
    row.dataset.statusClass = statusClass(summary.status, summary.kind);
    row.querySelector(".title").textContent = summary.title || summary.id;
    row.querySelector(".status-pill").textContent = summary.status ?? (summary.finished_at ? "" : "…");
    row.querySelector(".duration").textContent = fmtDuration(summary.duration_ms);
    row.querySelector(".count").textContent = `${summary.line_count} lines`;
  }

  function selectGroup(id) {
    state.selectedId = id;
    for (const row of listEl.querySelectorAll(".row")) {
      row.classList.toggle("active", row.dataset.id === id);
    }
    fetch(`/groups/${encodeURIComponent(id)}`).then(r => r.json()).then(({ group }) => {
      if (!group || state.selectedId !== id) return;
      renderDetail(group);
    });
  }

  function renderDetail(group) {
    const head = document.createElement("div");
    head.innerHTML = `<h2></h2><div class="subhead"></div>`;
    head.querySelector("h2").textContent = group.title || group.id;
    head.querySelector(".subhead").textContent =
      `${group.kind} · ${group.line_count} lines · ${fmtDuration(group.duration_ms)} · ${group.status ?? "(in flight)"} · ${group.id}`;

    const lines = document.createElement("div");
    lines.className = "lines";

    for (const line of group.lines) {
      const lineEl = document.createElement("div");
      lineEl.className = "line";
      lineEl.dataset.type = line.type;
      const badge = document.createElement("span");
      badge.className = "badge";
      badge.textContent = line.type;
      const body = document.createElement("span");
      body.className = "body";
      body.innerHTML = line.html;
      lineEl.appendChild(badge);
      lineEl.appendChild(body);

      if (line.type === "sql") {
        lineEl.addEventListener("click", () => lineEl.classList.toggle("open"));
      }
      lines.appendChild(lineEl);
    }

    detailEl.innerHTML = "";
    detailEl.appendChild(head);
    detailEl.appendChild(lines);
  }

  function applySummary(summary, { prepend = false } = {}) {
    const existing = state.groups.has(summary.id);
    state.groups.set(summary.id, summary);
    if (!existing) {
      if (prepend) state.order.unshift(summary.id);
      else state.order.push(summary.id);
    }
    if (existing) {
      updateRow(summary);
    } else {
      renderList();
    }
    if (state.selectedId === summary.id) {
      fetch(`/groups/${encodeURIComponent(summary.id)}`).then(r => r.json()).then(({ group }) => {
        if (group && state.selectedId === summary.id) renderDetail(group);
      });
    }
  }

  function loadInitial() {
    fetch("/groups?limit=500").then(r => r.json()).then(({ groups }) => {
      state.order = groups.map(g => g.id);
      state.groups = new Map(groups.map(g => [g.id, g]));
      renderList();
    });
  }

  function connectStream() {
    const es = new EventSource("/events");
    es.addEventListener("open", () => {
      statusEl.textContent = "live";
      statusEl.className = "status connected";
    });
    es.addEventListener("error", () => {
      statusEl.textContent = "disconnected";
      statusEl.className = "status error";
    });
    const onUpdate = (e) => {
      const summary = JSON.parse(e.data);
      applySummary(summary, { prepend: e.type === "group_created" });
    };
    es.addEventListener("group_created", onUpdate);
    es.addEventListener("group_updated", onUpdate);
    es.addEventListener("group_completed", onUpdate);
    es.addEventListener("group_evicted", (e) => {
      const { id } = JSON.parse(e.data);
      state.groups.delete(id);
      state.order = state.order.filter(x => x !== id);
      renderList();
    });
  }

  filterEl.addEventListener("input", () => {
    state.filter = filterEl.value.trim().toLowerCase();
    renderList();
  });

  kindButtons.forEach(btn => {
    btn.addEventListener("click", () => {
      const kind = btn.dataset.kind;
      if (state.enabledKinds.has(kind)) {
        state.enabledKinds.delete(kind);
      } else {
        state.enabledKinds.add(kind);
      }
      btn.classList.toggle("active", state.enabledKinds.has(kind));
      btn.setAttribute("aria-pressed", state.enabledKinds.has(kind).toString());
      renderList();
    });
  });

  loadInitial();
  connectStream();
})();
