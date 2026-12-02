#!/usr/bin/env bash
# Static decoy-site renderer for the Nginx proxy stack.

ensure_static_site() {
  local domain="$1"
  local variant="$2"
  local root="${WEB_ROOT}/${domain}"
  local brand initial year email icon_color
  brand="$(site_brand "${domain}")"
  initial="${brand:0:1}"
  year="$(date +%Y)"
  email="hello@${domain}"

  if [[ -f "${root}/index.html" && "${FORCE_SITE_REWRITE}" != "1" ]]; then
    info "复用 ${domain} 的静态站"
    return
  fi

  if [[ -d "${root}" && "${FORCE_SITE_REWRITE}" == "1" && -n "${BACKUP_DIR}" ]]; then
    cp -a "${root}" "${BACKUP_DIR}/site-${domain}" 2>/dev/null || true
  fi

  install -d -m 0755 "${root}"

  case "${variant}" in
    1)
      cat >"${root}/index.html" <<SITE_ONE
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="description" content="${brand} is an independent design and engineering studio.">
  <title>${brand} Studio</title>
  <link rel="icon" href="/favicon.svg" type="image/svg+xml">
  <style>
    :root{--paper:#f2eee5;--ink:#1c1b18;--muted:#6b675f;--line:#d8d1c4;--accent:#2352c5}
    *{box-sizing:border-box}html{scroll-behavior:smooth}body{margin:0;background:var(--paper);color:var(--ink);font-family:ui-sans-serif,-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;line-height:1.55}
    a{color:inherit}.wrap{max-width:1120px;margin:auto;padding:0 28px}.header{display:flex;align-items:center;justify-content:space-between;padding:26px 0;border-bottom:1px solid var(--line)}
    .brand{font-weight:800;letter-spacing:.08em;text-decoration:none}.nav{display:flex;gap:24px;color:var(--muted);font-size:14px}.nav a{text-decoration:none}
    .hero{padding:110px 0 92px;max-width:850px}.eyebrow{color:var(--accent);font-size:12px;font-weight:800;letter-spacing:.16em;text-transform:uppercase}
    h1{font-size:clamp(48px,8vw,92px);line-height:.96;letter-spacing:-.055em;margin:18px 0 30px}.intro{max-width:630px;font-size:20px;color:var(--muted)}
    .grid{display:grid;grid-template-columns:repeat(3,1fr);gap:18px;padding-bottom:88px}.card{background:#fff;border:1px solid var(--line);padding:28px;min-height:210px}
    .card small{color:var(--accent);font-weight:800}.card h2{font-size:21px;margin:48px 0 10px}.card p{margin:0;color:var(--muted);font-size:15px}
    .about{display:grid;grid-template-columns:1fr 1fr;gap:64px;padding:78px 0;border-top:1px solid var(--line)}h2{font-size:clamp(30px,4vw,52px);line-height:1.04;letter-spacing:-.04em;margin:0}
    .about p{color:var(--muted);font-size:17px;margin:0 0 18px}.mail{color:var(--accent);text-underline-offset:4px}
    footer{display:flex;justify-content:space-between;gap:20px;padding:26px 0 38px;border-top:1px solid var(--line);color:var(--muted);font-size:13px}
    @media(max-width:760px){.nav{display:none}.hero{padding:76px 0 64px}.grid{grid-template-columns:1fr}.about{grid-template-columns:1fr;gap:26px}footer{flex-direction:column}}
  </style>
</head>
<body>
  <header class="wrap header"><a class="brand" href="/">${brand}</a><nav class="nav"><a href="#work">Work</a><a href="#about">About</a><a href="#contact">Contact</a></nav></header>
  <main class="wrap">
    <section class="hero"><p class="eyebrow">Independent design and engineering studio</p><h1>Clear ideas. Useful products.</h1><p class="intro">We help ambitious teams shape digital products with careful strategy, accessible interfaces, and dependable implementation.</p></section>
    <section id="work" class="grid">
      <article class="card"><small>01</small><h2>Product strategy</h2><p>Framing complex problems and turning early ideas into a focused product direction.</p></article>
      <article class="card"><small>02</small><h2>Interface design</h2><p>Clear hierarchy, considered interaction, and visual systems built for real use.</p></article>
      <article class="card"><small>03</small><h2>Engineering</h2><p>Reliable front-end and platform work delivered with practical documentation.</p></article>
    </section>
    <section id="about" class="about"><h2>Small team. Direct collaboration.</h2><div><p>We work with founders and product teams from early definition through release. Every engagement is led by the people doing the work.</p><p id="contact">Write to <a class="mail" href="mailto:${email}">${email}</a>.</p></div></section>
  </main>
  <footer class="wrap"><span>&copy; ${year} ${domain}</span><span>Design and engineering</span></footer>
</body>
</html>
SITE_ONE
      ;;
    2)
      cat >"${root}/index.html" <<SITE_TWO
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="description" content="${brand} researches dependable software systems and operational tooling.">
  <title>${brand} Systems</title>
  <link rel="icon" href="/favicon.svg" type="image/svg+xml">
  <style>
    :root{--bg:#0f1720;--panel:#162230;--ink:#edf2f7;--muted:#9aabba;--line:#2b3b4b;--accent:#7dd3c7}
    *{box-sizing:border-box}body{margin:0;background:linear-gradient(145deg,#0d141c,#111c27 55%,#0b1219);color:var(--ink);font-family:ui-sans-serif,-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;line-height:1.6}
    a{color:inherit}.shell{max-width:1080px;margin:auto;padding:0 26px}.top{display:flex;justify-content:space-between;align-items:center;padding:26px 0;border-bottom:1px solid var(--line)}
    .mark{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:14px;letter-spacing:.08em}.top a{color:var(--muted);text-decoration:none;font-size:13px}
    .hero{padding:100px 0 80px;border-bottom:1px solid var(--line)}.label{color:var(--accent);font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:12px;letter-spacing:.12em;text-transform:uppercase}
    h1{font-size:clamp(44px,7vw,82px);line-height:1.02;letter-spacing:-.045em;max-width:900px;margin:18px 0 26px}.hero p{color:var(--muted);max-width:650px;font-size:18px}
    .section{display:grid;grid-template-columns:280px 1fr;gap:48px;padding:72px 0;border-bottom:1px solid var(--line)}.section h2{font-size:28px;margin:0}.items{display:grid;gap:14px}
    .item{border:1px solid var(--line);background:rgba(22,34,48,.72);padding:24px}.item span{color:var(--accent);font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:12px}.item h3{font-size:20px;margin:16px 0 7px}.item p{color:var(--muted);font-size:15px;margin:0}
    .contact{padding:72px 0 90px}.contact p{color:var(--muted);max-width:620px}.button{display:inline-block;margin-top:12px;padding:11px 16px;border:1px solid var(--accent);color:var(--accent);text-decoration:none;font-size:14px}
    footer{display:flex;justify-content:space-between;padding:24px 0 36px;color:var(--muted);font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:12px}
    @media(max-width:760px){.section{grid-template-columns:1fr;gap:22px}.top a{display:none}.hero{padding:72px 0 58px}h1{font-size:46px}footer{flex-direction:column;gap:8px}}
  </style>
</head>
<body>
  <header class="shell top"><span class="mark">${brand} / SYSTEMS</span><a href="#contact">Research notes and contact</a></header>
  <main>
    <section class="shell hero"><span class="label">Software systems research</span><h1>Dependable tools for teams operating complex systems.</h1><p>${brand} studies reliability, observability, and the practical mechanics behind software that has to keep running.</p></section>
    <section class="shell section"><h2>Current focus</h2><div class="items">
      <article class="item"><span>01 / RELIABILITY</span><h3>Operational clarity</h3><p>Making failure modes visible before they become incidents.</p></article>
      <article class="item"><span>02 / TOOLING</span><h3>Useful automation</h3><p>Reducing repetitive operational work without hiding important decisions.</p></article>
      <article class="item"><span>03 / PRACTICE</span><h3>Maintainable systems</h3><p>Designing processes that remain understandable as teams and infrastructure change.</p></article>
    </div></section>
    <section class="shell contact" id="contact"><span class="label">Contact</span><h2>Discuss a system or research collaboration.</h2><p>Send a short note describing the environment, the problem, and what a useful outcome looks like.</p><a class="button" href="mailto:${email}">${email}</a></section>
  </main>
  <footer class="shell"><span>&copy; ${year} ${domain}</span><span>Systems research</span></footer>
</body>
</html>
SITE_TWO
      ;;
    3)
      cat >"${root}/index.html" <<SITE_THREE
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="description" content="${brand} publishes field notes on software, infrastructure, and digital operations.">
  <title>${brand} Field Notes</title>
  <link rel="icon" href="/favicon.svg" type="image/svg+xml">
  <style>
    :root{--paper:#f7f8f5;--ink:#172019;--muted:#657067;--line:#cfd8ce;--accent:#0f6b4f}
    *{box-sizing:border-box}body{margin:0;background:radial-gradient(circle at 85% 5%,#dcebe2 0,transparent 32%),var(--paper);color:var(--ink);font-family:ui-serif,Georgia,"Times New Roman",serif;line-height:1.6}
    a{color:inherit}.wrap{max-width:1040px;margin:auto;padding:0 28px}.header{display:flex;align-items:center;justify-content:space-between;border-bottom:1px solid var(--line);padding:24px 0;font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:13px}
    .mark{font-weight:700;letter-spacing:.08em;text-decoration:none}.header span{color:var(--muted)}.hero{padding:104px 0 76px;max-width:850px}.kicker{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;color:var(--accent);font-size:12px;letter-spacing:.12em;text-transform:uppercase}
    h1{font-size:clamp(50px,8vw,94px);line-height:.93;letter-spacing:-.055em;margin:20px 0 28px;font-weight:500}.hero p{max-width:650px;color:var(--muted);font-size:19px}
    .notes{display:grid;grid-template-columns:repeat(3,1fr);border-top:1px solid var(--line);border-bottom:1px solid var(--line)}article{padding:28px 24px;border-right:1px solid var(--line);min-height:230px}article:last-child{border-right:0}.num{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;color:var(--accent);font-size:12px}h2{font-size:23px;font-weight:500;margin:46px 0 10px}article p{color:var(--muted);font-size:15px;margin:0}
    .contact{display:flex;justify-content:space-between;align-items:end;gap:30px;padding:62px 0 90px}.contact p{color:var(--muted);max-width:580px}.mail{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;color:var(--accent)}footer{border-top:1px solid var(--line);padding:22px 0 36px;color:var(--muted);font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:12px}
    @media(max-width:760px){.header span{display:none}.hero{padding:74px 0 56px}.notes{grid-template-columns:1fr}article{border-right:0;border-bottom:1px solid var(--line);min-height:auto}article:last-child{border-bottom:0}.contact{display:block}footer{margin-top:24px}}
  </style>
</head>
<body>
  <header class="wrap header"><a class="mark" href="/">${brand} / FIELD NOTES</a><span>Software, systems, operations</span></header>
  <main class="wrap">
    <section class="hero"><p class="kicker">Working notes and observations</p><h1>Practical ideas for durable digital systems.</h1><p>${brand} collects lessons from building, operating, and maintaining software in environments where reliability matters.</p></section>
    <section class="notes">
      <article><span class="num">01 / INFRASTRUCTURE</span><h2>Operational foundations</h2><p>Notes on deployment, observability, recovery, and the systems behind everyday product work.</p></article>
      <article><span class="num">02 / PRACTICE</span><h2>How teams work</h2><p>Small process improvements that make technical decisions clearer and collaboration more sustainable.</p></article>
      <article><span class="num">03 / TOOLING</span><h2>Useful software</h2><p>Tools and interfaces evaluated by whether they reduce friction without hiding important details.</p></article>
    </section>
    <section class="contact"><p>For questions, corrections, or a specific topic you would like to discuss, write to ${email}.</p><a class="mail" href="mailto:${email}">${email}</a></section>
  </main>
  <footer class="wrap">&copy; ${year} ${domain}. Independent field notes.</footer>
</body>
</html>
SITE_THREE
      ;;
    *)
      die "未知静态站模板：${variant}"
      ;;
  esac

  case "${variant}" in
    1) icon_color="#1c1b18" ;;
    2) icon_color="#0f1720" ;;
    3) icon_color="#0f6b4f" ;;
  esac

  cat >"${root}/404.html" <<SITE_404
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Page not found - ${brand}</title>
  <style>
    body{margin:0;min-height:100vh;display:grid;place-items:center;background:#f3f1ec;color:#171717;font-family:ui-sans-serif,-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;padding:24px}
    main{width:min(680px,100%);border-top:1px solid #d4cfc5;border-bottom:1px solid #d4cfc5;padding:68px 0}small{color:#2453c4;font-weight:800;letter-spacing:.14em}h1{font-size:clamp(44px,8vw,76px);line-height:1;letter-spacing:-.05em;margin:18px 0 22px}p{color:#666;font-size:18px}a{display:inline-block;margin-top:12px;background:#171717;color:#fff;text-decoration:none;padding:10px 15px;border-radius:4px;font-size:14px}
  </style>
</head>
<body><main><small>404 / PAGE NOT FOUND</small><h1>This page is not available.</h1><p>The address may have changed or the page may no longer exist.</p><a href="/">Return to the homepage</a></main></body>
</html>
SITE_404

  cat >"${root}/robots.txt" <<SITE_ROBOTS
User-agent: *
Allow: /
Sitemap: https://${domain}/sitemap.xml
SITE_ROBOTS

  cat >"${root}/sitemap.xml" <<SITE_SITEMAP
<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
  <url>
    <loc>https://${domain}/</loc>
    <changefreq>monthly</changefreq>
    <priority>1.0</priority>
  </url>
</urlset>
SITE_SITEMAP

  cat >"${root}/favicon.svg" <<SITE_ICON
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
  <rect width="64" height="64" rx="14" fill="${icon_color}" />
  <text x="32" y="43" text-anchor="middle" font-family="Arial, sans-serif" font-size="30" font-weight="700" fill="#ffffff">${initial}</text>
</svg>
SITE_ICON

  chmod 0755 "${root}"
  chmod 0644 "${root}/index.html" "${root}/404.html" "${root}/robots.txt" "${root}/sitemap.xml" "${root}/favicon.svg"
}
