// BarberPro — standalone frontend (static hosting + Supabase)
// Routes:
//   /<slug>           public booking page, short link (slug = shop name)
//   ?agendar=<slug>   same page, legacy link (still works)
//   #agendar/<slug>   same page, legacy hash link (still works)
//   (no query)        owner panel (Supabase Auth email/password or Google)
import { createClient } from "@supabase/supabase-js";

const cfg = window.BARBERPRO_CONFIG || {};
const app = document.getElementById("app");
const sub = document.getElementById("topbar-sub");
let supabase = null;

const BRL = (cents) => (cents / 100).toLocaleString("pt-BR", { style: "currency", currency: "BRL" });
const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const params = new URLSearchParams(location.search);

// Short client link: <base>/<slug>, slug from the shop name at signup
// (e.g. https://ananiasms.github.io/barberpro-agendamento/barberpro).
// GitHub Pages serves 404.html (a copy of index.html) for /<slug>, and
// the segment after the app base path is read here as the shop slug.
const canonicalBase = (cfg.CANONICAL_BASE || "").replace(/\/$/, "");
let canonicalUrl = null;
try { canonicalUrl = canonicalBase ? new URL(canonicalBase) : null; } catch { canonicalUrl = null; }
const onCanonicalOrigin = !!canonicalUrl && location.origin === canonicalUrl.origin;
const appBasePath = onCanonicalOrigin ? canonicalUrl.pathname.replace(/\/$/, "") : "";
const RESERVED_SEGMENTS = new Set(["planos", "cadastrar", "configuracoes",
  "avaliacoes", "agendar", "frontend", "index.html", "404.html"]);
function slugFromPath() {
  let rest = location.pathname;
  if (appBasePath) {
    if (rest !== appBasePath && !rest.startsWith(appBasePath + "/")) return null;
    rest = rest.slice(appBasePath.length);
  }
  const segments = rest.split("/").filter(Boolean);
  // On the canonical origin the app lives under appBasePath, so one extra
  // segment is the slug. Elsewhere (custom domain / local) the app is at
  // the root, so a single segment is the slug.
  if (segments.length !== 1) return null;
  let seg = segments[0];
  try { seg = decodeURIComponent(seg); } catch { return null; }
  if (!/^[\w-]+$/.test(seg) || RESERVED_SEGMENTS.has(seg.toLowerCase())) return null;
  return seg;
}
const slug = params.get("agendar")
  || (location.hash.match(/#agendar\/([\w-]+)/) || [])[1]
  || slugFromPath();
// Shareable short booking link for a shop slug.
const bookingLink = (shopSlug) =>
  `${canonicalBase || location.origin}/${encodeURIComponent(shopSlug)}`;
// App root (owner panel), for "Painel"/"Voltar ao painel" navigation.
const panelHref = `${appBasePath}/`;
const todayISO = () => new Date().toISOString().slice(0, 10);

// Working hours for the public page: the shop's open..close time, every 30 min.
// Taken slots are removed; the RPC / unique index is the final guard.
// Times already passed today are not offered for booking.
function slotsFor(dateISO, durationMin, taken, openMin = 9 * 60, closeMin = 18 * 60) {
  const out = [];
  const now = new Date();
  const todayLocal = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, "0")}-${String(now.getDate()).padStart(2, "0")}`;
  const nowMin = now.getHours() * 60 + now.getMinutes();
  for (let m = openMin; m + durationMin <= closeMin; m += 30) {
    if (dateISO === todayLocal && m <= nowMin) continue;
    const hh = String(Math.floor(m / 60)).padStart(2, "0");
    const mm = String(m % 60).padStart(2, "0");
    const t = `${hh}:${mm}`;
    // Block any slot whose interval overlaps a taken appointment of this
    // barber (a 50-min service at 10:00 blocks 10:00–10:50, so 10:30 is out).
    const overlaps = taken.some((x) => {
      if (x.date !== dateISO) return false;
      const s = Number(x.time.slice(0, 2)) * 60 + Number(x.time.slice(3, 5));
      const e = s + (x.durationMin || 30);
      return s < m + durationMin && e > m;
    });
    if (!overlaps) out.push(t);
  }
  return out;
}

function show(html) { app.innerHTML = html; }
function msg(html, kind = "err") { const d = document.createElement("div"); d.className = kind; d.innerHTML = html; app.prepend(d); }

// Login com Google (OAuth do Supabase). O retorno cai na raiz do site
// (painel), onde getSession() já pega a sessão criada pelo Google.
// Requer o provedor Google habilitado no Supabase (Authentication >
// Providers) e a URL do site na lista de Redirect URLs do projeto.
const googleButtonHtml = `<p class="muted small">ou</p>
      <button id="p-google" type="button" class="ghost">Entrar com Google</button>`;
function wireGoogleLogin() {
  document.getElementById("p-google").onclick = async () => {
    const { error } = await supabase.auth.signInWithOAuth({
      provider: "google",
      options: { redirectTo: location.origin + location.pathname },
    });
    if (error) return msg(esc(error.message));
  };
}

function initClient() {
  if (!cfg.SUPABASE_URL || cfg.SUPABASE_URL.includes("YOUR-PROJECT")) {
    show(`<div class="card"><h1>BarberPro ainda não está ligado ao Supabase</h1>
      <p>Edite <code>config.js</code> com a URL e a chave anônima do projeto novo
      (Supabase &gt; Settings &gt; API). Veja o <code>README.md</code> §2–§4.</p></div>`);
    return false;
  }
  supabase = createClient(cfg.SUPABASE_URL, cfg.SUPABASE_ANON_KEY);
  return true;
}

// ------------------------------------------------------- public booking ---
async function renderBooking() {
  sub.textContent = "Agendamento online";
  // Client booking page: do not show the owner Panel button.
  document.getElementById("btn-panel").style.display = "none";
  show(`<div class="card"><p class="muted">Carregando a página da barbearia…</p></div>`);
  const { data, error } = await supabase.rpc("get_booking_page", { p_slug: slug });
  if (error || !data || !data.found) {
    if (data?.trialExpired) {
      show(`<div class="card"><h1>Teste grátis encerrado</h1>
        <p>O período de teste desta barbearia acabou. Fale com a barbearia para reativar o agendamento online.</p>
        <a href="?planos"><button type="button">Ver planos</button></a></div>`);
    } else {
      show(`<div class="card"><h1>Link indisponível</h1>
        <p>Não encontramos a loja <code>${esc(slug)}</code>, ou o link de agendamento está desligado.</p></div>`);
    }
    return;
  }
  const { shop, services, barbers, taken } = data;
  if (!services.length || !barbers.length) {
    show(`<div class="card"><h1>${esc(shop.name)} — ${esc(shop.city)}</h1>
      <p>Ainda não há serviços para agendamento online nesta loja.</p></div>`);
    return;
  }
  let service = services[0], barber = barbers[0], date = todayISO(), time = "";
  show(`<div class="card"><h1>${esc(shop.name)} — ${esc(shop.city)}</h1>
    <p class="muted">Escolha o serviço, o barbeiro, o dia e o horário livre.</p>
    <label>Serviço</label><select id="f-service">${services.map((s) =>
      `<option value="${esc(s.name)}">${esc(s.name)} — ${BRL(s.priceCents)} · ${s.durationMin} min</option>`).join("")}</select>
    <label>Barbeiro</label><select id="f-barber">${barbers.map((b) =>
      `<option value="${esc(b.name)}">${esc(b.name)}</option>`).join("")}</select>
    <label>Dia</label><input id="f-date" type="date" min="${todayISO()}" value="${date}" />
    <label>Horário</label><div id="f-times" class="chips"></div>
    <label>Seu nome</label><input id="f-name" type="text" autocomplete="name" placeholder="Ex.: Maria Silva" />
    <label>Seu WhatsApp</label><input id="f-phone" type="tel" autocomplete="tel" placeholder="Ex.: 18999999999" />
    <label>Pagamento</label><select id="f-pay">
      <option value="pix">Pix</option>
      <option value="cartao">Cartão de crédito/débito</option>
    </select>
    <button id="f-book" type="button">Confirmar agendamento</button>
    <p class="muted small">A reserva cai na Agenda da loja com o selo “Veio do link” e você é cadastrado automaticamente.</p>
    <p>Já foi atendido? <a href="${esc(bookingLink(slug))}?avaliacoes=${esc(slug)}">Avalie os serviços e deixe um comentário</a></p>
  </div><div id="f-result"></div>`);

  const renderTimes = () => {
    const svc = services.find((s) => s.name === document.getElementById("f-service").value) || service;
    const brb = document.getElementById("f-barber").value;
    const d = document.getElementById("f-date").value;
    const takenForBarber = taken.filter((x) => x.barberName === brb);
    const toMin = (t) => Number(String(t || "09:00").slice(0, 2)) * 60 + Number(String(t || "09:00").slice(3, 5));
    const list = slotsFor(d, svc.durationMin, takenForBarber, toMin(shop.openTime), toMin(shop.closeTime));
    document.getElementById("f-times").innerHTML = list.length
      ? list.map((t) => `<button type="button" class="chip" data-t="${t}" aria-pressed="${t === time}">${t}</button>`).join("")
      : `<p class="muted">Sem horários livres neste dia.</p>`;
    document.querySelectorAll("#f-times .chip").forEach((b) => b.onclick = () => {
      time = b.dataset.t;
      document.querySelectorAll("#f-times .chip").forEach((x) => x.setAttribute("aria-pressed", String(x === b)));
    });
  };
  ["f-service", "f-barber", "f-date"].forEach((id) => document.getElementById(id).addEventListener("change", () => { time = ""; renderTimes(); }));
  renderTimes();

  document.getElementById("f-book").onclick = async () => {
    const name = document.getElementById("f-name").value.trim();
    const phone = document.getElementById("f-phone").value.trim();
    const svc = document.getElementById("f-service").value;
    const brb = document.getElementById("f-barber").value;
    const d = document.getElementById("f-date").value;
    if (!time) return msg("Escolha um horário livre.");
    const pay = document.getElementById("f-pay").value;
    const { data: r, error: e } = await supabase.rpc("book_appointment", {
      p_slug: slug, p_client_name: name, p_client_phone: phone,
      p_service_name: svc, p_barber_name: brb, p_date: d, p_time: time,
      p_payment_method: pay,
    });
    const res = document.getElementById("f-result");
    if (e || !r || !r.ok) return msg(esc((r && r.error) || (e && e.message) || "Não foi possível confirmar."));
    const waNum = "55" + String(r.shopPhone || "").replace(/\D/g, "");
    const waText = encodeURIComponent(`Olá! Agendei ${r.serviceName} em ${r.date} às ${r.time} e segue o comprovante do pagamento.`);
    const payBox = r.paymentMethod === "cartao"
      ? (r.cardPaymentUrl
        ? `<p>Pague com cartão no link seguro:</p><a href="${esc(r.cardPaymentUrl)}" target="_blank" rel="noopener"><button type="button">Pagar com cartão — ${BRL(r.priceCents)}</button></a>`
        : `<p>Você pode pagar com cartão na maquininha da barbearia.</p>`)
      : ((r.pixKey || r.pixKeyPhone)
        ? `<p>Pague via Pix com uma das chaves abaixo:</p>
           ${r.pixKey ? `<p>Chave Pix (e-mail): <code id="bk-pix-key">${esc(r.pixKey)}</code></p><button id="bk-pix-copy" type="button">Copiar chave Pix (e-mail)</button>` : ""}
           ${r.pixKeyPhone ? `<p>Chave Pix (celular): <code id="bk-pix-phone">${esc(r.pixKeyPhone)}</code></p><button id="bk-pix-phone-copy" type="button">Copiar chave Pix (celular)</button>` : ""}
           <a href="https://wa.me/${waNum}?text=${waText}" target="_blank" rel="noopener"><button type="button" class="ghost">Já paguei, enviar comprovante</button></a>`
        : `<p>Pague via Pix na barbearia.</p>`);
    res.innerHTML = `<div class="card ok"><h2>Agendamento confirmado</h2>
      <p>${esc(r.serviceName)} com ${esc(r.barberName)} — ${esc(r.date)} às ${esc(r.time)}.<br/>
      ${esc(r.shopName)} · ${BRL(r.priceCents)} · ${r.paymentMethod === "cartao" ? "Cartão" : "Pix"}</p>${payBox}
      <p><a href="${esc(bookingLink(slug))}?avaliacoes=${esc(slug)}">Gostou do atendimento? Avalie o serviço</a></p></div>`;
    const copyBtn = document.getElementById("bk-pix-copy");
    if (copyBtn) copyBtn.onclick = async () => { await navigator.clipboard?.writeText(r.pixKey); msg("Chave Pix copiada.", "ok"); };
    const copyPhoneBtn = document.getElementById("bk-pix-phone-copy");
    if (copyPhoneBtn) copyPhoneBtn.onclick = async () => { await navigator.clipboard?.writeText(r.pixKeyPhone); msg("Chave Pix (celular) copiada.", "ok"); };
    // Refresh taken slots so the booked time disappears immediately.
    const again = await supabase.rpc("get_booking_page", { p_slug: slug });
    if (again.data?.found) { taken.splice(0, taken.length, ...again.data.taken); time = ""; renderTimes(); }
  };
}

// ---------------------------------------------------------- shop signup ---
// C1: self-service signup — creates the owner Auth account and the shop with
// a 7-day trial (trial_ends_at). No manual SQL/Auth work per sale.
function renderSignup() {
  sub.textContent = "Criar minha barbearia";
  document.getElementById("btn-panel").style.display = "";
  document.getElementById("btn-panel").onclick = () => { location.href = panelHref; };
  const plan = params.get("plano") || "starter";
  const prices = { starter: 4900, pro: 9900, premium: 19900 };
  const names = { starter: "Starter", pro: "Pro", premium: "Premium" };
  const slugify = (s) => s.toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "")
    .replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 40) || "minha-barbearia";
  show(`<div class="card"><h1>Criar minha barbearia — 7 dias grátis</h1>
    <p class="muted">Preencha os dados e comece o teste grátis agora. Depois dos 7 dias, pague via Pix para manter a barbearia ativa.</p>
    <label>Nome da barbearia</label><input id="su-shop" type="text" placeholder="Ex.: Barbearia do João" />
    <label>Cidade</label><input id="su-city" type="text" placeholder="Ex.: Floresta do Sul" />
    <label>Seu nome</label><input id="su-name" type="text" autocomplete="name" placeholder="Ex.: João Silva" />
    <label>Seu WhatsApp</label><input id="su-phone" type="tel" autocomplete="tel" placeholder="Ex.: 18999999999" />
    <label>E-mail (login do painel)</label><input id="su-email" type="email" autocomplete="email" placeholder="Ex.: joao@email.com" />
    <label>Senha (mínimo 6 caracteres)</label><input id="su-pass" type="password" autocomplete="new-password" />
    <label>Plano</label><select id="su-plan">
      <option value="starter"${plan === "starter" ? " selected" : ""}>Starter — R$ 49/mês</option>
      <option value="pro"${plan === "pro" ? " selected" : ""}>Pro — R$ 99/mês</option>
      <option value="premium"${plan === "premium" ? " selected" : ""}>Premium — R$ 199/mês</option>
    </select>
    <button id="su-go" type="button">Criar barbearia e começar o teste grátis</button>
    <p class="muted small">Ao criar, você já entra no painel para cadastrar serviços e barbeiros.</p>
  </div><div id="su-result"></div>`);
  document.getElementById("su-go").onclick = async () => {
    const shopName = document.getElementById("su-shop").value.trim();
    const city = document.getElementById("su-city").value.trim();
    const ownerName = document.getElementById("su-name").value.trim();
    const phone = document.getElementById("su-phone").value.trim();
    const email = document.getElementById("su-email").value.trim();
    const pass = document.getElementById("su-pass").value;
    const planSel = document.getElementById("su-plan").value;
    if (shopName.length < 2) return msg("Informe o nome da barbearia.");
    if (ownerName.length < 2) return msg("Informe o seu nome.");
    if (!email.includes("@")) return msg("Informe um e-mail válido.");
    if (pass.length < 6) return msg("A senha precisa de ao menos 6 caracteres.");
    const { data: sign, error: signErr } = await supabase.auth.signUp({ email, password: pass });
    if (signErr) return msg(esc(signErr.message));
    let userId = sign.user?.id;
    if (!userId) {
      const { data: login, error: loginErr } = await supabase.auth.signInWithPassword({ email, password: pass });
      if (loginErr) return msg("Conta criada. Confirme o e-mail e entre no painel para continuar.");
      userId = login.user?.id;
    }
    const slug = slugify(shopName);
    const trialEnds = new Date(Date.now() + 7 * 24 * 60 * 60 * 1000).toISOString();
    const { data: shop, error: shopErr } = await supabase.from("shops").insert({
      name: shopName, city, booking_slug: slug, plan: planSel,
      monthly_price_cents: prices[planSel], status: "trial",
      trial_ends_at: trialEnds, owner_name: ownerName, owner_id: userId, phone, email,
    }).select("booking_slug").single();
    if (shopErr) return msg(esc(shopErr.message));
    const link = bookingLink(shop.booking_slug);
    document.getElementById("su-result").innerHTML = `<div class="card ok"><h2>Barbearia criada — teste grátis até ${new Date(trialEnds).toLocaleDateString("pt-BR")}</h2>
      <p>Plano ${esc(names[planSel])}. Seu link de agendamento:</p>
      <p><code>${esc(link)}</code></p>
      <p>Entre no painel para cadastrar serviços e barbeiros.</p></div>`;
  };
}

// ---------------------------------------------------------- sales plans ---
function renderPlans() {
  sub.textContent = "Planos";
  document.getElementById("btn-panel").style.display = "";
  document.getElementById("btn-panel").onclick = () => { location.href = panelHref; };
  const plans = [
    { name: "Starter", slug: "starter", price: "R$ 49", per: "/mês", features: ["7 dias grátis", "1 barbeiro", "Agenda online com link de agendamento", "Clientes e serviços", "Reserva caindo direto na Agenda"], cta: "Testar 7 dias grátis" },
    { name: "Pro", slug: "pro", price: "R$ 99", per: "/mês", features: ["7 dias grátis", "Até 3 barbeiros", "Tudo do Starter", "Financeiro e confirmação de pagamento", "Edição de serviços e valores no painel"], cta: "Testar 7 dias grátis", highlight: true },
    { name: "Premium", slug: "premium", price: "R$ 199", per: "/mês", features: ["7 dias grátis", "Barbeiros ilimitados", "Tudo do Pro", "Visão do dono com MRR", "Suporte prioritário"], cta: "Testar 7 dias grátis" },
  ];
  show(`<div class="card"><h1>Planos BarberPro</h1>
    <p class="muted">A agenda que se enche sozinha pelo link de agendamento. Escolha o plano da sua barbearia — sem taxa de implantação.</p>
    <p><strong>7 dias grátis</strong> em qualquer plano: teste sem pagar nada e só pague depois do teste.</p></div>
  <div class="card"><h2>Pagar via Pix no PicPay</h2>
    <p>Depois dos 7 dias grátis, pague o valor do plano escolhido com a chave Pix abaixo e envie o comprovante no WhatsApp para mantermos a sua barbearia ativa.</p>
    <p>Chave Pix (e-mail): <code id="pix-key">ananias-matias@hotmail.com</code></p>
    <button id="pix-copy" type="button">Copiar chave Pix (e-mail)</button>
    <p>Chave Pix (celular): <code id="pix-key-phone">18998148364</code></p>
    <button id="pix-phone-copy" type="button">Copiar chave Pix (celular)</button>
    <p class="muted small">Starter — R$ 49,00 · Pro — R$ 99,00 · Premium — R$ 199,00</p>
    <a href="https://wa.me/5518998148364?text=${encodeURIComponent("Olá! Paguei o BarberPro via Pix e segue o comprovante.")}" target="_blank" rel="noopener"><button type="button" class="ghost">Já paguei, enviar comprovante</button></a>
  </div>
  ${plans.map((p) => `<div class="card"><h2>${esc(p.name)}${p.highlight ? " — o mais escolhido" : ""}</h2>
    <p><strong>${esc(p.price)}</strong> ${esc(p.per)}</p>
    <p>${p.features.map((f) => esc(f)).join("<br/>")}</p>
    <a href="?cadastrar&plano=${p.slug}"><button type="button">${esc(p.cta)}</button></a>
  </div>`).join("")}
  <div class="card"><p class="muted small">Dois horários recuperados por mês pagam qualquer plano. Ao tocar em assinar, você fala com a gente no WhatsApp e a implantação é feita no mesmo dia.</p>
  <button id="p-back" type="button" class="ghost">Voltar</button></div>`);
  document.getElementById("p-back").onclick = () => { location.href = panelHref; };
  document.getElementById("pix-copy").onclick = async () => { await navigator.clipboard?.writeText("ananias-matias@hotmail.com"); msg("Chave Pix copiada.", "ok"); };
  document.getElementById("pix-phone-copy").onclick = async () => { await navigator.clipboard?.writeText("18998148364"); msg("Chave Pix (celular) copiada.", "ok"); };
}

// ------------------------------------------------------------- settings ---
// Owner settings page (?configuracoes): shop data, working hours, client
// payment (Pix key / card link) and current plan. Login required.
async function renderSettings() {
  sub.textContent = "Configurações";
  document.getElementById("btn-panel").style.display = "";
  document.getElementById("btn-panel").onclick = () => { location.href = panelHref; };
  const { data: { session } } = await supabase.auth.getSession();
  if (!session) {
    show(`<div class="card"><h1>Entrar para ver as configurações</h1>
      <p class="muted">Use o e-mail e a senha do painel da barbearia, ou entre com a sua conta do Google.</p>
      <label>E-mail</label><input id="p-email" type="email" />
      <label>Senha</label><input id="p-pass" type="password" />
      <button id="p-login" type="button">Entrar</button>
      ${googleButtonHtml}
    </div>`);
    document.getElementById("p-login").onclick = async () => {
      const { error } = await supabase.auth.signInWithPassword({
        email: document.getElementById("p-email").value,
        password: document.getElementById("p-pass").value,
      });
      if (error) return msg(esc(error.message));
      renderSettings();
    };
    wireGoogleLogin();
    return;
  }
  const { data: shops } = await supabase.from("shops").select("*").order("id");
  if (!shops?.length) {
    show(`<div class="card"><h1>Nenhuma loja ligada a este login</h1>
      <p>Ligue a loja ao seu usuário no Supabase (veja o README §3).</p>
      <a href="${panelHref}"><button type="button" class="ghost">Voltar ao painel</button></a></div>`);
    return;
  }
  const shop = shops[0];
  const link = bookingLink(shop.booking_slug);
  const planNames = { starter: "Starter", pro: "Pro", premium: "Premium" };
  show(`<div class="card"><h1>Configurações</h1>
    <p class="muted">Plano ${esc(planNames[shop.plan] || shop.plan)} · ${esc(shop.status)} · ${BRL(shop.monthly_price_cents)}/mês — <a href="?planos">Ver planos</a></p>
    <p>Link de agendamento: <code>${esc(link)}</code></p>
    <button id="c-copy" type="button">Copiar link</button>
  </div>
  <div class="card"><h2>Dados da loja</h2>
    <label>Nome da barbearia</label><input id="c-name" type="text" value="${esc(shop.name)}" />
    <label>Cidade</label><input id="c-city" type="text" value="${esc(shop.city)}" />
    <label>Telefone / WhatsApp da loja</label><input id="c-phone" type="tel" value="${esc(shop.phone || "")}" placeholder="Ex.: 18999999999" />
  </div>
  <div class="card"><h2>Horário de funcionamento</h2>
    <label>Abertura</label><input id="c-open" type="time" value="${esc(shop.open_time || "09:00")}" />
    <label>Fechamento</label><input id="c-close" type="time" value="${esc(shop.close_time || "18:00")}" />
    <p class="muted small">Os horários de agendamento são oferecidos de 30 em 30 minutos dentro desse intervalo, e o último horário é o que permite terminar o serviço até o fechamento.</p>
  </div>
  <div class="card"><h2>Pagamento do cliente</h2>
    <label>Chave Pix (e-mail — mostrada ao cliente que escolher Pix)</label><input id="c-pix" type="text" value="${esc(shop.pix_key || "")}" placeholder="Ex.: seu e-mail ou CPF" />
    <label>Chave Pix (celular — mostrada ao cliente que escolher Pix)</label><input id="c-pix-phone" type="tel" value="${esc(shop.pix_key_phone || "")}" placeholder="Ex.: 18998148364" />
    <label>Link de pagamento com cartão (Mercado Pago, PicPay ou outro — mostrado ao cliente que escolher Cartão)</label><input id="c-card" type="url" value="${esc(shop.card_payment_url || "")}" placeholder="Ex.: https://mpago.la/..." />
    <p class="muted small">Sem link de cartão configurado, o cliente que escolher Cartão vê “pague com cartão na maquininha da barbearia”.</p>
  </div>
  <button id="c-save" type="button">Salvar configurações</button>
  <a href="${panelHref}"><button type="button" class="ghost">Voltar ao painel</button></a>`);
  document.getElementById("c-copy").onclick = async () => { await navigator.clipboard?.writeText(link); msg("Link copiado.", "ok"); };
  document.getElementById("c-save").onclick = async () => {
    const name = document.getElementById("c-name").value.trim();
    const city = document.getElementById("c-city").value.trim();
    const phone = document.getElementById("c-phone").value.trim();
    const open = document.getElementById("c-open").value;
    const close = document.getElementById("c-close").value;
    const pix = document.getElementById("c-pix").value.trim();
    const pixPhone = document.getElementById("c-pix-phone").value.trim().replace(/\D/g, "");
    const card = document.getElementById("c-card").value.trim();
    if (!name) return msg("Informe o nome da barbearia.");
    if (!open || !close || open >= close) return msg("Informe abertura e fechamento válidos (abertura antes do fechamento).");
    const { error } = await supabase.from("shops").update({
      name, city, phone, pix_key: pix, pix_key_phone: pixPhone, card_payment_url: card,
      open_time: open, close_time: close,
    }).eq("id", shop.id);
    if (error) return msg(esc(error.message));
    msg("Configurações salvas.", "ok");
  };
}

// -------------------------------------------------------------- reviews ---
// Public reviews page (?avaliacoes=<slug>): clients rate a service 1-5
// stars and leave a comment. No login, no phone collected.
async function renderReviews() {
  sub.textContent = "Avaliações";
  document.getElementById("btn-panel").style.display = "none";
  const rslug = params.get("avaliacoes");
  show(`<div class="card"><p class="muted">Carregando avaliações…</p></div>`);
  const load = async () => {
    const { data, error } = await supabase.rpc("get_reviews", { p_slug: rslug });
    if (error || !data || !data.found) return null;
    return data;
  };
  const data = await load();
  if (!data) {
    show(`<div class="card"><h1>Avaliações indisponíveis</h1><p>Não encontramos a loja <code>${esc(rslug)}</code>.</p></div>`);
    return;
  }
  const { shop, services, reviews, averages } = data;
  const stars = (n) => "★".repeat(n) + "☆".repeat(5 - n);
  const avgFor = (name) => (averages || []).find((a) => a.serviceName === name);
  let rating = 5;
  show(`<div class="card"><h1>${esc(shop.name)} — ${esc(shop.city)}</h1>
    <p class="muted">Avalie os serviços e deixe um comentário. As avaliações ficam visíveis nesta página.</p>
    <h2>Média por serviço</h2>
    ${services.map((s) => { const a = avgFor(s.name); return `<p>${esc(s.name)} — ${a ? `${stars(Math.round(Number(a.avg)))} ${String(a.avg).replace(".", ",")} (${a.count} ${Number(a.count) === 1 ? "avaliação" : "avaliações"})` : "sem avaliações ainda"}</p>`; }).join("") || "<p>Sem serviços.</p>"}
    <a href="${esc(bookingLink(shop.slug))}"><button type="button" class="ghost">Agendar horário</button></a>
  </div>
  <div class="card"><h2>Deixe sua avaliação</h2>
    <label>Seu nome</label><input id="r-name" type="text" autocomplete="name" placeholder="Ex.: Maria Silva" />
    <label>Serviço</label><select id="r-service">${services.map((s) => `<option value="${esc(s.name)}">${esc(s.name)}</option>`).join("")}</select>
    <label>Nota</label><div id="r-stars" class="chips">${[1, 2, 3, 4, 5].map((n) => `<button type="button" class="chip" data-n="${n}" aria-pressed="${n === rating}">${n} ★</button>`).join("")}</div>
    <label>Comentário</label><textarea id="r-comment" rows="3" maxlength="500" placeholder="Conte como foi o atendimento..."></textarea>
    <button id="r-send" type="button">Enviar avaliação</button>
  </div>
  <div class="card"><h2>Avaliações (${reviews.length})</h2>
    ${reviews.map((r) => `<p><strong>${stars(r.rating)}</strong> ${esc(r.serviceName)} — ${esc(r.clientName)} · ${esc(r.date)}${r.comment ? `<br/>${esc(r.comment)}` : ""}</p>`).join("") || "<p>Sem avaliações ainda. Seja o primeiro a avaliar!</p>"}
  </div>`);
  document.querySelectorAll("#r-stars .chip").forEach((b) => b.onclick = () => {
    rating = Number(b.dataset.n);
    document.querySelectorAll("#r-stars .chip").forEach((x) => x.setAttribute("aria-pressed", String(Number(x.dataset.n) === rating)));
  });
  document.getElementById("r-send").onclick = async () => {
    const name = document.getElementById("r-name").value.trim();
    const svcName = document.getElementById("r-service").value;
    const comment = document.getElementById("r-comment").value.trim();
    const { data: r, error: e } = await supabase.rpc("submit_review", {
      p_slug: rslug, p_service_name: svcName, p_client_name: name,
      p_rating: rating, p_comment: comment,
    });
    if (e || !r || !r.ok) return msg(esc((r && r.error) || (e && e.message) || "Não foi possível enviar."));
    renderReviews().then(() => msg("Obrigado! Sua avaliação foi publicada.", "ok"));
  };
}

// ---------------------------------------------------------- owner panel ---
async function renderPanel() {
  sub.textContent = "Painel da barbearia";
  document.getElementById("btn-panel").style.display = "";
  document.getElementById("btn-panel").onclick = () => renderPanel();
  const { data: { session } } = await supabase.auth.getSession();
  if (!session) {
    show(`<div class="card"><h1>Entrar no painel</h1>
      <p class="muted">Use o e-mail e a senha do painel, ou entre com a sua conta do Google.</p>
      <label>E-mail</label><input id="p-email" type="email" />
      <label>Senha</label><input id="p-pass" type="password" />
      <button id="p-login" type="button">Entrar</button>
      ${googleButtonHtml}
      <button id="p-out" type="button" class="ghost">Sair</button>
    </div>`);
    document.getElementById("p-login").onclick = async () => {
      const { error } = await supabase.auth.signInWithPassword({
        email: document.getElementById("p-email").value,
        password: document.getElementById("p-pass").value,
      });
      if (error) return msg(esc(error.message));
      renderPanel();
    };
    wireGoogleLogin();
    document.getElementById("p-out").onclick = () => supabase.auth.signOut().then(renderPanel);
    return;
  }
  const { data: shops } = await supabase.from("shops").select("*").order("id");
  if (!shops?.length) {
    show(`<div class="card"><h1>Nenhuma loja ligada a este login</h1>
      <p>Ligue a loja ao seu usuário: no SQL Editor, rode
      <code>update shops set owner_id = '&lt;seu auth uid&gt;' where booking_slug = 'barberpro-1';</code>
      (README §3). <button id="p-out2" type="button" class="ghost">Sair</button></p></div>`);
    document.getElementById("p-out2").onclick = () => supabase.auth.signOut().then(renderPanel);
    return;
  }
  const shop = shops[0];
  const link = bookingLink(shop.booking_slug);
  const [svc, brb, appts, clients, txs, allShops, revs] = await Promise.all([
    supabase.from("services").select("*").eq("shop_id", shop.id).order("id"),
    supabase.from("barbers").select("*").eq("shop_id", shop.id).order("id"),
    supabase.from("appointments").select("*").eq("shop_id", shop.id).order("date").order("time"),
    supabase.from("clients").select("*").eq("shop_id", shop.id).order("id"),
    supabase.from("transactions").select("*").eq("shop_id", shop.id).order("date"),
    supabase.from("shops").select("monthly_price_cents,status"),
    supabase.from("reviews").select("*").eq("shop_id", shop.id).order("created_at", { ascending: false }),
  ]);
  const mrr = (allShops.data || []).filter((s) => s.status === "active")
    .reduce((a, s) => a + (s.monthly_price_cents || 0), 0);
  const revenue = (txs.data || []).filter((t) => t.kind === "receita")
    .reduce((a, t) => a + t.amount_cents, 0);
  const money = (c) => BRL(c);
  // C3: barber limit per plan (Starter 1, Pro 3, Premium unlimited).
  // Existing barbers are grandfathered: a shop already over its limit keeps
  // them, but cannot add another one until it upgrades (or removes one).
  const barberLimit = shop.plan === "starter" ? 1 : shop.plan === "pro" ? 3 : null;
  const barberCount = (brb.data || []).filter((b) => b.active !== false).length;
  const barberAtLimit = barberLimit !== null && barberCount >= barberLimit;
  const barberLimitText = barberLimit === null
    ? `Plano Premium: barbeiros ilimitados — você tem ${barberCount}.`
    : `Plano ${esc(shop.plan)}: limite de ${barberLimit} barbeiro${barberLimit > 1 ? "s" : ""} — você tem ${barberCount}.`;
  const apptRows = (appts.data || []).map((a) => `<tr><td>${esc(a.date)} ${esc(a.time)}</td>
    <td>${esc(a.client_name)}</td><td>${esc(a.service_name)}</td><td>${esc(a.barber_name)}</td>
    <td>${a.source === "online" ? "Veio do link" : "Painel"}</td><td>${esc(a.status)}</td>
    <td>${a.payment_method === "cartao" ? "Cartão" : "Pix"}</td>
    <td><button type="button" class="appt-pay" data-id="${a.id}">Confirmar pagamento</button></td></tr>`).join("");
  show(`<div class="card"><h1>${esc(shop.name)}</h1>
    <p class="muted">Plano ${esc(shop.plan)} · ${esc(shop.status)} · ${money(shop.monthly_price_cents)}/mês</p>
    <p>MRR (lojas ativas): <strong>${money(mrr)}</strong> · Receitas lançadas: <strong>${money(revenue)}</strong></p>
    <h2>Link de agendamento</h2>
    <p><code>${esc(link)}</code></p>
    <button id="p-copy" type="button">Copiar link</button>
    <a href="https://wa.me/?text=${encodeURIComponent("Agende online: " + link)}" target="_blank" rel="noopener"><button type="button" class="ghost">Compartilhar no WhatsApp</button></a>
    <a href="?planos"><button type="button" class="ghost">Ver página de Planos</button></a>
    <a href="?configuracoes"><button type="button" class="ghost">Configurações</button></a>
    <p class="muted small">“Compartilhar no WhatsApp” só abre o compartilhamento — quem agenda é o cliente ao tocar no link da mensagem.</p>
  </div>
  <div class="card"><h2>Agenda</h2><div class="tablewrap"><table><tr><th>Data/hora</th><th>Cliente</th><th>Serviço</th><th>Barbeiro</th><th>Origem</th><th>Status</th><th>Forma de pagamento</th><th></th></tr>${apptRows || "<tr><td colspan=8>Sem agendamentos.</td></tr>"}</table></div>
  <p class="muted small">“Confirmar pagamento” lança a receita do serviço e remove o agendamento da Agenda.</p></div>
  <div class="card"><h2>Avaliações (${(revs.data || []).length})</h2>
    ${(revs.data || []).map((r) => `<p><strong>${"★".repeat(r.rating)}${"☆".repeat(5 - r.rating)}</strong> ${esc(r.service_name)} — ${esc(r.client_name)} · ${esc(String(r.created_at).slice(0, 10))}${r.comment ? `<br/>${esc(r.comment)}` : ""} <button type="button" class="rev-del ghost" data-id="${r.id}">Excluir</button></p>`).join("") || "<p>Sem avaliações ainda.</p>"}
    <p class="muted small">As avaliações aparecem na página pública de avaliações. Excluir remove a avaliação da página.</p></div>
  <div class="card"><h2>Serviços (${(svc.data || []).length}) · Barbeiros (${(brb.data || []).length}) · Clientes (${(clients.data || []).length})</h2>
    ${(brb.data || []).map((b) => `<p>${esc(b.name)}${b.specialty ? ` — ${esc(b.specialty)}` : ""} <button type="button" class="brb-del ghost" data-id="${b.id}" data-name="${esc(b.name)}">Excluir</button></p>`).join("") || "<p>Sem barbeiros.</p>"}
  </div>
  <div class="card"><h2>Editar serviços</h2>
    ${(svc.data || []).map((s) => `<div>
      <label>Serviço</label><input id="s-name-${s.id}" type="text" value="${esc(s.name)}" />
      <label>Preço (R$)</label><input id="s-price-${s.id}" type="number" min="0" step="0.01" value="${(s.price_cents / 100).toFixed(2)}" />
      <label>Duração (min)</label><input id="s-dur-${s.id}" type="number" min="5" max="480" step="5" value="${s.duration_min}" />
      <button type="button" class="svc-save" data-id="${s.id}">Salvar</button>
    </div>`).join("") || "<p>Sem serviços.</p>"}
  </div>
  <div class="card"><h2>Adicionar serviço</h2>
    <label>Nome</label><input id="s-new-name" type="text" placeholder="Ex.: Corte Degradê" />
    <label>Preço (R$)</label><input id="s-new-price" type="number" min="0" step="0.01" placeholder="40" />
    <label>Duração (min)</label><input id="s-new-dur" type="number" min="5" max="480" step="5" value="30" />
    <label>Categoria</label><input id="s-new-cat" type="text" placeholder="Ex.: Corte" value="Corte" />
    <button id="s-add" type="button">Adicionar serviço</button>
    <p class="muted small">Depois de salvar, o valor e a duração novos já aparecem para o cliente na página de agendamento.</p>
  </div>
  <div class="card"><h2>Adicionar barbeiro</h2>
    <p class="muted small">${barberLimitText}${barberAtLimit ? " Limite atingido — para adicionar outro barbeiro, troque de plano." : ""}</p>
    <label>Nome</label><input id="b-name" type="text" placeholder="Ex.: Carlos Silva" />
    <label>Especialidade</label><input id="b-specialty" type="text" placeholder="Ex.: Corte Degradê" />
    <label>Telefone / WhatsApp</label><input id="b-phone" type="tel" placeholder="Ex.: 18999999999" />
    <label>Comissão (%)</label><input id="b-commission" type="number" min="0" max="100" step="1" value="40" />
    <button id="b-add" type="button" ${barberAtLimit ? "disabled" : ""}>Adicionar barbeiro</button>
    <p class="muted small">Depois de adicionar, o barbeiro já aparece para o cliente na página de agendamento.</p>
  </div>
  <button id="p-out3" type="button" class="ghost">Sair</button>`);
  document.getElementById("p-copy").onclick = async () => { await navigator.clipboard?.writeText(link); msg("Link copiado.", "ok"); };
  document.querySelectorAll(".rev-del").forEach((btn) => {
    btn.onclick = async () => {
      if (!confirm("Excluir esta avaliação? Ela some da página pública de avaliações.")) return;
      const { error } = await supabase.from("reviews").delete().eq("id", Number(btn.dataset.id));
      if (error) return msg(esc(error.message));
      renderPanel();
    };
  });
  document.querySelectorAll(".brb-del").forEach((btn) => {
    btn.onclick = async () => {
      const id = Number(btn.dataset.id);
      const name = btn.dataset.name;
      if (!confirm(`Excluir o barbeiro ${name}? Agendamentos já feitos com ele continuam na Agenda.`)) return;
      const { error } = await supabase.from("barbers").delete().eq("id", id);
      if (error) return msg(esc(error.message));
      renderPanel();
    };
  });
  document.querySelectorAll(".appt-pay").forEach((btn) => {
    btn.onclick = async () => {
      const id = Number(btn.dataset.id);
      const appt = (appts.data || []).find((a) => a.id === id);
      if (!appt) return;
      const { error: txErr } = await supabase.from("transactions").insert({
        shop_id: shop.id, kind: "receita",
        description: `${appt.service_name} — ${appt.client_name} (${appt.barber_name})`,
        amount_cents: appt.price_cents || 0, date: appt.date,
      });
      if (txErr) return msg(esc(txErr.message));
      const { error: delErr } = await supabase.from("appointments").delete().eq("id", id);
      if (delErr) return msg(esc(delErr.message));
      renderPanel();
    };
  });
  document.getElementById("b-add").onclick = async () => {
    const name = document.getElementById("b-name").value.trim();
    const specialty = document.getElementById("b-specialty").value.trim();
    const phone = document.getElementById("b-phone").value.trim();
    const commission = Number(document.getElementById("b-commission").value) || 40;
    if (!name) return msg("Informe o nome do barbeiro.");
    if (barberAtLimit) return msg("Limite do plano atingido. Troque de plano para adicionar outro barbeiro.");
    const { error } = await supabase.from("barbers").insert({ shop_id: shop.id, name, specialty, phone, commission_pct: commission });
    if (error) return msg(esc(error.message));
    renderPanel();
  };
  document.querySelectorAll(".svc-save").forEach((btn) => {
    btn.onclick = async () => {
      const id = Number(btn.dataset.id);
      const name = document.getElementById(`s-name-${id}`).value.trim();
      const price = Number(document.getElementById(`s-price-${id}`).value);
      const dur = Number(document.getElementById(`s-dur-${id}`).value);
      if (!name) return msg("Informe o nome do serviço.");
      const { error } = await supabase.from("services").update({ name, price_cents: Math.round(price * 100), duration_min: dur }).eq("id", id);
      if (error) return msg(esc(error.message));
      renderPanel();
    };
  });
  document.getElementById("s-add").onclick = async () => {
    const name = document.getElementById("s-new-name").value.trim();
    const price = Number(document.getElementById("s-new-price").value);
    const dur = Number(document.getElementById("s-new-dur").value) || 30;
    const category = document.getElementById("s-new-cat").value.trim() || "Corte";
    if (!name) return msg("Informe o nome do serviço.");
    const { error } = await supabase.from("services").insert({ shop_id: shop.id, name, price_cents: Math.round(price * 100), duration_min: dur, category });
    if (error) return msg(esc(error.message));
    renderPanel();
  };
  document.getElementById("p-out3").onclick = () => supabase.auth.signOut().then(renderPanel);
}

// ------------------------------------------------------------------- boot ---
if (initClient()) {
  if (params.has("cadastrar")) renderSignup();
  else if (params.has("planos")) renderPlans();
  else if (params.has("configuracoes")) renderSettings();
  else if (params.has("avaliacoes")) renderReviews();
  else if (slug) renderBooking();
  else renderPanel();
}
