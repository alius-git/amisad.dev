// LICENSEURI https://yuruna.link/license
// Copyright (c) 2026-2027 by Alisson Sol et al.
// GUID: 425c9590-1065-4d9b-9242-30b1a9023151
// AmisAd demo console: persona dropdown drives per-scenario step buttons,
// each a real API call through Start-AmisAdByActDemo.ps1's same-origin proxy. The
// cast and the steps are common/scenario-script.js, which the data-view demo
// runs too and which index.html loads first. Full behavior:
// ../read.more.md#how-it-works

"use strict";

// --- REGION: Personas
const { PERSONAS, ACTS, SCENARIOS, NOTEBOOK } = amis_ad_script;

// --- REGION: State
const load = (k, d) => { try { return JSON.parse(localStorage.getItem(k)) ?? d; } catch { return d; } };
const state = load("amisad-demo-state", {});
const done = load("amisad-demo-done", {});
const save = () => {
  localStorage.setItem("amisad-demo-state", JSON.stringify(state));
  localStorage.setItem("amisad-demo-done", JSON.stringify(done));
};

const topo = { core: "", edge_a: "", edge_b: "" };
let current_persona = "";

// --- REGION: Plumbing
async function call(method, url, body) {
  const res = await fetch("/api/" + url, {
    method,
    headers: body !== undefined ? { "Content-Type": "application/json" } : undefined,
    body: body !== undefined ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  let data;
  try { data = JSON.parse(text); } catch { data = text; }
  logLine(method, url, res.status);
  return { status: res.status, data };
}
const post = (url, body) => call("POST", url, body ?? {});
const get = (url) => call("GET", url);

// identity-mock token, a new one for each step (matches buyer-client).
async function token(actor) {
  const r = await post("core/30084/v1/tokens", { actor, class: "person" });
  if (r.status !== 201 || !r.data.token) throw new Error("token mint failed (" + r.status + ")");
  return r.data.token;
}

// Re-grants the buyer's signup consents that an earlier run revoked. If
// not, the first need of the buyer gets a 403.
// Repair only a state of "revoked": an unconditional grant puts noise
// before the grant -> revoke -> re-grant history that s003 shows on screen.
// See poc/demo/by-act/read.more.md, "How it works".
async function ensureBuyerConsents() {
  const st = await post("core/30080/v1/consents/state", { token: await token("maya") });
  if (st.status !== 200) return { ok: false, note: "consent state unavailable (" + st.status + ")" };
  const stale = ["participation", "contribution"].filter((g) => st.data[g] === "revoked");
  if (!stale.length) return { ok: true, note: "" };
  for (const grant of stale) {
    const r = await post("core/30080/v1/consents",
      { token: await token("maya"), grant_type: grant, action: "grant" });
    if (r.status !== 201) return { ok: false, note: "re-granting " + grant + " failed (" + r.status + ")" };
  }
  return { ok: true, note: "re-granted Maya's " + stale.join(" + ") + " (left revoked by an earlier run)" };
}

// --- REGION: The script
const STEPS = amis_ad_script.steps({ state, post, get, token, topo });

// --- REGION: Rendering
const $ = (sel) => document.querySelector(sel);
let persona_secrets = {};
const step_results = {}; // step.id -> { results, verdict } (session only)

function logLine(method, url, status) {
  const el = document.createElement("div");
  el.className = "s" + String(status)[0];
  el.textContent = new Date().toTimeString().slice(0, 8) + "  " + method + " " + url + " -> " + status;
  const log = $("#log");
  log.prepend(el);
  while (log.childElementCount > 200) log.lastChild.remove();
}

function renderNotebook() {
  const nb = $("#notebook");
  nb.innerHTML = "";
  for (const [key, label] of Object.entries(NOTEBOOK)) {
    let v = state[key];
    if (v === undefined || v === null || (Array.isArray(v) && !v.length)) continue;
    if (key === "s008_expiry") {
      const left = Math.ceil((v - Date.now()) / 1000);
      v = left > 0 ? left + "s left" : "expired";
    }
    if (Array.isArray(v)) v = v.join(", ");
    v = String(v);
    if (v.length > 26) v = v.slice(0, 12) + "..." + v.slice(-10);
    const chip = document.createElement("span");
    chip.className = "chip";
    chip.innerHTML = "<b>" + label + "</b>";
    chip.append(" " + v);
    nb.appendChild(chip);
  }
  if (!nb.childElementCount) nb.innerHTML = '<span class="hint">Nothing captured yet.</span>';
}
setInterval(() => { if (state.s008_expiry) renderNotebook(); }, 1000);

function avatar(p, small) {
  return '<span class="avatar"' + (small ? ' style="width:34px;height:34px;font-size:1rem"' : "") + ">" +
    PERSONAS[p].name[0] + "</span>";
}

function renderIdentity() {
  const box = $("#identity");
  if (!current_persona) {
    box.innerHTML = '<div class="card"><h2>Overview</h2><p class="blurb">Select a persona to do the steps of this role. ' +
      "The slides (top right) give the sequence. Each scenario panel shows all steps and the persona for each step. " +
      "Only the buttons of the selected persona are active.</p></div>";
    return;
  }
  const p = PERSONAS[current_persona];
  const pw = persona_secrets[current_persona];
  box.innerHTML =
    '<div class="card">' + avatar(current_persona) +
    "<h2>" + p.name + '</h2><div class="role">' + p.role + '</div>' +
    '<div class="app">' + p.app + "</div>" +
    '<p class="blurb">' + p.blurb + "</p>" +
    '<div class="cred"><span>console login</span></div>' +
    '<div class="cred"><b>' + current_persona + "</b><span>-</span>" +
    '<span id="pw" data-shown="0">********</span>' +
    '<button id="pw-toggle" title="show/hide vault password">o</button></div>' +
    '<p class="hint">Password from the host authentication vault -- the same one the VM account was provisioned with.</p>' +
    "</div>";
  $("#pw-toggle").onclick = () => {
    const el = $("#pw");
    const shown = el.dataset.shown === "1";
    el.textContent = shown ? "********" : (pw ?? "<unavailable>");
    el.dataset.shown = shown ? "0" : "1";
  };
}

function verdictFor(step, results) {
  const last = results[results.length - 1];
  if (step.check) return step.check(results);
  if (step.refusal) {
    return last.status >= 400 && last.status < 500
      ? { ok: true, note: "Refused (" + last.status + ") -- the boundary held. That IS the pass." }
      : { ok: false, note: "Expected a 4xx refusal, got " + last.status + "." };
  }
  const bad = results.find((r) => r.status >= 400);
  return bad
    ? { ok: false, note: bad.label + " returned " + bad.status + "." }
    : { ok: true, note: "" };
}

async function runStep(step, btn) {
  btn.disabled = true;
  btn.classList.add("busy");
  btn.textContent = "...";
  try {
    const results = await step.run();
    if (step.capture) step.capture(results.map((r) => r.data));
    const verdict = verdictFor(step, results);
    step_results[step.id] = { results, verdict };
    if (verdict.ok) done[step.id] = true;
    save();
  } catch (e) {
    step_results[step.id] = { results: [], verdict: { ok: false, note: String(e.message || e) } };
  }
  render();
}

function renderStep(step, idx) {
  const row = document.createElement("div");
  row.className = "step" + (step.optional ? " optional" : "");
  const active = step.persona === current_persona;
  const missing = (step.needs || []).filter((k) => {
    const v = k === "s004_envs" ? (state[k] || []).length : state[k];
    return !v;
  });
  const res = step_results[step.id];

  row.innerHTML =
    '<span class="num">' + idx + "</span>" +
    '<span class="who' + (active ? " active" : "") + '">' + PERSONAS[step.persona].name + "</span>" +
    '<span class="what"><span class="label">' + step.label +
    (done[step.id] ? '<span class="done">[OK]</span>' : "") + "</span>" +
    '<div class="explain">' + step.explain + "</div>" +
    (missing.length && active
      ? '<div class="missing">needs: ' + missing.map((k) => NOTEBOOK[k] || k).join(", ") + "</div>" : "") +
    "</span>";

  const btn = document.createElement("button");
  btn.className = "run";
  btn.textContent = "Run";
  if (!active) { btn.disabled = true; btn.title = "Switch persona to " + PERSONAS[step.persona].name; }
  else if (missing.length) { btn.disabled = true; btn.title = "Run the earlier step that captures: " + missing.join(", "); }
  btn.onclick = () => runStep(step, btn);
  row.appendChild(btn);

  if (res) {
    const box = document.createElement("div");
    box.className = "results";
    for (const r of res.results) {
      const cls = r.status < 300 ? "ok" : r.status < 500 ? "warn" : "bad";
      const line = document.createElement("div");
      line.className = "result-line";
      line.innerHTML = '<span class="status ' + cls + '">' + r.status + "</span> " + r.label;
      box.appendChild(line);
      const det = document.createElement("details");
      det.innerHTML = "<summary>response</summary>";
      const pre = document.createElement("pre");
      pre.textContent = typeof r.data === "string" ? r.data : JSON.stringify(r.data, null, 2);
      det.appendChild(pre);
      box.appendChild(det);
    }
    if (res.verdict.note) {
      const v = document.createElement("div");
      v.className = "verdict " + (res.verdict.ok ? "ok" : "bad");
      v.textContent = (res.verdict.ok ? "[OK] " : "[X] ") + res.verdict.note;
      box.appendChild(v);
    }
    row.appendChild(box);
  }
  return row;
}

function renderSteps() {
  const host = $("#steps");
  host.innerHTML = "";
  if (!current_persona) {
    const card = document.createElement("div");
    card.className = "card";
    card.innerHTML = "<h2>The cast</h2><p class='hint'>Eleven personas, ten scenarios, one loop: " +
      "buyer served, seller found, network rewarded, platform credited.</p>";
    const grid = document.createElement("div");
    grid.className = "cast";
    for (const [key, p] of Object.entries(PERSONAS)) {
      const m = document.createElement("div");
      m.className = "member";
      m.innerHTML = avatar(key, true) + '<span><div class="m-name">' + p.name +
        '</div><div class="m-role">' + p.role + "</div></span>";
      m.onclick = () => { $("#persona-select").value = key; selectPersona(key); };
      grid.appendChild(m);
    }
    card.appendChild(grid);
    host.appendChild(card);
    return;
  }
  let last_act = "";
  for (const sc of SCENARIOS) {
    const steps = STEPS.filter((s) => s.scenario === sc.id);
    if (!steps.some((s) => s.persona === current_persona)) continue;
    const panel = document.createElement("div");
    panel.className = "panel scenario";
    const act_label = sc.act !== last_act ? ACTS[sc.act] + " - scenario" : "Scenario";
    last_act = sc.act;
    panel.innerHTML = '<div class="act">' + act_label + "</div><h2>" + sc.name +
      '</h2><p class="tagline">' + sc.tagline + "</p>";
    steps.forEach((s, i) => panel.appendChild(renderStep(s, i + 1)));
    host.appendChild(panel);
  }
}

function render() {
  renderIdentity();
  renderSteps();
  renderNotebook();
}

function selectPersona(p) {
  current_persona = p;
  render();
}

// --- REGION: boot
async function boot() {
  const sel = $("#persona-select");
  for (const [key, p] of Object.entries(PERSONAS)) {
    const opt = document.createElement("option");
    opt.value = key;
    opt.textContent = p.name + " -- " + p.role;
    sel.appendChild(opt);
  }
  sel.onchange = () => selectPersona(sel.value);
  $("#reset-state").onclick = async () => {
    if (!await amis_ad_question.ask("This reset clears the saved IDs and check marks in this browser. It does not change the lab records.")) return;
    for (const k of Object.keys(state)) delete state[k];
    for (const k of Object.keys(done)) delete done[k];
    save();
    render();
  };
  try {
    const t = await (await fetch("/api/topology")).json();
    Object.assign(topo, t);
    const el = $("#topology");
    if (t.core) {
      el.textContent = "core " + t.core + " - edge-a " + (t.edge_a || "?") + " - edge-b " + (t.edge_b || "?");
    } else {
      el.textContent = "amisad-core unresolved -- restart Start-AmisAdByActDemo.ps1 with -core_ip";
      el.classList.add("bad");
    }
  } catch {
    $("#topology").textContent = "topology unavailable";
    $("#topology").classList.add("bad");
  }
  try {
    const list = await (await fetch("/api/personas")).json();
    for (const e of list) persona_secrets[e.username] = e.password;
  } catch {
    /* The card shows <unavailable>, but the API steps work */
  }
  if (topo.core) {
    const el = $("#consents");
    try {
      const r = await ensureBuyerConsents();
      el.textContent = r.note;
      if (!r.ok) el.classList.add("bad");
    } catch (e) {
      el.textContent = "consent preflight failed: " + (e.message || e);
      el.classList.add("bad");
    }
  }
  render();
}
boot();
