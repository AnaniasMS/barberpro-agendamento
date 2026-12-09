// BarberPro — standalone frontend (static hosting + Supabase)
// Routes:
//   ?agendar=<slug>   public booking page (anonymous, via RPCs only)
//   (no query)        owner panel (Supabase Auth email/password)
import { createClient } from "@supabase/supabase-js";

const cfg = window.BARBERPRO_CONFIG || {};
const app = document.getElementById("app");
const sub = document.getElementById("topbar-sub");
let supabase = null;

const BRL = (cents) => (cents / 100).toLocaleString("pt-BR", { style: "currency", currency: "BRL" });
const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const params = new URLSearchParams(location.search);
const slug = params.get("agendar") || (location.hash.match(/#agendar\/([\w-]+)/) || [])[1] || null;
const todayISO = () => new Date().toISOString().slice(0, 10);

// Working hours for the public page: 09:00–18:00, every 30 min.
// Taken slots are removed; the RPC / unique index is the final guard.
// Times already passed today are not offered for booking.
function slotsFor(dateISO, durationMin, taken) {
  const out = [];
  const now = new Date();
  const todayLocal = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, "0")}-${String(now.getDate()).padStart(2, "0")}`;
  const nowMin = now.getHours() * 60 + now.getMinutes();
  for (let m = 9 * 60; m + durationMin <= 18 * 60; m += 30) {
    if (dateISO === todayLocal && m <= nowMin) continue;
    const hh = String(Math.floor(m / 60)).padStart(2, "0");
    const mm = String(m % 60).padStart(2, "0");
    const t = `${hh}:${mm}`;
    if (!taken.some((x) => x.date === dateISO && x.time === t)) out.push(t);
  }
  return out;
}

function show(html) { app.innerHTML = html; }
function msg(html, kind = "err") { const d = document.createElement("div"); d.className = kind; d.innerHTML = html; app.prepend(d); }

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
    show(`<div class="card"><h1>Link indisponível</h1>
      <p>Não encontramos a loja <code>${esc(slug)}</code>, ou o link de agendamento está desligado.</p></div>`);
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
    <button id="f-book" type="button">Confirmar agendamento</button>
    <p class="muted small">A reserva cai na Agenda da loja com o selo “Veio do link” e você é cadastrado automaticamente.</p>
  </div><div id="f-result"></div>`);

  const renderTimes = () => {
    const svc = services.find((s) => s.name === document.getElementById("f-service").value) || service;
    const brb = document.getElementById("f-barber").value;
    const d = document.getElementById("f-date").value;
    const takenForBarber = taken.filter((x) => x.barberName === brb);
    const list = slotsFor(d, svc.durationMin, takenForBarber);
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
    const { data: r, error: e } = await supabase.rpc("book_appointment", {
      p_slug: slug, p_client_name: name, p_client_phone: phone,
      p_service_name: svc, p_barber_name: brb, p_date: d, p_time: time,
    });
    const res = document.getElementById("f-result");
    if (e || !r || !r.ok) return msg(esc((r && r.error) || (e && e.message) || "Não foi possível confirmar."));
    res.innerHTML = `<div class="card ok"><h2>Agendamento confirmado</h2>
      <p>${esc(r.serviceName)} com ${esc(r.barberName)} — ${esc(r.date)} às ${esc(r.time)}.<br/>
      ${esc(r.shopName)} · ${BRL(r.priceCents)}</p></div>`;
    // Refresh taken slots so the booked time disappears immediately.
    const again = await supabase.rpc("get_booking_page", { p_slug: slug });
    if (again.data?.found) { taken.splice(0, taken.length, ...again.data.taken); time = ""; renderTimes(); }
  };
}

// ---------------------------------------------------------- sales plans ---
function renderPlans() {
  sub.textContent = "Planos";
  document.getElementById("btn-panel").style.display = "";
  document.getElementById("btn-panel").onclick = () => { location.href = location.pathname; };
  const wa = (plan) => `https://wa.me/5518998148364?text=${encodeURIComponent(`Olá! Quero assinar o BarberPro — plano ${plan}.`)}`;
  const plans = [
    { name: "Starter", price: "R$ 49", per: "/mês", features: ["7 dias grátis", "1 barbeiro", "Agenda online com link de agendamento", "Clientes e serviços", "Reserva caindo direto na Agenda"], cta: "Testar 7 dias grátis" },
    { name: "Pro", price: "R$ 99", per: "/mês", features: ["7 dias grátis", "Até 3 barbeiros", "Tudo do Starter", "Financeiro e confirmação de pagamento", "Edição de serviços e valores no painel"], cta: "Testar 7 dias grátis", highlight: true },
    { name: "Premium", price: "R$ 199", per: "/mês", features: ["7 dias grátis", "Barbeiros ilimitados", "Tudo do Pro", "Visão do dono com MRR", "Suporte prioritário"], cta: "Testar 7 dias grátis" },
  ];
  show(`<div class="card"><h1>Planos BarberPro</h1>
    <p class="muted">A agenda que se enche sozinha pelo link de agendamento. Escolha o plano da sua barbearia — sem taxa de implantação.</p>
    <p><strong>7 dias grátis</strong> em qualquer plano: teste sem pagar nada e só pague depois do teste.</p></div>
  <div class="card"><h2>Pagar via Pix no PicPay</h2>
    <p>Depois dos 7 dias grátis, pague o valor do plano escolhido com a chave Pix abaixo e envie o comprovante no WhatsApp para mantermos a sua barbearia ativa.</p>
    <p>Chave Pix (e-mail): <code id="pix-key">ananias-matias@hotmail.com</code></p>
    <button id="pix-copy" type="button">Copiar chave Pix</button>
    <p class="muted small">Starter — R$ 49,00 · Pro — R$ 99,00 · Premium — R$ 199,00</p>
    <a href="https://wa.me/5518998148364?text=${encodeURIComponent("Olá! Paguei o BarberPro via Pix e segue o comprovante.")}" target="_blank" rel="noopener"><button type="button" class="ghost">Já paguei, enviar comprovante</button></a>
  </div>
  ${plans.map((p) => `<div class="card"><h2>${esc(p.name)}${p.highlight ? " — o mais escolhido" : ""}</h2>
    <p><strong>${esc(p.price)}</strong> ${esc(p.per)}</p>
    <p>${p.features.map((f) => esc(f)).join("<br/>")}</p>
    <a href="${wa(p.name)}" target="_blank" rel="noopener"><button type="button">${esc(p.cta)}</button></a>
  </div>`).join("")}
  <div class="card"><p class="muted small">Dois horários recuperados por mês pagam qualquer plano. Ao tocar em assinar, você fala com a gente no WhatsApp e a implantação é feita no mesmo dia.</p>
  <button id="p-back" type="button" class="ghost">Voltar</button></div>`);
  document.getElementById("p-back").onclick = () => { location.href = location.pathname; };
  document.getElementById("pix-copy").onclick = async () => { await navigator.clipboard?.writeText("ananias-matias@hotmail.com"); msg("Chave Pix copiada.", "ok"); };
}

// ---------------------------------------------------------- owner panel ---
async function renderPanel() {
  sub.textContent = "Painel da barbearia";
  document.getElementById("btn-panel").style.display = "";
  document.getElementById("btn-panel").onclick = () => renderPanel();
  const { data: { session } } = await supabase.auth.getSession();
  if (!session) {
    show(`<div class="card"><h1>Entrar no painel</h1>
      <p class="muted">Use o e-mail e a senha criados em Supabase &gt; Authentication &gt; Users (veja o README §3).</p>
      <label>E-mail</label><input id="p-email" type="email" />
      <label>Senha</label><input id="p-pass" type="password" />
      <button id="p-login" type="button">Entrar</button>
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
  const base = (cfg.CANONICAL_BASE || "").replace(/\/$/, "");
  const link = `${base}/?agendar=${shop.booking_slug}`;
  const [svc, brb, appts, clients, txs, allShops] = await Promise.all([
    supabase.from("services").select("*").eq("shop_id", shop.id).order("id"),
    supabase.from("barbers").select("*").eq("shop_id", shop.id).order("id"),
    supabase.from("appointments").select("*").eq("shop_id", shop.id).order("date").order("time"),
    supabase.from("clients").select("*").eq("shop_id", shop.id).order("id"),
    supabase.from("transactions").select("*").eq("shop_id", shop.id).order("date"),
    supabase.from("shops").select("monthly_price_cents,status"),
  ]);
  const mrr = (allShops.data || []).filter((s) => s.status === "active")
    .reduce((a, s) => a + (s.monthly_price_cents || 0), 0);
  const revenue = (txs.data || []).filter((t) => t.kind === "receita")
    .reduce((a, t) => a + t.amount_cents, 0);
  const money = (c) => BRL(c);
  const apptRows = (appts.data || []).map((a) => `<tr><td>${esc(a.date)} ${esc(a.time)}</td>
    <td>${esc(a.client_name)}</td><td>${esc(a.service_name)}</td><td>${esc(a.barber_name)}</td>
    <td>${a.source === "online" ? "Veio do link" : "Painel"}</td><td>${esc(a.status)}</td>
    <td><button type="button" class="appt-pay" data-id="${a.id}">Confirmar pagamento</button></td></tr>`).join("");
  show(`<div class="card"><h1>${esc(shop.name)} — ${esc(shop.city)}</h1>
    <p class="muted">Plano ${esc(shop.plan)} · ${esc(shop.status)} · ${money(shop.monthly_price_cents)}/mês</p>
    <p>MRR (lojas ativas): <strong>${money(mrr)}</strong> · Receitas lançadas: <strong>${money(revenue)}</strong></p>
    <h2>Link de agendamento</h2>
    <p><code>${esc(link)}</code></p>
    <button id="p-copy" type="button">Copiar link</button>
    <a href="https://wa.me/?text=${encodeURIComponent("Agende online: " + link)}" target="_blank" rel="noopener"><button type="button" class="ghost">Compartilhar no WhatsApp</button></a>
    <a href="?planos"><button type="button" class="ghost">Ver página de Planos</button></a>
    <p class="muted small">“Compartilhar no WhatsApp” só abre o compartilhamento — quem agenda é o cliente ao tocar no link da mensagem.</p>
  </div>
  <div class="card"><h2>Agenda</h2><table><tr><th>Data/hora</th><th>Cliente</th><th>Serviço</th><th>Barbeiro</th><th>Origem</th><th>Status</th><th>Pagamento</th></tr>${apptRows || "<tr><td colspan=7>Sem agendamentos.</td></tr>"}</table>
  <p class="muted small">“Confirmar pagamento” lança a receita do serviço e remove o agendamento da Agenda.</p></div>
  <div class="card"><h2>Serviços (${(svc.data || []).length}) · Barbeiros (${(brb.data || []).length}) · Clientes (${(clients.data || []).length})</h2>
    <p>${(brb.data || []).map((b) => esc(b.name)).join(", ") || "Sem barbeiros."}</p>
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
    <label>Nome</label><input id="b-name" type="text" placeholder="Ex.: Carlos Silva" />
    <label>Especialidade</label><input id="b-specialty" type="text" placeholder="Ex.: Corte Degradê" />
    <label>Telefone / WhatsApp</label><input id="b-phone" type="tel" placeholder="Ex.: 18999999999" />
    <label>Comissão (%)</label><input id="b-commission" type="number" min="0" max="100" step="1" value="40" />
    <button id="b-add" type="button">Adicionar barbeiro</button>
    <p class="muted small">Depois de adicionar, o barbeiro já aparece para o cliente na página de agendamento.</p>
  </div>
  <button id="p-out3" type="button" class="ghost">Sair</button>`);
  document.getElementById("p-copy").onclick = async () => { await navigator.clipboard?.writeText(link); msg("Link copiado.", "ok"); };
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
  if (params.has("planos")) renderPlans();
  else if (slug) renderBooking();
  else renderPanel();
}
