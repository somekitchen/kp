const viewMeta = {
  overview: "概览",
  deploy: "部署节点",
  nodes: "节点管理",
  export: "配置导出",
  logs: "运行日志",
  settings: "系统设置",
};

const exportData = {
  list: {
    title: "节点列表预览",
    filename: "nodes.list",
    content: `vless://7f6d92c0-5db4-4d20-9c26-2f4ecab9a112@x.example.com:443?encryption=mlkem768x25519plus...&security=tls&sni=x.example.com&type=xhttp&mode=packet-up#XHTTP-EXAMPLE
vless://a8c13b56-8e02-47c1-bda3-efc178b39b71@r.example.com:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=r.example.com&type=tcp#REALITY-EXAMPLE
anytls://example-password@a.example.com:443?security=tls&sni=a.example.com&fp=chrome#ANYTLS-EXAMPLE`,
  },
  clash: {
    title: "Clash / Mihomo 预览",
    filename: "clash.yaml",
    content: `proxies:
  - name: XHTTP-EXAMPLE
    type: vless
    server: x.example.com
    port: 443
    uuid: 7f6d92c0-5db4-4d20-9c26-2f4ecab9a112
    tls: true
    network: xhttp
    xhttp-opts:
      path: /7c91dd58d8f8/
      mode: packet-up
  - name: REALITY-EXAMPLE
    type: vless
    server: r.example.com
    port: 443
    uuid: a8c13b56-8e02-47c1-bda3-efc178b39b71
    flow: xtls-rprx-vision
    reality-opts:
      public-key: example-public-key
      short-id: a7e9210c`,
  },
  surge: {
    title: "Surge 预览",
    filename: "surge.conf",
    content: `XHTTP-EXAMPLE = vless, x.example.com, 443, username=7f6d92c0-5db4-4d20-9c26-2f4ecab9a112, tls=true, sni=x.example.com, xhttp=true, xhttp-path=/7c91dd58d8f8/
REALITY-EXAMPLE = vless, r.example.com, 443, username=a8c13b56-8e02-47c1-bda3-efc178b39b71, flow=xtls-rprx-vision, reality-public-key=example-public-key
ANYTLS-EXAMPLE = anytls, a.example.com, 443, password=example-password, sni=a.example.com`,
  },
  json: {
    title: "JSON 预览",
    filename: "nodes.json",
    content: `{
  "generated_at": "2026-12-03T13:28:00Z",
  "xhttp": {
    "name": "XHTTP-EXAMPLE",
    "protocol": "xhttp",
    "domain": "x.example.com",
    "port": 443,
    "uuid": "7f6d92c0-5db4-4d20-9c26-2f4ecab9a112",
    "path": "/7c91dd58d8f8/"
  },
  "reality": {
    "name": "REALITY-EXAMPLE",
    "protocol": "reality",
    "domain": "r.example.com",
    "port": 443
  },
  "anytls": {
    "name": "ANYTLS-EXAMPLE",
    "protocol": "anytls",
    "domain": "a.example.com",
    "port": 443
  }
}`,
  },
};

const selectedProtocols = new Set(["xhttp", "xhttp-reality", "reality", "anytls"]);
let deployTimers = [];
let toastTimer;
let currentExport = "list";
let secretsVisible = false;
let demoMode = false;
let csrfToken = "";
let currentJobId = "";
let currentJobSuccess = false;
let currentJobOffset = 0;
let jobPollTimer = null;

const $ = (selector, root = document) => root.querySelector(selector);
const $$ = (selector, root = document) => [...root.querySelectorAll(selector)];

function showToast(message) {
  $("#toastText").textContent = message;
  $("#toast").classList.add("show");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => $("#toast").classList.remove("show"), 2400);
}

function escapeHtml(value) {
  return String(value ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#039;");
}

async function apiRequest(path, options = {}) {
  const request = { credentials: "same-origin", ...options };
  request.headers = { Accept: "application/json", ...(options.headers || {}) };
  if (request.body && typeof request.body !== "string") {
    request.headers["Content-Type"] = "application/json";
    request.body = JSON.stringify(request.body);
  }
  if (csrfToken && (request.method || "GET").toUpperCase() !== "GET") {
    request.headers["X-CSRF-Token"] = csrfToken;
  }
  const response = await fetch(path, request);
  let payload = {};
  try {
    payload = await response.json();
  } catch {
    payload = {};
  }
  if (response.status === 401 && path !== "/api/login") {
    showLogin();
  }
  if (!response.ok) {
    throw new Error(payload.error || `请求失败（HTTP ${response.status}）`);
  }
  return payload;
}

function showLogin(message = "") {
  $("#loginScreen").classList.add("open");
  $("#loginScreen").setAttribute("aria-hidden", "false");
  $("#loginError").textContent = message;
  setTimeout(() => $("#loginUsername").focus(), 80);
}

function hideLogin() {
  $("#loginScreen").classList.remove("open");
  $("#loginScreen").setAttribute("aria-hidden", "true");
  $("#loginError").textContent = "";
}

function serviceLabel(id, state) {
  const element = $(`#${id}`);
  if (!element) return;
  const active = state === "active";
  element.className = `status-pill ${active ? "success" : "neutral"}`;
  element.innerHTML = `<i></i>${active ? "运行中" : state === "failed" ? "异常" : "未运行"}`;
}

function formatCertificateDays(value) {
  if (!value) return "未部署";
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return "未知";
  const days = Math.max(0, Math.ceil((date.getTime() - Date.now()) / 86400000));
  return `${days} 天`;
}

function renderNodes(nodes) {
  const rows = $("#overviewNodeRows");
  if (!rows) return;
  if (!nodes.length) {
    rows.innerHTML = '<tr><td colspan="6"><div class="empty-state">尚未部署节点。前往“部署节点”创建第一个节点。</div></td></tr>';
  } else {
    rows.innerHTML = nodes.map((node) => {
      const protocol = escapeHtml(node.protocol);
      const uri = escapeHtml(node.uri || "");
      const active = node.status === "running";
      const isSnell = node.protocol === "snell";
      return `
        <tr>
          <td><div class="node-name"><span class="protocol-symbol sm ${protocol}">${protocol.slice(0, 1).toUpperCase()}</span><span><strong>${escapeHtml(node.name)}</strong><small>${escapeHtml(node.flow || node.path || (isSnell ? "v" + (node.version || 5) : node.protocol))}</small></span></div></td>
          <td><span class="tag">${protocol.toUpperCase()}</span></td>
          <td><code>${escapeHtml(node.domain)}:${node.port || 443}</code></td>
          <td><span class="status-inline" style="color:${active ? "#158d77" : "#9a7a35"}"><i></i>${active ? "运行中" : "已停止"}</span></td>
          <td><span class="cert-days">${escapeHtml(isSnell ? "不需要" : formatCertificateDays(node.cert_expires))}</span></td>
          <td><div class="row-actions"><button class="icon-button copy-node" data-copy="${uri}" aria-label="${isSnell ? "复制配置" : "复制 URI"}"><svg class="icon"><use href="#i-copy"/></svg></button><button class="icon-button" aria-label="下载配置"><svg class="icon"><use href="#i-download"/></svg></button></div></td>
        </tr>`;
    }).join("");
  }

  const inventory = $("#nodeInventoryGrid");
  if (!inventory) return;
  if (!nodes.length) {
    inventory.innerHTML = '<div class="empty-state">尚未部署节点</div>';
    return;
  }
  inventory.innerHTML = nodes.map((node) => {
    const protocol = escapeHtml(node.protocol);
    const credential = escapeHtml(node.credential || "");
    const uri = escapeHtml(node.uri || "");
    const active = node.status === "running";
    const isSnell = node.protocol === "snell";
    const supportsMode = node.protocol === "xhttp" || node.protocol === "xhttp-reality";
    const mode = node.mode || "packet-up";
    const credentialLabel = node.credential_type === "psk" ? "PSK" : node.credential_type === "password" ? "密码" : "UUID";
    const details = isSnell
      ? [
          ["服务器", node.domain],
          ["公网端口", node.port || 6160],
          ["协议版本", `v${node.version || 5}`],
          ["传输", "TCP + UDP"],
          [credentialLabel, null],
        ]
      : [
          ["域名", node.domain],
          ["公网端口", node.port || 443],
          ["内部端口", node.internal_port ? `127.0.0.1:${node.internal_port}` : "-"],
          [credentialLabel, null],
          [node.flow ? "Flow" : "路径", node.flow || node.path || "-"],
          ["证书", formatCertificateDays(node.cert_expires)],
        ];
    const modeRow = supportsMode
      ? `<div><small>上行模式</small><select class="mode-switch" data-mode-protocol="${protocol}" aria-label="切换上行模式">${["packet-up", "stream-up", "auto"]
          .map((option) => `<option value="${option}"${option === mode ? " selected" : ""}>${option}</option>`)
          .join("")}</select></div>`
      : "";
    return `
      <article class="node-detail-card">
        <div class="node-detail-head"><span class="protocol-symbol ${protocol}">${protocol.slice(0, 1).toUpperCase()}</span><div><span class="tag">${protocol.toUpperCase()}</span><h2>${escapeHtml(node.name)}</h2></div><span class="status-pill ${active ? "success" : "neutral"}"><i></i>${active ? "运行中" : "已停止"}</span></div>
        <div class="node-detail-body">${details.map(([label, value]) => `<div><small>${escapeHtml(label)}</small>${value === null ? `<strong class="secret" data-secret="${credential}">••••••••••••••••</strong>` : `<strong>${escapeHtml(value)}</strong>`}</div>`).join("")}${modeRow}</div>
        <div class="node-detail-actions"><button class="button secondary small copy-node" data-copy="${uri}"><svg class="icon"><use href="#i-copy"/></svg>${isSnell ? "复制配置" : "复制 URI"}</button><button class="button secondary small"><svg class="icon"><use href="#i-download"/></svg>下载 YAML</button></div>
      </article>`;
  }).join("");
  if (secretsVisible) {
    $$(".secret").forEach((item) => { item.textContent = item.dataset.secret; });
  }
}

async function loadDashboard() {
  if (demoMode) return;
  try {
    const status = await apiRequest("/api/status");
    serviceLabel("nginxStatus", status.services?.nginx || "unknown");
    serviceLabel("xrayStatus", status.services?.xray || "unknown");
    serviceLabel("singboxStatus", status.services?.singbox || "unknown");
    const nodes = status.nodes || [];
    renderNodes(nodes);
    $("#navNodeCount").textContent = String(nodes.length);
    const serviceValues = [status.services?.nginx, status.services?.xray, status.services?.singbox];
    const activeServices = serviceValues.filter((value) => value === "active").length;
    $("#serviceHealthCount").textContent = `${activeServices} / 3`;
    $("#serviceHealthBar").style.width = `${Math.round((activeServices / 3) * 100)}%`;
    $("#serviceHealthText").textContent = activeServices === 3 ? "所有核心服务运行正常" : "存在未运行的核心服务";
    $("#certbotStatus").textContent = status.services?.certbot === "active" ? "运行中" : "未运行";
    $("#certbotStatus").classList.toggle("success-text", status.services?.certbot === "active");
    if (!nodes.length) {
      $("#overviewTitle").textContent = "等待部署第一个节点";
      $("#overviewSubtitle").textContent = "面板已就绪。选择协议并提交部署任务即可开始。";
    } else if (activeServices < 3) {
      $("#overviewTitle").textContent = "部分服务需要检查";
      $("#overviewSubtitle").textContent = "节点配置已加载，但至少一个核心服务当前未运行。";
    } else {
      $("#overviewTitle").textContent = "代理栈运行正常";
      $("#overviewSubtitle").textContent = "节点、证书和入口服务均处于预期状态。";
    }
    const certificates = nodes.map((node) => node.cert_expires).filter(Boolean);
    $("#certificateDays").textContent = certificates.length ? formatCertificateDays(certificates[0]) : "未部署";
    $("#certificateSummary").textContent = `${certificates.length} 张证书 · ${certificates.length ? "状态正常" : "等待部署"}`;
    $("#bbrStatus").textContent = status.bbr === "bbr" ? "已启用" : status.bbr || "未知";
    $("#settingsBbrStatus").textContent = status.bbr || "未知";
    $("#systemOs").textContent = status.system?.os || "未知";
    const diskPercent = Number(status.system?.disk_percent);
    const memoryPercent = Number(status.system?.memory_percent);
    $("#diskPercent").textContent = Number.isFinite(diskPercent) ? `${diskPercent}%` : "-";
    $("#memoryPercent").textContent = Number.isFinite(memoryPercent) ? `${memoryPercent}%` : "-";
    $("#diskProgress").style.width = `${Number.isFinite(diskPercent) ? diskPercent : 0}%`;
    $("#memoryProgress").style.width = `${Number.isFinite(memoryPercent) ? memoryPercent : 0}%`;
    $("#panelAccessMode").textContent = status.panel?.tls_mode === "nginx" ? "HTTPS" : status.panel?.host === "0.0.0.0" ? "公网 HTTP" : "SSH 隧道";
  } catch (error) {
    if (error.message.includes("未登录")) showLogin(error.message);
  }
}

async function loadJobs() {
  if (demoMode) return;
  try {
    const result = await apiRequest("/api/jobs");
    const consoleElement = $("#logConsole");
    const jobs = result.jobs || [];
    if (!jobs.length) {
      consoleElement.innerHTML = '<div class="log-line"><time>--:--:--</time><span class="source system">system</span><p>暂无任务日志</p></div>';
      return;
    }
    const lines = [];
    for (const job of jobs.slice(0, 5)) {
      const detail = await apiRequest(`/api/jobs/${job.id}?offset=0`);
      (detail.logs || []).slice(-12).forEach((line) => {
        lines.push(`<div class="log-line"><time>${escapeHtml((job.created_at || "").slice(11, 19))}</time><span class="source system">${escapeHtml(job.name)}</span><p>${escapeHtml(line)}</p></div>`);
      });
    }
    consoleElement.innerHTML = lines.join("");
    consoleElement.scrollTop = consoleElement.scrollHeight;
  } catch (error) {
    showToast(error.message);
  }
}

function closeSidebar() {
  $("#sidebar").classList.remove("open");
  $("#sidebarBackdrop").classList.remove("open");
}

function navigate(view) {
  const target = $(`.view[data-view="${view}"]`);
  if (!target) return;
  $$(".view").forEach((item) => item.classList.toggle("active", item === target));
  $$(".nav-item").forEach((item) => item.classList.toggle("active", item.dataset.nav === view));
  $("#breadcrumbCurrent").textContent = viewMeta[view] || "概览";
  closeSidebar();
  window.scrollTo({ top: 0, behavior: "smooth" });
}

function updateClock() {
  $("#liveClock").textContent = new Intl.DateTimeFormat("zh-CN", {
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
    hour12: false,
  }).format(new Date());
}

function syncProtocolSelection() {
  const count = selectedProtocols.size;
  $("#selectionCount").textContent = `${count} 个协议`;
  $$(".protocol-select").forEach((card) => {
    card.classList.toggle("selected", selectedProtocols.has(card.dataset.protocol));
  });
  $$(".protocol-field").forEach((field) => {
    field.classList.toggle("hidden", !selectedProtocols.has(field.dataset.field));
  });
}

function configureQuickProtocol(protocol) {
  selectedProtocols.clear();
  selectedProtocols.add(protocol);
  syncProtocolSelection();
  navigate("deploy");
  showToast(`已选择 ${protocol.toUpperCase()}，请确认域名配置`);
}

async function copyText(text) {
  try {
    await navigator.clipboard.writeText(text);
  } catch {
    const area = document.createElement("textarea");
    area.value = text;
    area.style.position = "fixed";
    area.style.opacity = "0";
    document.body.appendChild(area);
    area.select();
    document.execCommand("copy");
    area.remove();
  }
  showToast("已复制到剪贴板");
}

function clearDeployTimers() {
  deployTimers.forEach((timer) => clearTimeout(timer));
  deployTimers = [];
}

function taskTimestamp() {
  return new Intl.DateTimeFormat("zh-CN", {
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
    hour12: false,
  }).format(new Date());
}

function appendTaskLog(message, done = false) {
  const line = document.createElement("p");
  line.textContent = `[${taskTimestamp()}] ${done ? "✓ " : ""}${message}`;
  $("#taskLog").appendChild(line);
  $("#taskLog").scrollTop = $("#taskLog").scrollHeight;
}

function setTaskStep(index, state) {
  const steps = $$(".task-step");
  steps.forEach((step, stepIndex) => {
    step.classList.remove("active", "done");
    const label = $("em", step);
    if (stepIndex < index || state === "complete") {
      step.classList.add("done");
      label.textContent = "完成";
    } else if (stepIndex === index && state === "active") {
      step.classList.add("active");
      label.textContent = "进行中";
    } else {
      label.textContent = "等待";
    }
  });
}

function openTaskModal(title, subtitle) {
  clearInterval(jobPollTimer);
  currentJobOffset = 0;
  currentJobSuccess = false;
  $("#taskTitle").textContent = title;
  $("#taskSubtitle").textContent = subtitle;
  $("#taskProgressBar").style.width = "4%";
  $("#taskLog").innerHTML = "";
  $("#taskDoneButton").disabled = true;
  $("#taskDoneButton").textContent = "完成";
  $("#taskStatusIcon").innerHTML = '<svg class="icon"><use href="#i-rocket"/></svg>';
  setTaskStep(0, "active");
  $("#deployModal").classList.add("open");
  $("#deployModal").setAttribute("aria-hidden", "false");
}

function jobProgressStep(progress) {
  if (progress >= 100) return 5;
  if (progress >= 80) return 4;
  if (progress >= 60) return 3;
  if (progress >= 35) return 2;
  if (progress >= 15) return 1;
  return 0;
}

async function pollJob(jobId) {
  try {
    const job = await apiRequest(`/api/jobs/${jobId}?offset=${currentJobOffset}`);
    (job.logs || []).forEach((line) => appendTaskLog(line));
    currentJobOffset = job.next_offset || currentJobOffset;
    const progress = Math.max(4, Number(job.progress || 0));
    $("#taskProgressBar").style.width = `${progress}%`;
    const step = jobProgressStep(progress);
    setTaskStep(Math.min(step, 4), job.status === "success" ? "complete" : "active");
    if (job.status === "success" || job.status === "failed") {
      clearInterval(jobPollTimer);
      jobPollTimer = null;
      currentJobSuccess = job.status === "success";
      $("#taskStatusIcon").innerHTML = currentJobSuccess
        ? '<svg class="icon"><use href="#i-check"/></svg>'
        : '<svg class="icon"><use href="#i-warning"/></svg>';
      $("#taskTitle").textContent = currentJobSuccess ? "任务已完成" : "任务执行失败";
      $("#taskSubtitle").textContent = job.conclusion || (currentJobSuccess ? "操作已完成。" : "请查看下方日志。") ;
      $("#taskDoneButton").disabled = false;
      $("#taskDoneButton").textContent = currentJobSuccess ? "查看结果" : "关闭";
      if (currentJobSuccess) {
        showToast("任务执行成功");
        loadDashboard();
      } else {
        showToast("任务执行失败，请查看日志");
      }
    }
  } catch (error) {
    clearInterval(jobPollTimer);
    jobPollTimer = null;
    appendTaskLog(`无法获取任务状态：${error.message}`);
    $("#taskDoneButton").disabled = false;
    $("#taskDoneButton").textContent = "关闭";
  }
}

function monitorJob(jobId) {
  currentJobId = jobId;
  currentJobOffset = 0;
  clearInterval(jobPollTimer);
  pollJob(jobId);
  jobPollTimer = setInterval(() => pollJob(jobId), 1200);
}

async function startDeployment() {
  if (!selectedProtocols.size) {
    showToast("请至少选择一种协议");
    return;
  }
  const protocols = [...selectedProtocols].map((item) => item.toUpperCase()).join(" + ");

  if (!demoMode) {
    const domains = {};
    for (const protocol of selectedProtocols) {
      const field = $(`.protocol-field[data-field="${protocol}"] input`);
      domains[protocol] = field ? field.value.trim() : "";
    }
    openTaskModal(`正在部署 ${selectedProtocols.size} 个节点`, `协议：${protocols}。任务已提交到服务器。`);
    appendTaskLog("正在提交部署任务");
    try {
      const result = await apiRequest("/api/deploy", {
        method: "POST",
        body: {
          protocols: [...selectedProtocols],
          domains,
          email: $("#deployEmail") ? $("#deployEmail").value.trim() : "",
          site_profile: $("#siteProfile") ? $("#siteProfile").value : "",
          vless_encryption: $("#vlessEncryption").checked ? "1" : "0",
          vless_auth: "mlkem",
          xhttp_mode: $("#xhttpMode") ? $("#xhttpMode").value : "packet-up",
          xhttp_reality_mode: $("#xhttpRealityMode") ? $("#xhttpRealityMode").value : "packet-up",
        },
      });
      appendTaskLog(`任务已创建：${result.job_id}`);
      monitorJob(result.job_id);
    } catch (error) {
      appendTaskLog(`部署请求失败：${error.message}`);
      $("#taskTitle").textContent = "部署请求失败";
      $("#taskDoneButton").disabled = false;
      $("#taskDoneButton").textContent = "关闭";
    }
    return;
  }

  clearDeployTimers();
  openTaskModal(`正在部署 ${selectedProtocols.size} 个节点`, `协议：${protocols}。当前为静态演示模式。`);
  appendTaskLog("开始演示部署任务，正在验证 Debian 环境与网络配置");

  const milestones = [
    { delay: 1400, step: 1, progress: 20, message: "环境检查通过，开始安装系统依赖" },
    { delay: 3100, step: 2, progress: 43, message: "依赖安装完成，正在申请 Let's Encrypt 证书" },
    { delay: 5400, step: 3, progress: 66, message: "证书签发成功，正在生成 Nginx、Xray 与 sing-box 配置" },
    { delay: 7600, step: 4, progress: 87, message: "配置校验通过，正在启动核心服务" },
    { delay: 9600, step: 5, progress: 100, message: "部署完成，所有服务健康检查通过", complete: true },
  ];

  milestones.forEach((milestone) => {
    const timer = setTimeout(() => {
      $("#taskProgressBar").style.width = `${milestone.progress}%`;
      appendTaskLog(milestone.message, milestone.complete);
      setTaskStep(milestone.step, milestone.complete ? "complete" : "active");
      if (milestone.complete) {
        $("#taskTitle").textContent = "部署已完成";
        $("#taskSubtitle").textContent = "3 个节点均正常运行，客户端配置已生成。";
        $("#taskStatusIcon").innerHTML = '<svg class="icon"><use href="#i-check"/></svg>';
        $("#taskDoneButton").disabled = false;
        $("#taskDoneButton").textContent = "查看节点";
        showToast("模拟部署完成，3 个节点已就绪");
      }
    }, milestone.delay);
    deployTimers.push(timer);
  });
}

function closeDeployModal() {
  $("#deployModal").classList.remove("open");
  $("#deployModal").setAttribute("aria-hidden", "true");
}

async function switchXhttpMode(protocol, mode) {
  if (demoMode) {
    showToast("演示模式：未切换上行模式");
    return;
  }
  try {
    const result = await apiRequest("/api/xhttp-mode", { method: "POST", body: { protocol, mode } });
    openTaskModal(`正在切换 ${protocol.toUpperCase()} 上行模式`, `目标模式：${mode}。切换会重启 Xray 并重写客户端配置。`);
    monitorJob(result.job_id);
  } catch (error) {
    showToast(error.message);
    loadDashboard();
  }
}

async function updateExportPreview(format) {
  currentExport = format;
  const data = exportData[format];
  $("#exportPreviewTitle").textContent = data.title;
  $$(".export-card").forEach((card) => card.classList.toggle("active", card.dataset.export === format));
  if (demoMode) {
    $("#exportPreview code").textContent = data.content;
    return;
  }
  $("#exportPreview code").textContent = "正在从服务器生成配置...";
  try {
    const result = await apiRequest("/api/export", {
      method: "POST",
      body: { format },
    });
    data.content = result.content || "";
    data.filename = result.filename || data.filename;
    $("#exportPreview code").textContent = data.content;
  } catch (error) {
    $("#exportPreview code").textContent = `导出失败：${error.message}`;
  }
}

function downloadExport() {
  const data = exportData[currentExport];
  const blob = new Blob([data.content + "\n"], { type: "text/plain;charset=utf-8" });
  const url = URL.createObjectURL(blob);
  const anchor = document.createElement("a");
  anchor.href = url;
  anchor.download = data.filename;
  anchor.click();
  URL.revokeObjectURL(url);
  showToast(`已下载 ${data.filename}`);
}

function toggleSecrets() {
  secretsVisible = !secretsVisible;
  $$(".secret").forEach((item) => {
    item.textContent = secretsVisible ? item.dataset.secret : "••••••••••••••••";
  });
  const button = $("#toggleSecrets");
  button.innerHTML = secretsVisible
    ? '<svg class="icon"><use href="#i-lock"/></svg>隐藏凭据'
    : '<svg class="icon"><use href="#i-eye"/></svg>显示凭据';
  showToast(secretsVisible ? "已显示敏感凭据" : "已隐藏敏感凭据");
}

function refreshLogs() {
  if (!demoMode) {
    loadJobs();
    showToast("日志已刷新");
    return;
  }
  const consoleElement = $("#logConsole");
  const messages = [
    ["system", "doctor", "Periodic health check started"],
    ["nginx", "nginx", "stream configuration reloaded without downtime"],
    ["xray", "xray", "Xray inbound health probe succeeded"],
    ["cert", "certbot", "Certbot timer scheduled for next renewal window"],
  ];
  messages.forEach(([source, label, message], index) => {
    const timer = setTimeout(() => {
      const line = document.createElement("div");
      line.className = "log-line";
      line.innerHTML = `<time>${taskTimestamp()}</time><span class="source ${source}">${label}</span><p>${message}</p>`;
      consoleElement.appendChild(line);
      consoleElement.scrollTop = consoleElement.scrollHeight;
    }, index * 260);
    deployTimers.push(timer);
  });
  showToast("日志已刷新");
}

$$("[data-nav]").forEach((button) => {
  button.addEventListener("click", (event) => {
    event.preventDefault();
    navigate(button.dataset.nav);
  });
});

$$("[data-quick-protocol]").forEach((button) => {
  button.addEventListener("click", () => configureQuickProtocol(button.dataset.quickProtocol));
});

$$(".protocol-select").forEach((button) => {
  button.addEventListener("click", () => {
    const protocol = button.dataset.protocol;
    if (selectedProtocols.has(protocol)) selectedProtocols.delete(protocol);
    else selectedProtocols.add(protocol);
    syncProtocolSelection();
  });
});

$$(".export-card").forEach((button) => {
  button.addEventListener("click", () => updateExportPreview(button.dataset.export));
});

$("#startDeploy").addEventListener("click", startDeployment);
$("#closeDeployModal").addEventListener("click", closeDeployModal);
$("#taskCloseButton").addEventListener("click", closeDeployModal);
$("#taskDoneButton").addEventListener("click", () => {
  const success = currentJobSuccess;
  closeDeployModal();
  if (success) navigate("nodes");
});
$("#deployModal").addEventListener("click", (event) => {
  if (event.target === $("#deployModal")) closeDeployModal();
});
$("#toggleSecrets").addEventListener("click", toggleSecrets);
$("#copyPreview").addEventListener("click", () => copyText(exportData[currentExport].content));
$("#downloadPreview").addEventListener("click", downloadExport);
$("#refreshLogs").addEventListener("click", refreshLogs);
$("#clearLogs").addEventListener("click", () => {
  $("#logConsole").innerHTML = "";
  showToast("日志视图已清空");
});
$("#runDoctor").addEventListener("click", async () => {
  if (demoMode) {
    showToast("演示模式：诊断已启动");
    return;
  }
  openTaskModal("正在运行健康检查", "检查 Nginx、Xray、sing-box、证书与端口状态。");
  try {
    const result = await apiRequest("/api/doctor", { method: "POST", body: {} });
    monitorJob(result.job_id);
  } catch (error) {
    appendTaskLog(`诊断请求失败：${error.message}`);
    $("#taskDoneButton").disabled = false;
    $("#taskDoneButton").textContent = "关闭";
  }
});

$("#enableBbrButton").addEventListener("click", async () => {
  if (demoMode) {
    showToast("演示模式：自适应 BBR 调优已应用");
    return;
  }
  openTaskModal("正在执行自适应 BBR 调优", "将检测 CPU、内存、带宽与 RTT，再计算并应用 TCP 参数。");
  try {
    const result = await apiRequest("/api/bbr/enable", { method: "POST", body: {} });
    monitorJob(result.job_id);
  } catch (error) {
    appendTaskLog(`BBR 调优请求失败：${error.message}`);
    $("#taskDoneButton").disabled = false;
    $("#taskDoneButton").textContent = "关闭";
  }
});

$("#uninstallAllButton").addEventListener("click", async () => {
  if (demoMode) {
    showToast("演示模式：未执行卸载");
    return;
  }
  const confirmed = window.confirm("确认卸载全部代理节点？证书和静态站默认保留。Web 管理面板不会受到影响。");
  if (!confirmed) return;
  openTaskModal("正在卸载全部节点", "该操作会停止代理服务并删除节点配置。");
  try {
    const result = await apiRequest("/api/uninstall", {
      method: "POST",
      body: { target: "all" },
    });
    monitorJob(result.job_id);
  } catch (error) {
    appendTaskLog(`卸载请求失败：${error.message}`);
    $("#taskDoneButton").disabled = false;
    $("#taskDoneButton").textContent = "关闭";
  }
});
$("#securityDetails").addEventListener("click", () => {
  showToast("安全策略：独立用户、0600 凭据、服务沙箱均已启用");
});
$("#mobileMenu").addEventListener("click", () => {
  $("#sidebar").classList.add("open");
  $("#sidebarBackdrop").classList.add("open");
});
$("#sidebarClose").addEventListener("click", closeSidebar);
$("#sidebarBackdrop").addEventListener("click", closeSidebar);

document.addEventListener("click", (event) => {
  const button = event.target.closest(".copy-node");
  if (button) copyText(button.dataset.copy || "");
});

document.addEventListener("change", (event) => {
  const select = event.target.closest(".mode-switch");
  if (select) switchXhttpMode(select.dataset.modeProtocol, select.value);
});

$("#loginForm").addEventListener("submit", async (event) => {
  event.preventDefault();
  const submit = $("#loginSubmit");
  submit.disabled = true;
  $("#loginError").textContent = "";
  try {
    const response = await fetch("/api/login", {
      method: "POST",
      credentials: "same-origin",
      headers: { "Content-Type": "application/json", Accept: "application/json" },
      body: JSON.stringify({
        username: $("#loginUsername").value.trim(),
        password: $("#loginPassword").value,
      }),
    });
    const data = await response.json().catch(() => ({}));
    if (!response.ok) throw new Error(data.error || "登录失败");
    csrfToken = data.csrf;
    $("#currentUsername").textContent = data.username || $("#loginUsername").value.trim();
    $("#loginPassword").value = "";
    hideLogin();
    await Promise.all([loadDashboard(), loadJobs(), updateExportPreview("list")]);
  } catch (error) {
    $("#loginError").textContent = error.message;
  } finally {
    submit.disabled = false;
  }
});

$("#logoutButton").addEventListener("click", async () => {
  if (!demoMode) {
    try {
      await apiRequest("/api/logout", { method: "POST", body: {} });
    } catch (error) {
      console.warn(error);
    }
  }
  csrfToken = "";
  showLogin();
});

document.addEventListener("keydown", (event) => {
  if (event.key === "Escape") {
    closeDeployModal();
    closeSidebar();
  }
});

async function initializeApp() {
  updateClock();
  setInterval(updateClock, 1000);
  syncProtocolSelection();
  try {
    const response = await fetch("/api/session", { credentials: "same-origin", headers: { Accept: "application/json" } });
    if (response.status === 404) {
      demoMode = true;
      hideLogin();
      updateExportPreview("list");
      return;
    }
    const data = await response.json().catch(() => ({}));
    if (!response.ok) {
      showLogin();
      return;
    }
    csrfToken = data.csrf;
    $("#currentUsername").textContent = data.username || "admin";
    hideLogin();
    await Promise.all([loadDashboard(), loadJobs(), updateExportPreview("list")]);
  } catch {
    showLogin("无法连接 kp-web 服务");
  }
}

initializeApp();
