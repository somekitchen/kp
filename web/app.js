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

const selectedProtocols = new Set(["xhttp", "reality", "anytls"]);
let deployTimers = [];
let toastTimer;
let currentExport = "list";
let secretsVisible = false;

const $ = (selector, root = document) => root.querySelector(selector);
const $$ = (selector, root = document) => [...root.querySelectorAll(selector)];

function showToast(message) {
  $("#toastText").textContent = message;
  $("#toast").classList.add("show");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => $("#toast").classList.remove("show"), 2400);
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
  line.innerHTML = `<span style="color:#64768c">[${taskTimestamp()}]</span> ${done ? '<span class="ok">✓</span> ' : ""}${message}`;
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

function startDeployment() {
  if (!selectedProtocols.size) {
    showToast("请至少选择一种协议");
    return;
  }

  clearDeployTimers();
  const protocols = [...selectedProtocols].map((item) => item.toUpperCase()).join(" + ");
  $("#taskTitle").textContent = `正在部署 ${selectedProtocols.size} 个节点`;
  $("#taskSubtitle").textContent = `协议：${protocols}。页面可关闭，模拟任务会在后台继续。`;
  $("#taskProgressBar").style.width = "4%";
  $("#taskLog").innerHTML = "";
  $("#taskDoneButton").disabled = true;
  $("#taskDoneButton").textContent = "完成";
  setTaskStep(0, "active");
  $("#deployModal").classList.add("open");
  $("#deployModal").setAttribute("aria-hidden", "false");
  appendTaskLog("开始部署任务，正在验证 Debian 环境与网络配置");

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

function updateExportPreview(format) {
  currentExport = format;
  const data = exportData[format];
  $("#exportPreviewTitle").textContent = data.title;
  $("#exportPreview code").textContent = data.content;
  $$(".export-card").forEach((card) => card.classList.toggle("active", card.dataset.export === format));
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

$$(".copy-node").forEach((button) => {
  button.addEventListener("click", () => copyText(button.dataset.copy));
});

$$(".export-card").forEach((button) => {
  button.addEventListener("click", () => updateExportPreview(button.dataset.export));
});

$("#startDeploy").addEventListener("click", startDeployment);
$("#closeDeployModal").addEventListener("click", closeDeployModal);
$("#taskCloseButton").addEventListener("click", closeDeployModal);
$("#taskDoneButton").addEventListener("click", () => {
  closeDeployModal();
  navigate("nodes");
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
$("#runDoctor").addEventListener("click", () => {
  showToast("诊断已启动：Nginx、Xray、sing-box 检查中");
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

document.addEventListener("keydown", (event) => {
  if (event.key === "Escape") {
    closeDeployModal();
    closeSidebar();
  }
});

updateClock();
setInterval(updateClock, 1000);
syncProtocolSelection();
updateExportPreview("list");
