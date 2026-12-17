(() => {
  "use strict";

  const state = {
    authenticated: false,
    authConfigured: true,
    system: null,
    printers: [],
    jobs: [],
    refreshTimer: null,
  };

  // ------------------------------------------------------------------
  // DOM helpers & API wrapper
  // ------------------------------------------------------------------

  const $ = (id) => document.getElementById(id);

  function showToast(message, type = "info") {
    const container = $("toast-container");
    const el = document.createElement("div");
    el.className = `toast toast-${type}`;
    el.textContent = message;
    container.appendChild(el);
    setTimeout(() => {
      el.remove();
    }, 4000);
  }

  async function api(url, options = {}) {
    const opts = {
      credentials: "same-origin",
      headers: { "Content-Type": "application/json", ...(options.headers || {}) },
      ...options,
    };
    const res = await fetch(url, opts);
    const data = await res.json().catch(() => ({}));
    if (!res.ok) {
      throw new Error(data.error || `HTTP ${res.status}`);
    }
    return data;
  }

  function formatBytes(bytes, decimals = 1) {
    if (!bytes || bytes <= 0) return "0 B";
    const units = ["B", "KB", "MB", "GB", "TB"];
    const idx = Math.min(Math.floor(Math.log(bytes) / Math.log(1024)), units.length - 1);
    return `${(bytes / Math.pow(1024, idx)).toFixed(decimals)} ${units[idx]}`;
  }

  function formatUptime(secs) {
    if (!secs || secs < 0) return "--";
    const d = Math.floor(secs / 86400);
    const h = Math.floor((secs % 86400) / 3600);
    const m = Math.floor((secs % 3600) / 60);
    if (d > 0) return `${d}d ${h}h ${m}m`;
    if (h > 0) return `${h}h ${m}m`;
    return `${m}m`;
  }

  function escapeHtml(str) {
    return String(str ?? "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function barColorClass(pct, baseClass = "") {
    if (pct >= 85) return "progress-bar bar-danger";
    if (pct >= 70) return "progress-bar bar-warn";
    return `progress-bar ${baseClass}`.trim();
  }

  function renderSparkline(svgEl, points, color) {
    if (!svgEl) return;
    if (!points || points.length < 2) {
      svgEl.innerHTML = "";
      return;
    }
    const w = 240;
    const h = 44;
    const step = w / Math.max(points.length - 1, 1);
    const coords = points.map((val, i) => {
      const x = (i * step).toFixed(1);
      const clamped = Math.max(0, Math.min(100, Number(val) || 0));
      const y = (h - (clamped / 100) * (h - 6) - 3).toFixed(1);
      return `${x},${y}`;
    });
    const polyline = coords.join(" ");
    const area = `0,${h} ${polyline} ${w},${h}`;
    svgEl.innerHTML = `
      <polygon points="${area}" fill="${color}" fill-opacity="0.14"></polygon>
      <polyline points="${polyline}" fill="none" stroke="${color}" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"></polyline>
    `;
  }

  // ------------------------------------------------------------------
  // Rendering: System Metrics
  // ------------------------------------------------------------------

  function renderSystem(data) {
    state.system = data;
    const host = data.hostname || "printserver";
    const ip = data.ip_address || window.location.hostname;
    $("host-subtitle").textContent = `${host} · ${ip}`;

    const cupsState = data.services?.cups || "unknown";
    const pill = $("cups-status-pill");
    pill.textContent = `CUPS: ${cupsState}`;
    pill.className = `pill ${cupsState === "active" ? "pill-green" : "pill-danger"}`;

    const cupsLink = $("cups-web-link");
    cupsLink.href = `https://${window.location.hostname}:631/admin`;

    // CPU
    const cpuPct = data.cpu?.percent ?? 0;
    $("cpu-percent").textContent = `${cpuPct.toFixed(1)}%`;
    const cpuBar = $("cpu-bar");
    cpuBar.style.width = `${Math.min(100, cpuPct)}%`;
    cpuBar.className = barColorClass(cpuPct);
    $("cpu-load").textContent = `${data.cpu?.load_1m ?? 0} / ${data.cpu?.load_5m ?? 0} / ${data.cpu?.load_15m ?? 0}`;
    $("cpu-temp").textContent = data.cpu?.temp_c != null ? `${data.cpu.temp_c.toFixed(1)}°C` : "N/A";

    // Memory
    const mem = data.memory || {};
    const memPct = mem.percent ?? 0;
    $("mem-percent").textContent = `${memPct.toFixed(1)}%`;
    const memBar = $("mem-bar");
    memBar.style.width = `${Math.min(100, memPct)}%`;
    memBar.className = barColorClass(memPct, "bar-accent");
    $("mem-detail").textContent = `${formatBytes(mem.used_bytes, 0)} / ${formatBytes(mem.total_bytes, 0)}`;
    $("swap-detail").textContent = mem.swap_total_bytes > 0
      ? `${formatBytes(mem.swap_used_bytes, 0)} / ${formatBytes(mem.swap_total_bytes, 0)}`
      : "Off";

    // Disk & System
    const disk = data.disk || {};
    const diskPct = disk.percent ?? 0;
    $("disk-percent").textContent = `${diskPct.toFixed(1)}%`;
    const diskBar = $("disk-bar");
    diskBar.style.width = `${Math.min(100, diskPct)}%`;
    diskBar.className = barColorClass(diskPct, "bar-green");
    $("disk-detail").textContent = `${formatBytes(disk.used_bytes, 1)} / ${formatBytes(disk.total_bytes, 1)}`;
    $("sys-uptime").textContent = formatUptime(data.uptime_seconds);
    const ver = data.release?.version
      ? `v${data.release.version}${data.release.repo_commit && data.release.repo_commit !== "unknown" ? ` (${data.release.repo_commit})` : ""}`
      : data.platform || "--";
    $("sys-version").textContent = ver;
    const badge = $("app-version");
    if (badge) {
      badge.textContent = data.release?.version ? `v${data.release.version}` : "dev";
      badge.title = ver;
    }

    // Sparklines
    const hist = data.history || [];
    renderSparkline($("cpu-sparkline"), hist.map((h) => h.cpu_percent), "#38bdf8");
    renderSparkline($("mem-sparkline"), hist.map((h) => h.mem_percent), "#a78bfa");

    updateClientSetupUrls();
  }

  // ------------------------------------------------------------------
  // Rendering: Printers & Jobs
  // ------------------------------------------------------------------

  function renderPrinters(printers) {
    state.printers = printers || [];
    const grid = $("printers-grid");
    if (!state.printers.length) {
      grid.innerHTML = `<div class="card empty-state">No printers configured in CUPS yet. Switch to "Install Printer on Pi" to add one.</div>`;
      populateClientQueueSelect();
      return;
    }

    grid.innerHTML = state.printers.map((p) => {
      const stateClass = p.state === "idle" ? "pill-green" : p.state === "printing" ? "pill-blue" : "pill-danger";
      const stateLabel = p.state === "idle" ? "Ready" : p.state === "printing" ? "Printing" : "Paused / Disabled";
      const badges = [
        `<span class="pill ${stateClass}">${stateLabel}</span>`,
        p.is_default ? `<span class="pill pill-blue">Default</span>` : "",
        p.is_raw ? `<span class="pill pill-warn">Raw Queue</span>` : "",
      ].filter(Boolean).join("");

      const toggleAction = p.enabled ? "disable" : "enable";
      const toggleLabel = p.enabled ? "Pause" : "Resume";
      const adminHidden = state.authenticated ? "" : "hidden";

      return `
        <article class="printer-card">
          <div class="printer-head">
            <div>
              <div class="printer-name">${escapeHtml(p.name)}</div>
              <div class="printer-desc">${escapeHtml(p.description)}</div>
            </div>
            <div class="printer-badges">${badges}</div>
          </div>
          <div class="printer-uri">${escapeHtml(p.uri || "No device URI")}</div>
          <div class="printer-status-msg">${escapeHtml(p.status_message || "")}</div>
          <div class="printer-actions admin-only ${adminHidden}">
            <button class="btn btn-ghost btn-xs" data-printer-action="test" data-printer="${escapeHtml(p.name)}">Test Page</button>
            <button class="btn btn-ghost btn-xs" data-printer-action="${toggleAction}" data-printer="${escapeHtml(p.name)}">${toggleLabel}</button>
            ${p.is_default ? "" : `<button class="btn btn-ghost btn-xs" data-printer-action="default" data-printer="${escapeHtml(p.name)}">Set Default</button>`}
            <button class="btn btn-danger btn-xs" data-printer-action="remove" data-printer="${escapeHtml(p.name)}">Remove</button>
          </div>
        </article>
      `;
    }).join("");

    populateClientQueueSelect();
  }

  function renderJobs(jobs) {
    state.jobs = jobs || [];
    const tbody = $("jobs-tbody");
    const adminHidden = state.authenticated ? "" : "hidden";

    if (!state.jobs.length) {
      tbody.innerHTML = `<tr><td colspan="6" class="empty-cell">No active print jobs.</td></tr>`;
      return;
    }

    tbody.innerHTML = state.jobs.map((j) => `
      <tr>
        <td><code>${escapeHtml(j.id)}</code></td>
        <td>${escapeHtml(j.printer)}</td>
        <td>${escapeHtml(j.user)}</td>
        <td>${formatBytes(j.size_bytes, 1)}</td>
        <td>${escapeHtml(j.submitted)}</td>
        <td class="admin-only ${adminHidden}">
          <button class="btn btn-danger btn-xs" data-cancel-job="${escapeHtml(j.id)}">Cancel</button>
        </td>
      </tr>
    `).join("");
  }

  // ------------------------------------------------------------------
  // Auth UI state
  // ------------------------------------------------------------------

  function updateAuthUI() {
    const btn = $("btn-admin-toggle");
    if (state.authenticated) {
      btn.textContent = "🔓 Lock Admin";
      btn.className = "btn btn-ghost btn-sm";
    } else {
      btn.textContent = "🔒 Unlock Admin";
      btn.className = "btn btn-primary btn-sm";
    }

    document.querySelectorAll(".admin-only").forEach((el) => {
      el.classList.toggle("hidden", !state.authenticated);
    });

    $("install-locked-banner").classList.toggle("hidden", state.authenticated);
    $("install-wizard").querySelectorAll("button, input, select").forEach((el) => {
      el.disabled = !state.authenticated;
    });
  }

  function openAuthModal() {
    $("auth-error").classList.add("hidden");
    $("auth-password").value = "";
    if (!state.authConfigured) {
      $("auth-modal-desc").textContent =
        "Admin password is not configured yet on the Pi. Run: sudo python3 /opt/print-server-dashboard/server.py --set-password";
    } else {
      $("auth-modal-desc").textContent =
        "Enter your dashboard admin PIN or password to manage printers and jobs.";
    }
    $("auth-modal").classList.remove("hidden");
    setTimeout(() => $("auth-password").focus(), 30);
  }

  function closeAuthModal() {
    $("auth-modal").classList.add("hidden");
  }

  // ------------------------------------------------------------------
  // Client Setup Hub
  // ------------------------------------------------------------------

  function populateClientQueueSelect() {
    const sel = $("client-queue-select");
    const prev = sel.value;
    const queues = state.printers.length
      ? state.printers.map((p) => p.name)
      : ["HPLaserJetM15a_Raw", "HPLaserJetM15a"];

    sel.innerHTML = queues.map((q) => `<option value="${escapeHtml(q)}">${escapeHtml(q)}</option>`).join("");
    if (prev && queues.includes(prev)) {
      sel.value = prev;
    } else {
      const rawQueue = queues.find((q) => q.toLowerCase().endsWith("_raw"));
      if (rawQueue) sel.value = rawQueue;
    }
    updateClientSetupUrls();
  }

  function updateClientSetupUrls() {
    const queue = $("client-queue-select").value || "HPLaserJetM15a_Raw";
    const scheme = $("client-scheme-select").value || "http";
    const host = window.location.hostname || state.system?.ip_address || "printserver.local";

    const standardQueue = state.printers.find((p) => !p.is_raw)?.name || queue.replace(/_Raw$/i, "") || "HPLaserJetM15a";
    const winUrl = `${scheme}://${host}:631/printers/${queue}`;
    const ippUrl = `ipp://${host}:631/printers/${standardQueue}`;

    $("win-queue-url").textContent = winUrl;
    $("win-ps-cmd").textContent = `powershell -ExecutionPolicy Bypass -File .\\install-${queue}.ps1`;
    $("btn-download-ps1").href = `/api/client-setup/windows-script?queue=${encodeURIComponent(queue)}&scheme=${encodeURIComponent(scheme)}&host=${encodeURIComponent(host)}`;

    $("mac-queue-url").textContent = ippUrl;
    $("linux-lpadmin-cmd").textContent = `sudo lpadmin -p ${standardQueue} -E -v ${ippUrl} -m everywhere`;
    $("mobile-queue-url").textContent = ippUrl;
  }

  // ------------------------------------------------------------------
  // Data fetching
  // ------------------------------------------------------------------

  async function refreshAll() {
    try {
      const [sysData, printersData, jobsData] = await Promise.all([
        api("/api/system"),
        api("/api/printers"),
        api("/api/jobs"),
      ]);
      renderSystem(sysData);
      renderPrinters(printersData.printers);
      renderJobs(jobsData.jobs);
    } catch (err) {
      showToast(`Refresh failed: ${err.message}`, "error");
    }
  }

  async function checkAuthStatus() {
    try {
      const data = await api("/api/auth/status");
      state.authenticated = Boolean(data.authenticated);
      state.authConfigured = Boolean(data.configured);
      updateAuthUI();
    } catch {
      // ignore
    }
  }

  // ------------------------------------------------------------------
  // Event Listeners
  // ------------------------------------------------------------------

  // Main navigation tabs
  document.querySelectorAll(".tab").forEach((tab) => {
    tab.addEventListener("click", () => {
      document.querySelectorAll(".tab").forEach((t) => {
        t.classList.remove("active");
        t.setAttribute("aria-selected", "false");
      });
      document.querySelectorAll(".tab-panel").forEach((p) => p.classList.remove("active"));
      tab.classList.add("active");
      tab.setAttribute("aria-selected", "true");
      $(`tab-${tab.dataset.tab}`).classList.add("active");
    });
  });

  // Client OS tabs
  document.querySelectorAll(".os-tab").forEach((tab) => {
    tab.addEventListener("click", () => {
      document.querySelectorAll(".os-tab").forEach((t) => t.classList.remove("active"));
      document.querySelectorAll(".os-panel").forEach((p) => p.classList.remove("active"));
      tab.classList.add("active");
      $(`os-${tab.dataset.os}`).classList.add("active");
    });
  });

  $("client-queue-select").addEventListener("change", updateClientSetupUrls);
  $("client-scheme-select").addEventListener("change", updateClientSetupUrls);

  // Copy buttons
  document.querySelectorAll(".copy-btn").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const target = $(btn.dataset.copyTarget);
      if (!target) return;
      try {
        await navigator.clipboard.writeText(target.textContent);
        showToast("Copied to clipboard", "success");
      } catch {
        showToast("Could not copy automatically — select and copy manually.", "error");
      }
    });
  });

  // Refresh button
  $("btn-refresh").addEventListener("click", () => refreshAll());

  // Admin toggle / modal
  $("btn-admin-toggle").addEventListener("click", async () => {
    if (state.authenticated) {
      await api("/api/auth/logout", { method: "POST", body: "{}" }).catch(() => {});
      state.authenticated = false;
      updateAuthUI();
      showToast("Admin mode locked", "info");
    } else {
      openAuthModal();
    }
  });

  $("btn-unlock-inline").addEventListener("click", openAuthModal);
  $("btn-close-modal").addEventListener("click", closeAuthModal);
  $("btn-cancel-modal").addEventListener("click", closeAuthModal);
  $("auth-modal-backdrop").addEventListener("click", closeAuthModal);

  $("auth-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    const password = $("auth-password").value;
    $("auth-error").classList.add("hidden");
    try {
      await api("/api/auth/login", {
        method: "POST",
        body: JSON.stringify({ password }),
      });
      state.authenticated = true;
      closeAuthModal();
      updateAuthUI();
      showToast("Admin mode unlocked", "success");
    } catch (err) {
      $("auth-error").textContent = err.message;
      $("auth-error").classList.remove("hidden");
    }
  });

  // Printer card actions (delegated)
  $("printers-grid").addEventListener("click", async (e) => {
    const btn = e.target.closest("[data-printer-action]");
    if (!btn) return;
    const action = btn.dataset.printerAction;
    const name = btn.dataset.printer;

    if (action === "remove" && !confirm(`Remove printer queue "${name}" from CUPS?`)) {
      return;
    }

    btn.disabled = true;
    try {
      let data;
      if (action === "remove") {
        data = await api(`/api/admin/printers/${encodeURIComponent(name)}`, { method: "DELETE" });
      } else {
        data = await api(`/api/admin/printers/${encodeURIComponent(name)}/${action}`, {
          method: "POST",
          body: "{}",
        });
      }
      showToast(data.message || "Action completed", "success");
      await refreshAll();
    } catch (err) {
      showToast(err.message, "error");
    } finally {
      btn.disabled = false;
    }
  });

  // Job cancel actions (delegated)
  $("jobs-tbody").addEventListener("click", async (e) => {
    const btn = e.target.closest("[data-cancel-job]");
    if (!btn) return;
    const jobId = btn.dataset.cancelJob;
    btn.disabled = true;
    try {
      const data = await api(`/api/admin/jobs/${encodeURIComponent(jobId)}`, { method: "DELETE" });
      showToast(data.message || "Job cancelled", "success");
      await refreshAll();
    } catch (err) {
      showToast(err.message, "error");
    } finally {
      btn.disabled = false;
    }
  });

  $("btn-cancel-all").addEventListener("click", async () => {
    if (!confirm("Cancel all active print jobs?")) return;
    try {
      const data = await api("/api/admin/jobs/cancel-all", { method: "POST", body: "{}" });
      showToast(data.message || "All jobs cancelled", "success");
      await refreshAll();
    } catch (err) {
      showToast(err.message, "error");
    }
  });

  // Install Wizard: Scan devices
  $("btn-scan-devices").addEventListener("click", async () => {
    const list = $("devices-list");
    list.innerHTML = `<div class="empty-state">Scanning connected USB &amp; network printers...</div>`;
    try {
      const data = await api("/api/admin/devices");
      const devices = data.devices || [];
      if (!devices.length) {
        list.innerHTML = `<div class="empty-state">No printers detected. Check USB cable and printer power.</div>`;
        return;
      }
      list.innerHTML = devices.map((d) => `
        <div class="list-item" data-pick-uri="${escapeHtml(d.uri)}">
          <div class="list-item-title">${escapeHtml(d.uri)}</div>
          <div class="list-item-sub">
            Type: ${escapeHtml(d.device_class)} · Scheme: ${escapeHtml(d.scheme)}
            ${d.recommended ? `<span class="pill pill-green">Recommended</span>` : ""}
          </div>
          ${d.warning ? `<div class="list-item-warn">⚠ ${escapeHtml(d.warning)}</div>` : ""}
        </div>
      `).join("");
    } catch (err) {
      list.innerHTML = `<div class="empty-state">Scan failed: ${escapeHtml(err.message)}</div>`;
      showToast(err.message, "error");
    }
  });

  $("devices-list").addEventListener("click", (e) => {
    const item = e.target.closest("[data-pick-uri]");
    if (!item) return;
    const uri = item.dataset.pickUri;
    $("inp-printer-uri").value = uri;
    if (!$("inp-printer-name").value) {
      if (uri.toLowerCase().includes("laserjet") && uri.toLowerCase().includes("m14-m17")) {
        $("inp-printer-name").value = "HPLaserJetM15a";
        $("inp-printer-desc").value = "HP LaserJet Pro M15a";
      } else {
        $("inp-printer-name").value = "PiPrinter";
      }
    }
    showToast("Device URI selected", "info");
  });

  // Install Wizard: Driver presets & search
  document.querySelectorAll(".chip[data-driver]").forEach((chip) => {
    chip.addEventListener("click", () => {
      $("inp-printer-model").value = chip.dataset.driver;
      if (chip.dataset.driver === "raw") {
        $("inp-raw-pair").checked = false;
      }
      showToast("Driver selected", "info");
    });
  });

  async function searchDrivers() {
    const q = $("driver-search-input").value.trim();
    const list = $("models-list");
    list.innerHTML = `<div class="empty-state">Searching CUPS drivers...</div>`;
    try {
      const data = await api(`/api/admin/models?q=${encodeURIComponent(q)}`);
      const models = data.models || [];
      if (!models.length) {
        list.innerHTML = `<div class="empty-state">No matching drivers found.</div>`;
        return;
      }
      list.innerHTML = models.map((m) => `
        <div class="list-item" data-pick-model="${escapeHtml(m.model)}">
          <div class="list-item-title">${escapeHtml(m.model)}</div>
          <div class="list-item-sub">${escapeHtml(m.description)}</div>
        </div>
      `).join("");
    } catch (err) {
      list.innerHTML = `<div class="empty-state">Search failed: ${escapeHtml(err.message)}</div>`;
      showToast(err.message, "error");
    }
  }

  $("btn-search-drivers").addEventListener("click", searchDrivers);
  $("driver-search-input").addEventListener("keydown", (e) => {
    if (e.key === "Enter") {
      e.preventDefault();
      searchDrivers();
    }
  });

  $("models-list").addEventListener("click", (e) => {
    const item = e.target.closest("[data-pick-model]");
    if (!item) return;
    $("inp-printer-model").value = item.dataset.pickModel;
    showToast("Driver selected", "info");
  });

  // Install Wizard: Submit form
  $("add-printer-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    const btn = $("btn-install-printer");
    btn.disabled = true;
    try {
      const payload = {
        name: $("inp-printer-name").value.trim(),
        description: $("inp-printer-desc").value.trim(),
        uri: $("inp-printer-uri").value.trim(),
        model: $("inp-printer-model").value.trim(),
        shared: $("inp-shared").checked,
        set_default: $("inp-default").checked,
        create_raw_pair: $("inp-raw-pair").checked,
      };
      const data = await api("/api/admin/printers", {
        method: "POST",
        body: JSON.stringify(payload),
      });
      showToast(data.message || "Printer installed!", "success");
      await refreshAll();
    } catch (err) {
      showToast(err.message, "error");
    } finally {
      btn.disabled = false;
    }
  });

  // ------------------------------------------------------------------
  // Bootstrap
  // ------------------------------------------------------------------

  checkAuthStatus();
  refreshAll();
  state.refreshTimer = setInterval(() => {
    if (!document.hidden) {
      refreshAll();
    }
  }, 3000);
})();
