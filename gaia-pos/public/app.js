const escapeHtml = (str) =>
  String(str ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");

// High-resolution UTC epoch ms anchored to browser timeOrigin
const nowEpochMs = () => performance.timeOrigin + performance.now();

const state = {
  menu: [],
  cart: new Map(),           // item_id -> { item, quantity }
  clientOrders: [],          // Client's locally cached view S_client(t)
  simulateDesync: false
};

// ---- Tab Navigation ----
document.querySelectorAll(".tab-btn").forEach((btn) => {
  btn.addEventListener("click", () => {
    document.querySelectorAll(".tab-btn").forEach((b) => b.classList.remove("active"));
    btn.classList.add("active");
    activeTab = btn.dataset.tab;
    updateAdminGateVisibility();

    if (activeTab === "telemetry" && adminAuth.authenticated) loadLogs();
    if (activeTab === "diagnostics" && adminAuth.authenticated) loadDiagnosticsTab();
  });
});

document.getElementById("simulate-desync").addEventListener("change", (e) => {
  state.simulateDesync = e.target.checked;
});

// ---- Menu & Cart ----
async function loadMenu() {
  const res = await fetch("/api/menu");
  state.menu = await res.json();
  const grid = document.getElementById("menu-grid");
  grid.innerHTML = "";
  state.menu.forEach((item) => {
    const div = document.createElement("div");
    div.className = "menu-item";
    div.innerHTML = `
      <div class="cat">${escapeHtml(item.category)}</div>
      <div class="name">${escapeHtml(item.name)}</div>
      <div class="price">₱${escapeHtml(Number(item.price).toFixed(2))}</div>
    `;
    div.addEventListener("click", () => addToCart(item));
    grid.appendChild(div);
  });
}

function addToCart(item) {
  const existing = state.cart.get(item.item_id);
  if (existing) existing.quantity += 1;
  else state.cart.set(item.item_id, { item, quantity: 1 });
  renderCart();
}

function renderCart() {
  const list = document.getElementById("cart-list");
  list.innerHTML = "";
  let total = 0;

  state.cart.forEach(({ item, quantity }) => {
    total += item.price * quantity;
    const li = document.createElement("li");
    li.innerHTML = `
      <span>${item.name} × ${quantity}</span>
      <span>
        ₱${(item.price * quantity).toFixed(2)}
        <button class="btn-sm btn-secondary" data-remove="${item.item_id}">−</button>
      </span>
    `;
    li.querySelector("button").addEventListener("click", () => {
      if (quantity <= 1) state.cart.delete(item.item_id);
      else state.cart.get(item.item_id).quantity -= 1;
      renderCart();
    });
    list.appendChild(li);
  });

  document.getElementById("cart-total").textContent = total.toFixed(2);
}

// ---- Submit Order (Records T_C -> Server computes T_S & z_t) ----
document.getElementById("btn-submit-order").addEventListener("click", async () => {
  if (state.cart.size === 0) return;

  const tClient = nowEpochMs(); // Capture T_C immediately on click
  const tableLabel = document.getElementById("table-label").value.trim() || "Counter-1";
  const items = Array.from(state.cart.values()).map(({ item, quantity }) => ({
    item_id: item.item_id,
    quantity
  }));

  const res = await fetch("/api/orders", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      table_label: tableLabel,
      items,
      t_client: tClient,
      terminal_type: "POS",
      s_client: "QUEUED"
    })
  });

  const data = await res.json();
  const fb = document.getElementById("pos-feedback");
  if (res.ok) {
    fb.textContent = `Order #${data.order_id} submitted | Latency z_t = ${data.latency_ms.toFixed(2)} ms | D(t) = ${data.sdi_d}`;
    state.cart.clear();
    renderCart();
    await loadOrders(true);
  } else {
    fb.textContent = `Error: ${data.error}`;
  }
});

// ---- Orders Loading & Rendering (POS + KDS) ----
async function loadOrders(force = false) {
  if (state.simulateDesync && !force) return; // Keeps client cache intentionally stale
  const res = await fetch("/api/orders");
  state.clientOrders = await res.json();
  renderOrders();
}

function renderOrders() {
  const posContainer = document.getElementById("pos-orders");
  const kdsContainer = document.getElementById("kds-orders");
  posContainer.innerHTML = "";
  kdsContainer.innerHTML = "";

  state.clientOrders.forEach((order) => {
    const itemsHtml = order.items.map((i) => `${escapeHtml(i.quantity)}× ${escapeHtml(i.name)}`).join(", ");

    // POS Tracker Card (shows client-cached state)
    const posCard = document.createElement("div");
    posCard.className = "order-card";
    posCard.innerHTML = `
      <div><strong>#${escapeHtml(order.order_id)}</strong> (${order.table_label})
        <span class="badge ${escapeHtml(order.server_state)}">${escapeHtml(order.server_state)}</span>
      </div>
      <div style="font-size:0.85rem; margin-top:6px;">${itemsHtml}</div>
      <div class="order-actions">
        ${escapeHtml(order.server_state === "READY"
          ? `<button class="btn-sm btn-ok" data-next="SERVED">Mark Served</button>`
          : "")}
        ${escapeHtml(order.server_state !== "CANCELLED" && order.server_state !== "SERVED"
          ? `<button class="btn-sm btn-danger" data-next="CANCELLED">Cancel</button>`
          : "")}
      </div>
    `;
    posCard.querySelectorAll("button").forEach((btn) => {
      btn.addEventListener("click", () => updateOrderState(order, btn.dataset.next, "POS"));
    });
    posContainer.appendChild(posCard);

    // KDS Card
    if (order.server_state !== "SERVED" && order.server_state !== "CANCELLED") {
      const kdsCard = document.createElement("div");
      kdsCard.className = "order-card";
      kdsCard.innerHTML = `
        <div><strong>#${order.order_id}</strong> (${order.table_label})
          <span class="badge ${order.server_state}">${order.server_state}</span>
        </div>
        <div style="font-size:0.85rem; margin-top:6px;">${itemsHtml}</div>
        <div class="order-actions">
          ${order.server_state === "QUEUED"
            ? `<button class="btn-sm btn-warn" data-next="PREPARING">Start Preparing</button>`
            : ""}
          ${order.server_state === "PREPARING"
            ? `<button class="btn-sm btn-ok" data-next="READY">Mark Ready</button>`
            : ""}
        </div>
      `;
      kdsCard.querySelectorAll("button").forEach((btn) => {
        btn.addEventListener("click", () => updateOrderState(order, btn.dataset.next, "KDS"));
      });
      kdsContainer.appendChild(kdsCard);
    }
  });
}

async function updateOrderState(order, newState, terminalType) {
  const tClient = nowEpochMs(); // Capture T_C immediately on action click
  const sClientPrev = order.server_state; // State currently displayed in UI

  const res = await fetch(`/api/orders/${order.order_id}/state`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      new_state: newState,
      s_client: sClientPrev,
      t_client: tClient,
      terminal_type: terminalType
    })
  });

  const data = await res.json();
  if (res.ok && !state.simulateDesync) {
    await loadOrders(true);
  } else if (res.ok && state.simulateDesync) {
    // Intentionally leave UI stale unless user manually forces refresh
    document.getElementById("pos-feedback").textContent =
      `[Stale Mode] Server moved #${order.order_id} -> ${data.new_server_state}, UI still shows ${sClientPrev}`;
  }
}

// ---- Sync Probe (Checks S_client vs S_server across displayed orders) ----
document.getElementById("btn-sync-probe").addEventListener("click", async () => {
  const tClient = nowEpochMs();
  const clientStates = state.clientOrders.slice(0, 25).map((o) => ({
    order_id: o.order_id,
    s_client: o.server_state
  }));

  const res = await fetch("/api/sync-check", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      client_states: clientStates,
      t_client: tClient,
      terminal_type: "POS"
    })
  });
  const data = await res.json();
  document.getElementById("pos-feedback").textContent =
    `Sync Probe: checked ${data.checked_count} orders, desyncs found D(t)=1: ${data.desync_count} (${data.latency_ms.toFixed(2)} ms)`;
  loadLogs();
});

// ---- Telemetry Logs Table ----
async function loadLogs() {
  const res = await fetch("/api/logs");
  const logs = await res.json();
  const tbody = document.getElementById("logs-tbody");
  tbody.innerHTML = "";
  logs.forEach((row) => {
    const tr = document.createElement("tr");
    if (row.sdi_d === 1) tr.classList.add("desync-row");
    tr.innerHTML = `
      <td>${escapeHtml(row.tx_i)}</td>
      <td>${escapeHtml(row.order_id ?? "—")}</td>
      <td>${escapeHtml(row.terminal_type)}</td>
      <td>${escapeHtml(row.action_type)}</td>
      <td>${escapeHtml(Number(row.latency_ms).toFixed(3))}</td>
      <td>${escapeHtml(row.s_client)}</td>
      <td>${escapeHtml(row.s_server)}</td>
      <td>${escapeHtml(row.sdi_d)}</td>
    `;
    tbody.appendChild(tr);
  });
}

document.getElementById("btn-refresh-pos").addEventListener("click", () => loadOrders(true));
document.getElementById("btn-refresh-kds").addEventListener("click", () => loadOrders(true));
document.getElementById("btn-refresh-logs").addEventListener("click", loadLogs);

// Initial load + gentle 5s polling (paused when Simulate Desync is active)
refreshAuthStatus();
loadMenu();
loadOrders(true);
setInterval(() => loadOrders(false), 5000);

document.getElementById("btn-export-logs").addEventListener("click", async () => {
  const res = await fetch("/api/logs/export", { method: "POST" });
  const data = await res.json();
  const fb = document.getElementById("export-feedback");
  if (res.ok) {
    const s = data.summary;
    fb.textContent = `Exported ${s.total_transactions} transactions | Mean: ${s.mean_latency_ms} ms | P95: ${s.p95_latency_ms} ms | Desyncs: ${s.desync_count} (${s.desync_rate_pct}%) | Files: ${data.files.join(", ")}`;
  } else {
    fb.textContent = `Export failed: ${data.error}`;
  }
});

document.getElementById("btn-run-kf").addEventListener("click", async () => {
  const res = await fetch("/api/kf/run", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ threshold_tau: 3.0 })
  });
  const data = await res.json();
  const fb = document.getElementById("export-feedback");
  if (res.ok) {
    const c = data.counts;
    fb.textContent = `KF Run #${data.run_id} (${data.total_evaluated} txs) | NORMAL: ${c.NORMAL} | LATENCY: ${c.ANOMALOUS_LATENCY} | DESYNC: ${c.ANOMALOUS_DESYNC} | LATENCY+DESYNC: ${c.LATENCY_INDUCED_DESYNC} | Q=${data.params.q_var}, R=${data.params.r_var}`;
  } else {
    fb.textContent = `KF Error: ${data.error}`;
  }
});

// ---- Phase 5: Diagnostics & Julia Plots Controller ----
let currentDiagRows = [];

async function loadDiagnosticsTab(targetRunId = null) {
  const runsRes = await fetch("/api/kf/runs");
  const runs = await runsRes.json();
  const select = document.getElementById("kf-run-select");
  select.innerHTML = "";

  if (runs.length === 0) {
    document.getElementById("diag-status").textContent =
      "No Kalman Filter runs yet. Click 'Run KF & Plot' above.";
    document.getElementById("plots-container").style.display = "none";
    document.getElementById("btn-download-report").style.display = "none";
    return;
  }

  runs.forEach((r) => {
    const opt = document.createElement("option");
    opt.value = r.run_id;
    opt.textContent = `Run #${r.run_id} — ${r.run_label} (${r.anomaly_count}/${r.total_tx} anomalies)`;
    select.appendChild(opt);
  });

  const chosenId = targetRunId || runs[0].run_id;
  select.value = chosenId;
  await renderRunDiagnostics(chosenId);
}

async function renderRunDiagnostics(runId) {
  const res = await fetch(`/api/kf/runs/${runId}`);
  const data = await res.json();
  if (!data.run) return;

  const run = data.run;
  currentDiagRows = data.rows || [];

  const counts = { NORMAL: 0, ANOMALOUS_LATENCY: 0, ANOMALOUS_DESYNC: 0, LATENCY_INDUCED_DESYNC: 0 };
  currentDiagRows.forEach((r) => { counts[r.anomaly_class] = (counts[r.anomaly_class] || 0) + 1; });

  document.getElementById("diag-kpis").innerHTML = `
    <div class="kpi-box"><div class="kpi-label">Evaluated</div><div class="kpi-val">${currentDiagRows.length}</div></div>
    <div class="kpi-box"><div class="kpi-label">Normal</div><div class="kpi-val" style="color:#16a34a;">${counts.NORMAL}</div></div>
    <div class="kpi-box"><div class="kpi-label">Latency Spike</div><div class="kpi-val" style="color:#d97706;">${counts.ANOMALOUS_LATENCY}</div></div>
    <div class="kpi-box"><div class="kpi-label">Pure Desync</div><div class="kpi-val" style="color:#7c3aed;">${counts.ANOMALOUS_DESYNC}</div></div>
    <div class="kpi-box"><div class="kpi-label">Latency + Desync</div><div class="kpi-val" style="color:#dc2626;">${counts.LATENCY_INDUCED_DESYNC}</div></div>
    <div class="kpi-box"><div class="kpi-label">Params (Q / R / τ)</div><div class="kpi-val" style="font-size:0.95rem;">${run.q_var} / ${run.r_var} / ${run.threshold_tau}</div></div>
  `;

  document.getElementById("diag-status").textContent =
    `Displaying Run #${run.run_id} (${run.run_label}) — plots rendered by Julia (Plots.jl).`;

  const ts = Date.now();
  document.getElementById("plot-latency").src    = `/api/kf/plots/${run.run_id}/latency.svg?t=${ts}`;
  document.getElementById("plot-innovation").src = `/api/kf/plots/${run.run_id}/innovation.svg?t=${ts}`;
  document.getElementById("plot-sdi").src        = `/api/kf/plots/${run.run_id}/sdi.svg?t=${ts}`;
  document.getElementById("plots-container").style.display = "flex";

  const dl = document.getElementById("btn-download-report");
  dl.href = `/api/kf/plots/${run.run_id}/combined.png?t=${ts}`;
  dl.style.display = "inline-block";

  renderDiagTable();
}

function renderDiagTable() {
  const anomaliesOnly = document.getElementById("filter-anomalies-only").checked;
  const tbody = document.getElementById("diag-tbody");
  tbody.innerHTML = "";

  const rows = anomaliesOnly
    ? currentDiagRows.filter((r) => r.anomaly_class !== "NORMAL")
    : [...currentDiagRows].reverse();

  rows.slice(0, 150).forEach((r) => {
    const tr = document.createElement("tr");
    tr.innerHTML = `
      <td>${r.tx_id}</td>
      <td>${r.action_type}</td>
      <td>${Number(r.latency_ms).toFixed(3)}</td>
      <td>${Number(r.x_est).toFixed(3)}</td>
      <td>${Number(r.std_innovation_r).toFixed(3)}</td>
      <td>${r.sdi_d}</td>
      <td><span class="cls-badge cls-${r.anomaly_class}">${r.anomaly_class}</span></td>
    `;
    tbody.appendChild(tr);
  });
}

document.getElementById("btn-diag-run").addEventListener("click", async () => {
  const tau = parseFloat(document.getElementById("kf-tau").value) || 3.0;
  const qRaw = document.getElementById("kf-q").value;
  const rRaw = document.getElementById("kf-r").value;

  const payload = {
    threshold_tau: tau,
    run_label: `Dashboard Audit (τ=${tau})`,
    q_var: qRaw ? parseFloat(qRaw) : null,
    r_var: rRaw ? parseFloat(rRaw) : null
  };

  document.getElementById("diag-status").textContent = "Running Julia 1D Kalman Filter & generating plots...";
  const res = await fetch("/api/kf/run", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(payload)
  });
  const data = await res.json();
  if (res.ok) {
    await loadDiagnosticsTab(data.run_id);
  } else {
    document.getElementById("diag-status").textContent = `Error: ${data.error}`;
  }
});

document.getElementById("kf-run-select").addEventListener("change", (e) => {
  renderRunDiagnostics(e.target.value);
});
document.getElementById("filter-anomalies-only").addEventListener("change", renderDiagTable);

const ADMIN_TABS = new Set(["telemetry", "diagnostics"]);
let adminAuth = { authenticated: false, username: null };
let activeTab = "pos";

async function refreshAuthStatus() {
  const res = await fetch("/api/auth/status");
  adminAuth = await res.json();
  const badge = document.getElementById("admin-status-badge");
  const logoutBtn = document.getElementById("btn-admin-logout");

  if (adminAuth.authenticated) {
    badge.textContent = `Admin: ${adminAuth.username}`;
    badge.style.background = "#16a34a";
    logoutBtn.style.display = "inline-block";
  } else {
    badge.textContent = "Admin: Locked";
    badge.style.background = "#334155";
    logoutBtn.style.display = "none";
  }
  updateAdminGateVisibility();
}

function updateAdminGateVisibility() {
  const gate = document.getElementById("admin-login-gate");
  const needsAuth = ADMIN_TABS.has(activeTab) && !adminAuth.authenticated;

  if (needsAuth) {
    document.querySelectorAll(".tab-panel").forEach((p) => p.classList.remove("active"));
    gate.style.display = "block";
  } else {
    gate.style.display = "none";
    document.querySelectorAll(".tab-panel").forEach((p) => p.classList.remove("active"));
    document.getElementById(`tab-${activeTab}`).classList.add("active");
  }
}

document.getElementById("admin-login-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const username = document.getElementById("admin-user").value.trim();
  const password = document.getElementById("admin-pass").value;
  const errEl = document.getElementById("admin-login-error");
  errEl.textContent = "";

  const res = await fetch("/api/auth/login", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ username, password })
  });
  const data = await res.json();

  if (res.ok) {
    document.getElementById("admin-pass").value = "";
    await refreshAuthStatus();
    if (activeTab === "telemetry") loadLogs();
    if (activeTab === "diagnostics") loadDiagnosticsTab();
  } else {
    errEl.textContent = data.error || "Login failed.";
  }
});

document.getElementById("btn-admin-logout").addEventListener("click", async () => {
  await fetch("/api/auth/logout", { method: "POST" });
  await refreshAuthStatus();
});