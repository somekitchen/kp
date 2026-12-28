#!/usr/bin/env bash
# Domain-specific decoy-site renderer for the Nginx proxy stack.

static_site_hash() {
  printf '%s' "$1" | cksum | awk '{print $1}'
}

static_site_profile_names() {
  printf '%s\n' auto studio software notes advisory products docs
}

static_site_profile_theme() {
  case "$1" in
    auto) printf '' ;;
    studio) printf '0' ;;
    software) printf '1' ;;
    notes) printf '2' ;;
    advisory) printf '3' ;;
    products) printf '4' ;;
    docs) printf '5' ;;
    *) return 1 ;;
  esac
}

validate_static_site_profile() {
  static_site_profile_theme "$1" >/dev/null
}

static_site_profile_label() {
  case "$1" in
    auto) printf '自动（新节点随机，已有节点沿用）' ;;
    studio) printf '设计 / 开发工作室' ;;
    software) printf '软件产品 / SaaS' ;;
    notes) printf '技术博客 / 工作笔记' ;;
    advisory) printf '技术咨询 / 顾问' ;;
    products) printf '独立产品公司' ;;
    docs) printf '产品文档 / 技术支持' ;;
    *) printf '%s' "$1" ;;
  esac
}

install_static_site_source() {
  local source_root="$1"
  local domain="$2"
  local destination="$3"
  local source="${source_root}/${domain}"

  [[ -d "${source}" ]] || die "STATIC_SITE_SOURCE_ROOT 中找不到域名目录：${source}"
  [[ -f "${source}/index.html" ]] || die "自定义静态站缺少 index.html：${source}"

  cp -a -- "${source}/." "${destination}/"
  info "已使用自定义静态站 ${source}"
}

clear_static_site_root() {
  local root="$1"
  [[ "${root}" == "${WEB_ROOT%/}/"* ]] || die "拒绝清理非法静态站路径：${root}"
  find "${root}" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
}

render_standard_header() {
  cat <<HTML
  <header class="site-header container">
    <a class="brand" href="/"><span class="brand-mark">${initial}</span><span>${brand}</span></a>
    <nav class="nav" aria-label="Primary">
      <a href="/#${anchor}">${nav_primary}</a>
      <a href="${nav_extra_href}">${nav_extra_label}</a>
      <a href="/about/">${nav_secondary}</a>
      <a href="/contact/">${nav_contact}</a>
    </nav>
  </header>
HTML
}

render_standard_footer() {
  cat <<HTML
  <footer class="site-footer">
    <div class="container footer-inner">
      <span>&copy; ${year} ${brand}</span>
      <span>${footer_note}</span>
    </div>
  </footer>
HTML
}

render_site_css() {
  cat <<CSS
:root{--bg:${color_bg};--ink:${color_ink};--muted:${color_muted};--accent:${color_accent};--accent-2:${color_accent2};--surface:${color_surface};--line:${color_line};--radius:${radius};--max:${max_width}px;--font:${font_family}}
*{box-sizing:border-box}html{scroll-behavior:smooth}body{margin:0;background:var(--bg);color:var(--ink);font-family:var(--font);line-height:1.6;-webkit-font-smoothing:antialiased}
a{color:inherit;text-decoration-thickness:.08em;text-underline-offset:.18em}img,svg{max-width:100%}.container{width:min(var(--max),calc(100% - 48px));margin-inline:auto}
.site-header{display:flex;align-items:center;justify-content:space-between;gap:28px;padding:26px 0;border-bottom:1px solid var(--line)}
.brand{display:inline-flex;align-items:center;gap:10px;font-weight:750;letter-spacing:.02em;text-decoration:none}.brand-mark{display:grid;place-items:center;width:30px;height:30px;border-radius:calc(var(--radius) * 1.4);background:var(--accent);color:var(--surface);font-size:13px}
.nav{display:flex;gap:22px;font-size:14px;color:var(--muted)}.nav a{text-decoration:none}.nav a:hover{color:var(--ink)}
.hero{padding:clamp(72px,10vw,130px) 0 84px}.eyebrow{margin:0 0 16px;color:var(--accent);font-size:12px;font-weight:800;letter-spacing:.15em;text-transform:uppercase}
h1,h2,h3{line-height:1.08;letter-spacing:-.035em}h1{max-width:900px;margin:0 0 26px;font-size:clamp(44px,7vw,88px);font-weight:720}h2{margin:0;font-size:clamp(28px,4vw,48px)}h3{margin:0;font-size:22px}
.lede{max-width:680px;margin:0;color:var(--muted);font-size:clamp(18px,2vw,21px)}.actions{display:flex;flex-wrap:wrap;gap:12px;margin-top:30px}.button{display:inline-flex;align-items:center;justify-content:center;min-height:44px;padding:0 18px;border:1px solid var(--accent);border-radius:var(--radius);background:var(--accent);color:var(--surface);font-weight:650;text-decoration:none}.button.secondary{border-color:var(--line);background:transparent;color:var(--ink)}
.section{padding:72px 0;border-top:1px solid var(--line)}.section-head{display:flex;align-items:end;justify-content:space-between;gap:30px;margin-bottom:34px}.section-head p{max-width:500px;margin:0;color:var(--muted)}
.cards{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:16px}.card{min-height:220px;padding:26px;border:1px solid var(--line);border-radius:var(--radius);background:var(--surface)}.card .index{display:block;margin-bottom:54px;color:var(--accent);font-size:12px;font-weight:800;letter-spacing:.12em}.card p,.feature p{color:var(--muted)}
.split{display:grid;grid-template-columns:.9fr 1.1fr;gap:clamp(36px,7vw,96px);align-items:start}.split p{margin:0 0 18px;color:var(--muted);font-size:17px}.contact-line{font-weight:650}.contact-line a{color:var(--accent)}
.hero-product{display:grid;grid-template-columns:1.05fr .95fr;gap:clamp(36px,7vw,92px);align-items:center;padding:clamp(72px,9vw,118px) 0}.panel{padding:26px;border:1px solid var(--line);border-radius:calc(var(--radius) * 1.5);background:var(--surface);box-shadow:0 18px 60px color-mix(in srgb,var(--ink) 10%,transparent)}
.metrics{display:grid;grid-template-columns:repeat(2,1fr);gap:12px}.metric{padding:20px;border:1px solid var(--line);border-radius:var(--radius);background:var(--bg)}.metric strong{display:block;font-size:28px;line-height:1}.metric span{display:block;margin-top:8px;color:var(--muted);font-size:13px}
.feature-grid{display:grid;grid-template-columns:repeat(3,1fr);gap:26px}.feature{padding-top:18px;border-top:2px solid var(--accent)}
.cta-band{margin:18px 0 84px;padding:44px;border-radius:calc(var(--radius) * 1.5);background:var(--accent);color:var(--surface)}.cta-band p{max-width:620px;color:inherit;opacity:.82}.cta-band .button{border-color:var(--surface);background:var(--surface);color:var(--accent)}
.shell{display:grid;grid-template-columns:300px minmax(0,1fr);min-height:100vh}.sidebar{position:sticky;top:0;height:100vh;padding:34px;border-right:1px solid var(--line);background:var(--surface)}.sidebar .brand{margin-bottom:52px}.side-nav{display:grid;gap:12px;color:var(--muted)}.side-nav a{text-decoration:none}.content{padding:clamp(34px,6vw,84px)}.content .hero{padding-top:30px}.stream{display:grid;border-top:1px solid var(--line)}.stream .card{display:grid;grid-template-columns:60px 1fr;gap:20px;min-height:0;border:0;border-bottom:1px solid var(--line);border-radius:0;background:transparent;padding:24px 0}.stream .index{margin:0}.stream .card h3{font-size:24px}.stream p{margin:7px 0 0}
.inner-page .site-header{margin-bottom:0}.inner{max-width:820px;padding:84px 0 110px}.inner h1{margin-bottom:26px}.inner p{color:var(--muted);font-size:18px}.inner .detail-box{display:grid;gap:10px;margin-top:34px;padding:24px;border:1px solid var(--line);border-radius:var(--radius);background:var(--surface)}
.inner ul.detail-list{margin:26px 0 30px;padding-left:1.2em;color:var(--muted);font-size:17px}.inner ul.detail-list li{margin:10px 0}
.site-footer{border-top:1px solid var(--line)}.footer-inner{display:flex;justify-content:space-between;gap:24px;padding:24px 0 34px;color:var(--muted);font-size:13px}.layout-2 .site-footer{border:0}.layout-2 .footer-inner{padding-inline:0}
.error-page{min-height:100vh;display:grid;place-items:center}.error-shell{width:min(760px,calc(100% - 48px));padding:64px 0;border-block:1px solid var(--line)}.error-shell h1{font-size:clamp(42px,7vw,76px);margin-bottom:18px}.error-shell p{max-width:560px;color:var(--muted);font-size:18px}
@media(max-width:900px){.hero-product,.split{grid-template-columns:1fr}.cards,.feature-grid{grid-template-columns:1fr}.shell{display:block}.sidebar{position:static;height:auto;border-right:0;border-bottom:1px solid var(--line)}.content{padding-inline:24px}.stream .card{grid-template-columns:1fr}.nav{display:none}}
@media(max-width:600px){.container{width:min(var(--max),calc(100% - 32px))}.site-header{padding-block:20px}.hero{padding:62px 0}.cta-band{padding:28px}.footer-inner{display:grid}.section{padding:54px 0}}
CSS
}

render_home_start() {
  cat <<HTML
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="description" content="${meta_description}">
  <title>${brand} | ${footer_note}</title>
  <link rel="icon" href="/favicon.svg" type="image/svg+xml">
  <link rel="stylesheet" href="/assets/site.css">
</head>
<body class="layout-${layout}">
HTML
}

render_editorial_home() {
  render_home_start
  render_standard_header
  cat <<HTML
  <main>
    <section class="hero container">
      <p class="eyebrow">${eyebrow}</p>
      <h1>${headline}</h1>
      <p class="lede">${intro}</p>
      <div class="actions"><a class="button" href="/#${anchor}">${nav_primary}</a><a class="button secondary" href="/about/">${nav_secondary}</a></div>
    </section>
    <section class="section container" id="${anchor}">
      <div class="section-head"><h2>${section_title}</h2><p>${section_intro}</p></div>
      <div class="cards">
        <article class="card"><span class="index">01</span><h3>${card1_title}</h3><p>${card1_text}</p></article>
        <article class="card"><span class="index">02</span><h3>${card2_title}</h3><p>${card2_text}</p></article>
        <article class="card"><span class="index">03</span><h3>${card3_title}</h3><p>${card3_text}</p></article>
      </div>
    </section>
    <section class="section container split">
      <h2>${about_title}</h2>
      <div><p>${about_text}</p><p class="contact-line">${contact_text} <a href="mailto:${email}">${email}</a></p></div>
    </section>
  </main>
HTML
  render_standard_footer
  printf '</body>\n</html>\n'
}

render_product_home() {
  render_home_start
  render_standard_header
  cat <<HTML
  <main>
    <section class="hero-product container">
      <div><p class="eyebrow">${eyebrow}</p><h1>${headline}</h1><p class="lede">${intro}</p><div class="actions"><a class="button" href="/contact/">${nav_contact}</a><a class="button secondary" href="/#${anchor}">${nav_primary}</a></div></div>
      <div class="panel"><div class="metrics"><div class="metric"><strong>${metric1}</strong><span>${metric1_label}</span></div><div class="metric"><strong>${metric2}</strong><span>${metric2_label}</span></div><div class="metric"><strong>${metric3}</strong><span>${metric3_label}</span></div><div class="metric"><strong>${metric4}</strong><span>${metric4_label}</span></div></div></div>
    </section>
    <section class="section container" id="${anchor}">
      <div class="section-head"><h2>${section_title}</h2><p>${section_intro}</p></div>
      <div class="feature-grid">
        <article class="feature"><h3>${card1_title}</h3><p>${card1_text}</p></article>
        <article class="feature"><h3>${card2_title}</h3><p>${card2_text}</p></article>
        <article class="feature"><h3>${card3_title}</h3><p>${card3_text}</p></article>
      </div>
    </section>
    <section class="cta-band container"><h2>${about_title}</h2><p>${about_text}</p><div class="actions"><a class="button" href="mailto:${email}">${contact_text}</a></div></section>
  </main>
HTML
  render_standard_footer
  printf '</body>\n</html>\n'
}

render_minimal_home() {
  render_home_start
  cat <<HTML
  <div class="shell">
    <aside class="sidebar">
      <a class="brand" href="/"><span class="brand-mark">${initial}</span><span>${brand}</span></a>
      <nav class="side-nav" aria-label="Primary"><a href="/#${anchor}">${nav_primary}</a><a href="${nav_extra_href}">${nav_extra_label}</a><a href="/about/">${nav_secondary}</a><a href="/contact/">${nav_contact}</a></nav>
    </aside>
    <main class="content">
      <section class="hero"><p class="eyebrow">${eyebrow}</p><h1>${headline}</h1><p class="lede">${intro}</p></section>
      <section class="section" id="${anchor}">
        <div class="section-head"><h2>${section_title}</h2><p>${section_intro}</p></div>
        <div class="stream">
          <article class="card"><span class="index">01</span><div><h3>${card1_title}</h3><p>${card1_text}</p></div></article>
          <article class="card"><span class="index">02</span><div><h3>${card2_title}</h3><p>${card2_text}</p></div></article>
          <article class="card"><span class="index">03</span><div><h3>${card3_title}</h3><p>${card3_text}</p></div></article>
        </div>
      </section>
      <section class="section split"><h2>${about_title}</h2><div><p>${about_text}</p><p class="contact-line">${contact_text} <a href="mailto:${email}">${email}</a></p></div></section>
      <footer class="site-footer"><div class="footer-inner"><span>&copy; ${year} ${brand}</span><span>${footer_note}</span></div></footer>
    </main>
  </div>
HTML
  printf '</body>\n</html>\n'
}

render_inner_page() {
  local target="$1"
  local title="$2"
  local body_text="$3"
  local extra_text="$4"
  local show_contact="${5:-0}"
  {
    cat <<HTML
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="description" content="${meta_description}">
  <title>${title} - ${brand}</title>
  <link rel="icon" href="/favicon.svg" type="image/svg+xml">
  <link rel="stylesheet" href="/assets/site.css">
</head>
<body class="layout-${layout} inner-page">
HTML
    render_standard_header
    cat <<HTML
  <main class="container inner">
    <p class="eyebrow">${brand}</p>
    <h1>${title}</h1>
    <p>${body_text}</p>
    <p>${extra_text}</p>
HTML
    if [[ "${show_contact}" == "1" ]]; then
      cat <<HTML
    <div class="detail-box"><strong>Email</strong><a href="mailto:${email}">${email}</a></div>
HTML
    fi
    cat <<HTML
  </main>
HTML
    render_standard_footer
    cat <<HTML
</body>
</html>
HTML
  } >"${target}"
}

render_extra_page() {
  local target="$1"
  local title="$2"
  local intro="$3"
  local extra="$4"
  shift 4
  local item
  {
    cat <<HTML
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="description" content="${meta_description}">
  <title>${title} - ${brand}</title>
  <link rel="icon" href="/favicon.svg" type="image/svg+xml">
  <link rel="stylesheet" href="/assets/site.css">
</head>
<body class="layout-${layout} inner-page">
HTML
    render_standard_header
    cat <<HTML
  <main class="container inner">
    <p class="eyebrow">${brand}</p>
    <h1>${title}</h1>
    <p>${intro}</p>
    <p>${extra}</p>
    <ul class="detail-list">
HTML
    for item in "$@"; do
      printf '      <li>%s</li>\n' "${item}"
    done
    cat <<HTML
    </ul>
    <div class="actions"><a class="button" href="/contact/">${nav_contact}</a></div>
  </main>
HTML
    render_standard_footer
    cat <<HTML
</body>
</html>
HTML
  } >"${target}"
}

render_favicon() {
  local target="$1"
  case "${icon_shape}" in
    0)
      cat >"${target}" <<SVG
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><rect width="64" height="64" rx="${icon_radius}" fill="${color_accent}"/><text x="32" y="43" text-anchor="middle" font-family="Arial,sans-serif" font-size="30" font-weight="700" fill="${color_surface}">${initial}</text></svg>
SVG
      ;;
    1)
      cat >"${target}" <<SVG
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><circle cx="32" cy="32" r="30" fill="${color_accent2}"/><path d="M18 38c8-18 20-20 28-12-8 1-15 6-18 15z" fill="${color_surface}"/></svg>
SVG
      ;;
    *)
      cat >"${target}" <<SVG
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><path d="M32 3 61 32 32 61 3 32Z" fill="${color_accent}"/><circle cx="32" cy="32" r="12" fill="${color_surface}"/></svg>
SVG
      ;;
  esac
}

ensure_static_site() {
  local domain="$1"
  local variant="$2"
  local profile="${3:-auto}"
  local force_rewrite="${4:-${FORCE_SITE_REWRITE}}"
  local root="${WEB_ROOT}/${domain}"
  local brand initial year email seed site_hash theme layout palette fixed_theme
  local color_bg color_ink color_muted color_accent color_accent2 color_surface color_line
  local radius max_width font_family icon_shape icon_radius
  local eyebrow headline intro anchor nav_primary nav_secondary nav_contact meta_description
  local nav_extra_href nav_extra_label page_extra_path page_extra_title page_extra_intro page_extra_extra
  local page_extra_item1 page_extra_item2 page_extra_item3 page_extra_item4
  local section_title section_intro card1_title card1_text card2_title card2_text card3_title card3_text
  local about_title about_text contact_text footer_note email_local
  local metric1 metric1_label metric2 metric2_label metric3 metric3_label metric4 metric4_label
  local page_about_body page_about_extra page_contact_body page_contact_extra
  local not_found_title not_found_text

  if ! validate_static_site_profile "${profile}"; then
    die "未知的静态站点类型：${profile}（可选：$(static_site_profile_names | paste -sd '|' -)）"
  fi
  fixed_theme="$(static_site_profile_theme "${profile}")"

  brand="$(site_brand "${domain}")"
  initial="${brand:0:1}"
  year="$(date +%Y)"

  if [[ -f "${root}/index.html" && "${force_rewrite}" != "1" ]]; then
    info "复用 ${domain} 的静态站"
    return
  fi

  if [[ -d "${root}" && "${force_rewrite}" == "1" && -n "${BACKUP_DIR}" ]]; then
    cp -a "${root}" "${BACKUP_DIR}/site-${domain}" 2>/dev/null || true
  fi

  install -d -m 0755 "${root}"
  clear_static_site_root "${root}"

  if [[ -n "${STATIC_SITE_SOURCE_ROOT:-}" ]]; then
    install_static_site_source "${STATIC_SITE_SOURCE_ROOT}" "${domain}" "${root}"
    chmod 0755 "${root}"
    find "${root}" -type d -exec chmod 0755 {} +
    find "${root}" -type f -exec chmod 0644 {} +
    return
  fi

  if [[ -n "${STATIC_SITE_SEED:-}" ]]; then
    seed="${STATIC_SITE_SEED}"
  elif [[ -r /dev/urandom ]]; then
    seed="$(od -An -N4 -tu4 /dev/urandom | tr -d '[:space:]')"
  else
    seed="$(date +%s)-$$"
  fi
  site_hash="$(static_site_hash "${domain}|${variant}|${seed}")"
  if [[ -n "${fixed_theme}" ]]; then
    theme="${fixed_theme}"
  else
    theme=$((site_hash % 6))
  fi
  layout=$(((site_hash / 7) % 3))
  palette=$(((site_hash / 13) % 6))
  icon_shape=$(((site_hash / 17) % 3))
  icon_radius=$((6 + (site_hash / 19) % 18))

  email_local="hello"
  anchor="work"
  nav_primary="Work"
  nav_secondary="About"
  nav_contact="Contact"
  meta_description="${brand} works with teams on clear, useful digital products."
  eyebrow="Independent practice"
  headline="Clear thinking for complex digital products."
  intro="We help teams turn early ideas into focused products with thoughtful strategy, design, and implementation."
  section_title="What we do"
  section_intro="A focused set of services for teams that value clarity and dependable delivery."
  card1_title="Product direction"
  card1_text="Framing the problem, choosing what matters, and setting a practical path forward."
  card2_title="Interface design"
  card2_text="Structured visual systems and interaction patterns built around real use."
  card3_title="Engineering"
  card3_text="Reliable implementation with enough documentation to keep momentum after launch."
  about_title="Small team. Direct collaboration."
  about_text="We work with founders and product teams from early definition through release. Every engagement is led by the people doing the work."
  contact_text="Start a conversation:"
  footer_note="Design and engineering"
  metric1="12"; metric1_label="years of practice"
  metric2="40+"; metric2_label="products shipped"
  metric3="3"; metric3_label="core disciplines"
  metric4="1"; metric4_label="direct team"
  page_about_body="The practice is built around a simple idea: the people making decisions should stay close to the work."
  page_about_extra="We keep teams small, communicate directly, and leave behind systems that are understandable by the next person."
  page_contact_body="Tell us what you are building, where the current friction is, and what a useful outcome would look like."
  page_contact_extra="A short note is enough to start."
  not_found_title="That page is not here."
  not_found_text="The address may have changed, or the page may no longer be available."
  nav_extra_href="/services/"
  nav_extra_label="Services"
  page_extra_path="services"
  page_extra_title="Services"
  page_extra_intro="A clear set of services for teams that need product direction and dependable delivery."
  page_extra_extra="Every engagement is led by the people doing the work, with direct communication from the first conversation to handover."
  page_extra_item1="Product discovery — framing the problem and choosing what matters."
  page_extra_item2="Interface design — structured visual systems built around real use."
  page_extra_item3="Implementation — reliable delivery with enough documentation to keep momentum."
  page_extra_item4="Handover — clear decisions and reusable foundations for the next team."

  case "${theme}" in
    1)
      email_local="hello"; anchor="product"; nav_primary="Product"; nav_secondary="Company"; nav_contact="Contact"
      meta_description="${brand} builds focused software for teams that need to move with less friction."
      eyebrow="Software for focused teams"
      headline="Tools that remove friction from everyday work."
      intro="A calm, dependable workspace for planning, sharing context, and finishing the work that matters."
      section_title="Built around the work"
      section_intro="Less configuration, fewer dashboards, and a clearer path from decision to delivery."
      card1_title="One shared view"; card1_text="Keep plans, decisions, and ownership in a place everyone can understand."
      card2_title="Quiet automation"; card2_text="Remove repetitive coordination without hiding what the system is doing."
      card3_title="Useful history"; card3_text="Make past decisions easy to find and reuse when the team changes."
      about_title="A smaller tool for a clearer day."
      about_text="We design software for teams that prefer a focused workflow over an expanding stack of disconnected tools."
      contact_text="Talk to us:"
      footer_note="Software and operations"
      metric1="99.9"; metric1_label="target uptime"
      metric2="<80ms"; metric2_label="median response"
      metric3="24/7"; metric3_label="system monitoring"
      metric4="0"; metric4_label="unnecessary steps"
      page_about_body="${brand} is a small software company interested in tools that make work easier to understand."
      page_about_extra="Our focus is on durable products, clear interfaces, and systems that remain useful as teams grow."
      page_contact_body="Share a little about your team and the workflow you want to improve."
      page_contact_extra="We reply to relevant product and support questions directly."
      not_found_title="We could not find that page."
      not_found_text="The link may be old, or the page may have moved. The rest of the site is still available."
      nav_extra_href="/features/"
      nav_extra_label="Features"
      page_extra_path="features"
      page_extra_title="Features"
      page_extra_intro="A closer look at the parts of the workspace that keep a team moving."
      page_extra_extra="Every feature is designed to be discovered in the flow of work, without a separate setup project."
      page_extra_item1="Shared plans — goals, decisions, and owners stay in one place."
      page_extra_item2="Quiet automation — routine updates happen without hiding what changed."
      page_extra_item3="Useful history — search past decisions and carry context into new work."
      page_extra_item4="Clear exports — take your plans and notes with you in open formats."
      ;;
    2)
      email_local="editors"; anchor="notes"; nav_primary="Notes"; nav_secondary="About"; nav_contact="Contact"
      meta_description="${brand} publishes working notes on software, systems, and durable digital practice."
      eyebrow="Working notes"
      headline="Notes on software, systems, and the work around them."
      intro="Short observations from building, operating, and maintaining software in environments where reliability matters."
      section_title="Recent themes"
      section_intro="Practical notes rather than announcements. Topics that keep returning during real projects."
      card1_title="Operational foundations"; card1_text="Deployment, observability, recovery, and the quiet systems behind everyday work."
      card2_title="How teams work"; card2_text="Small process changes that make technical decisions clearer and collaboration calmer."
      card3_title="Tools in practice"; card3_text="Software evaluated by whether it reduces friction without hiding important details."
      about_title="A running notebook."
      about_text="${brand} collects lessons from building and maintaining digital systems. The emphasis is on things that remain useful after the launch."
      contact_text="Questions or corrections:"
      footer_note="Independent field notes"
      metric1="${year}"; metric1_label="active journal"
      metric2="3"; metric2_label="broad themes"
      metric3="1"; metric3_label="editor"
      metric4="∞"; metric4_label="open questions"
      page_about_body="${brand} is an independent publication about the craft of building durable digital systems."
      page_about_extra="The notes are written from direct project experience and revised when practice changes."
      page_contact_body="For corrections, topic suggestions, or a specific question, send a short note."
      page_contact_extra="Clear context is more useful than a long introduction."
      not_found_title="This note does not exist."
      not_found_text="The address may be incomplete, or the item may have been removed from the archive."
      nav_extra_href="/archive/"
      nav_extra_label="Archive"
      page_extra_path="archive"
      page_extra_title="Archive"
      page_extra_intro="An index of working notes, grouped by the themes that keep returning."
      page_extra_extra="Each note is short, practical, and written after a real project rather than from a template."
      page_extra_item1="Operational foundations — deployment, observability, and recovery."
      page_extra_item2="How teams work — decisions, ownership, and calmer collaboration."
      page_extra_item3="Tools in practice — software judged by the friction it removes."
      page_extra_item4="Field notes — lessons captured while a problem is still fresh."
      ;;
    3)
      email_local="contact"; anchor="services"; nav_primary="Services"; nav_secondary="Approach"; nav_contact="Contact"
      meta_description="${brand} provides practical guidance for technical teams and product organisations."
      eyebrow="Technical advisory"
      headline="Practical guidance for teams making difficult technical decisions."
      intro="Short engagements for architecture, delivery, reliability, and the organisational choices around them."
      section_title="Where we help"
      section_intro="Focused work with clear boundaries, direct communication, and outcomes that stay with the team."
      card1_title="Architecture review"; card1_text="Find the real constraints, simplify the system, and leave a decision record the team can use."
      card2_title="Delivery recovery"; card2_text="Unblock a project with careful sequencing, visible risk, and fewer competing priorities."
      card3_title="Operating practice"; card3_text="Build the small habits and guardrails that keep systems reliable after handover."
      about_title="Experience without unnecessary ceremony."
      about_text="Engagements are built around the problem in front of the team, not a fixed delivery script. The goal is useful change that lasts."
      contact_text="Discuss an engagement:"
      footer_note="Technical advisory"
      metric1="1:1"; metric1_label="direct access"
      metric2="2-6"; metric2_label="week engagements"
      metric3="100%"; metric3_label="written outcomes"
      metric4="0"; metric4_label="hidden retainers"
      page_about_body="The practice focuses on technical decisions that materially affect delivery, reliability, and team confidence."
      page_about_extra="Work is scoped around a concrete question or outcome, with a written summary at the end."
      page_contact_body="Describe the decision, constraint, or delivery problem you need help with."
      page_contact_extra="Include the current state and the outcome you are trying to reach."
      not_found_title="The requested page is unavailable."
      not_found_text="The address may be incorrect, or the page may have been retired."
      nav_extra_href="/engagements/"
      nav_extra_label="Engagements"
      page_extra_path="engagements"
      page_extra_title="Engagements"
      page_extra_intro="Typical ways a short engagement can help a team regain clarity."
      page_extra_extra="Work is scoped around a concrete decision or delivery problem, with a written outcome at the end."
      page_extra_item1="Architecture review — map constraints and simplify the system."
      page_extra_item2="Delivery recovery — sequence work, surface risk, and reduce competing priorities."
      page_extra_item3="Operating practice — build habits and guardrails that last after handover."
      page_extra_item4="Decision record — leave a clear written trail the team can reuse."
      ;;
    4)
      email_local="info"; anchor="products"; nav_primary="Products"; nav_secondary="About"; nav_contact="Contact"
      meta_description="${brand} makes small, dependable products for everyday work."
      eyebrow="Independent product company"
      headline="Small products, carefully made."
      intro="We build focused tools for communication, planning, and the everyday details that are easy to overlook."
      section_title="Our product approach"
      section_intro="Useful defaults, visible behaviour, and interfaces that do not demand constant attention."
      card1_title="Designed to be understood"; card1_text="Interfaces that explain themselves without a manual or a long onboarding sequence."
      card2_title="Built for repetition"; card2_text="Reliable behaviour over time, including the boring details that matter every day."
      card3_title="Easy to leave"; card3_text="Clear exports and open formats, so your work is never trapped in a single product."
      about_title="A company for the long run."
      about_text="${brand} is independent and deliberately small. We prefer durable products, sustainable pacing, and direct relationships with the people who use our work."
      contact_text="Send a note:"
      footer_note="Independent product company"
      metric1="2018"; metric1_label="first release"
      metric2="5"; metric2_label="active products"
      metric3="2"; metric3_label="person team"
      metric4="100%"; metric4_label="independent"
      page_about_body="${brand} is an independent company building practical software for small teams and individual professionals."
      page_about_extra="Products are developed slowly, supported directly, and kept intentionally focused."
      page_contact_body="Questions about a product, licensing, or support are welcome."
      page_contact_extra="Include the product name and a little context so the right person can respond."
      not_found_title="This page could not be found."
      not_found_text="Check the address, or return to the homepage to continue browsing."
      nav_extra_href="/catalog/"
      nav_extra_label="Catalog"
      page_extra_path="catalog"
      page_extra_title="Catalog"
      page_extra_intro="A small catalog of tools for communication, planning, and everyday work."
      page_extra_extra="Products are developed slowly, supported directly, and kept intentionally focused."
      page_extra_item1="Planning workspace — a shared view of plans, decisions, and ownership."
      page_extra_item2="Team notes — a quiet place for context that should not get lost."
      page_extra_item3="Status pages — simple, dependable updates for the people who rely on you."
      page_extra_item4="Export tools — move your data into open formats whenever you need."
      ;;
    5)
      email_local="support"; anchor="docs"; nav_primary="Documentation"; nav_secondary="About"; nav_contact="Support"
      meta_description="${brand} provides practical documentation, examples, and support for its software."
      eyebrow="Documentation"
      headline="Answers when you need them, without the hunt."
      intro="Clear guides, practical examples, and reference material for people using and maintaining the software."
      section_title="Browse by task"
      section_intro="Start with the job you need to complete, then follow the links into the deeper reference."
      card1_title="Getting started"; card1_text="Installation, first configuration, and the shortest path to a working setup."
      card2_title="Common workflows"; card2_text="Step-by-step examples for the tasks people perform most often."
      card3_title="Reference"; card3_text="Configuration options, limits, and behaviour explained in plain language."
      about_title="Documentation as part of the product."
      about_text="Good documentation reduces uncertainty. We keep guidance close to the product and update it when behaviour changes."
      contact_text="Still stuck? Contact support:"
      footer_note="Documentation and support"
      metric1="3"; metric1_label="guide levels"
      metric2="7d"; metric2_label="review cycle"
      metric3="1"; metric3_label="support inbox"
      metric4="24h"; metric4_label="target response"
      page_about_body="${brand} maintains practical documentation and support material for its software products."
      page_about_extra="The goal is to help people solve common problems independently and understand what the system is doing."
      page_contact_body="For support, include the version, platform, and steps that led to the problem."
      page_contact_extra="Screenshots are useful, but text logs and exact messages are usually better."
      not_found_title="The document could not be found."
      not_found_text="The page may have moved, or the link may point to an older version."
      nav_extra_href="/guides/"
      nav_extra_label="Guides"
      page_extra_path="guides"
      page_extra_title="Guides"
      page_extra_intro="Practical walkthroughs for getting set up and handling common tasks."
      page_extra_extra="The guides assume no prior knowledge and link to the reference when a detail matters."
      page_extra_item1="Installation and first configuration — get to a working setup quickly."
      page_extra_item2="Common workflows — step-by-step examples for everyday tasks."
      page_extra_item3="Configuration reference — options, limits, and behaviour in plain language."
      page_extra_item4="Troubleshooting — check the usual causes before opening a support request."
      ;;
  esac

  email="${email_local}@${domain}"

  case "${palette}" in
    0) color_bg="#f5f1e8"; color_ink="#1c1b18"; color_muted="#676259"; color_accent="#2e5d4c"; color_accent2="#c06442"; color_surface="#fffaf0"; color_line="#d8cfc1"; radius="2px"; max_width="1120"; font_family='ui-sans-serif,-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif' ;;
    1) color_bg="#f2f4f5"; color_ink="#162027"; color_muted="#5f6a70"; color_accent="#245b78"; color_accent2="#9b5b36"; color_surface="#ffffff"; color_line="#d5dde1"; radius="6px"; max_width="1080"; font_family='system-ui,-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif' ;;
    2) color_bg="#121416"; color_ink="#f2f0ea"; color_muted="#a7a39a"; color_accent="#d6b35b"; color_accent2="#7aa36d"; color_surface="#1c2023"; color_line="#35393c"; radius="2px"; max_width="1040"; font_family='ui-monospace,SFMono-Regular,Menlo,Consolas,monospace' ;;
    3) color_bg="#faf7f2"; color_ink="#29231e"; color_muted="#746a61"; color_accent="#8a3f3b"; color_accent2="#3f6468"; color_surface="#ffffff"; color_line="#e2d9cf"; radius="12px"; max_width="1160"; font_family='Georgia,"Times New Roman",serif' ;;
    4) color_bg="#eef2ec"; color_ink="#18231c"; color_muted="#5e6b61"; color_accent="#326b46"; color_accent2="#b67839"; color_surface="#f9fcf7"; color_line="#ccd8ce"; radius="4px"; max_width="1100"; font_family='"Avenir Next",Avenir,ui-sans-serif,system-ui,sans-serif' ;;
    *) color_bg="#f1eef7"; color_ink="#211d2b"; color_muted="#6d657a"; color_accent="#604a8a"; color_accent2="#b45d74"; color_surface="#fbf9ff"; color_line="#d8d1e5"; radius="8px"; max_width="1140"; font_family='Inter,ui-sans-serif,system-ui,-apple-system,sans-serif' ;;
  esac

  install -d -m 0755 "${root}/assets" "${root}/about" "${root}/contact" "${root}/${page_extra_path}"
  render_site_css >"${root}/assets/site.css"

  case "${layout}" in
    0) render_editorial_home >"${root}/index.html" ;;
    1) render_product_home >"${root}/index.html" ;;
    *) render_minimal_home >"${root}/index.html" ;;
  esac

  render_inner_page "${root}/about/index.html" "${nav_secondary}" "${page_about_body}" "${page_about_extra}" 0
  render_inner_page "${root}/contact/index.html" "${nav_contact}" "${page_contact_body}" "${page_contact_extra}" 1
  render_extra_page "${root}/${page_extra_path}/index.html" "${page_extra_title}" "${page_extra_intro}" "${page_extra_extra}" \
    "${page_extra_item1}" "${page_extra_item2}" "${page_extra_item3}" "${page_extra_item4}"

  cat >"${root}/404.html" <<HTML
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Page not found - ${brand}</title>
  <link rel="icon" href="/favicon.svg" type="image/svg+xml">
  <link rel="stylesheet" href="/assets/site.css">
</head>
<body class="layout-${layout} error-page">
  <main class="error-shell">
    <p class="eyebrow">404</p>
    <h1>${not_found_title}</h1>
    <p>${not_found_text}</p>
    <div class="actions"><a class="button" href="/">Return to the homepage</a></div>
  </main>
</body>
</html>
HTML

  render_favicon "${root}/favicon.svg"

  case $(((site_hash / 23) % 3)) in
    0)
      cat >"${root}/robots.txt" <<ROBOTS
User-agent: *
Allow: /
Sitemap: https://${domain}/sitemap.xml
ROBOTS
      ;;
    1)
      cat >"${root}/robots.txt" <<ROBOTS
User-agent: *
Allow: /
Disallow: /404.html
ROBOTS
      ;;
    *)
      cat >"${root}/robots.txt" <<ROBOTS
User-agent: *
Allow: /
ROBOTS
      ;;
  esac

  cat >"${root}/sitemap.xml" <<SITEMAP
<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
  <url><loc>https://${domain}/</loc><lastmod>$(date -u +%F)</lastmod></url>
  <url><loc>https://${domain}/about/</loc><lastmod>$(date -u +%F)</lastmod></url>
  <url><loc>https://${domain}/contact/</loc><lastmod>$(date -u +%F)</lastmod></url>
  <url><loc>https://${domain}/${page_extra_path}/</loc><lastmod>$(date -u +%F)</lastmod></url>
</urlset>
SITEMAP

  if (( (site_hash / 29) % 3 == 0 )); then
    install -d -m 0755 "${root}/.well-known"
    cat >"${root}/.well-known/security.txt" <<SECURITY
Contact: mailto:${email}
Canonical: https://${domain}/.well-known/security.txt
Preferred-Languages: en
SECURITY
  fi

  chmod 0755 "${root}" "${root}/assets" "${root}/about" "${root}/contact" "${root}/${page_extra_path}"
  find "${root}" -type d -exec chmod 0755 {} +
  find "${root}" -type f -exec chmod 0644 {} +
}
