// LICENSEURI https://yuruna.link/license
// Copyright (c) 2026-2027 by Alisson Sol et al.
// GUID: 42d63209-6571-443b-9644-51c65091a57c
// The two demo consoles run one scenario script, poc/demo/common/scenario-script.js.
// Each page loads it first, and no console keeps a copy. Each step uses the
// transport and the notebook that a console supplies. The file agrees with the
// Safari 13.1 baseline of the data-view pages that load it.
// The tests also run the scripts of the console pages and examine the results that a page shows.
'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const DEMO = path.join(__dirname, '../demo');
const SCRIPT = path.join(DEMO, 'common/scenario-script.js');
const read = (rel) => fs.readFileSync(path.join(DEMO, rel), 'utf8');

function load() {
  const context = {};
  vm.createContext(context);
  vm.runInContext(fs.readFileSync(SCRIPT, 'utf8'), context, { filename: SCRIPT });
  return context.amis_ad_script;
}

// Each notebook ID that a step can use. Thus the test can call run() of each step.
const NOTEBOOK_SEED = {
  s001_handle: 'h1', s001_match: 'm1', s002_handle: 'h2', s002_match: 'm2', s003_handle: 'h3',
  s005_campaign: 'c5', s005_asset: 'a5', s005_handle: 'h5', s005_match: 'm5', s006_held: 'h6',
  s007_partner: 'p7', s007_cred: 'k7', s007_match: 'm7', s009_version: 'v9', s004_match: 'm4',
  s004_envs: ['e1', 'e2'], s004_case: 'c4', s008_case: 'c8', s008_expiry: 1
};

// The console data for a run: a notebook, a topology and a transport that records.
function consoleApi() {
  const calls = [];
  const answer = (method, url, body) => {
    calls.push({ method, url, body });
    // The tamper step changes a lifecycle field in the dump that it gets.
    const data = url === 'core/30081/v1/attestations'
      ? { entries: [{ lifecycle: 'created' }] }
      : { handle: 'handle-' + calls.length, match_id: 'match-' + calls.length, environment_id: 'env-' + calls.length };
    return Promise.resolve({ status: 201, data });
  };
  return {
    calls,
    api: {
      state: {},
      topo: { core: '', edge_a: '', edge_b: '' },
      post: (url, body) => answer('POST', url, body),
      get: (url) => answer('GET', url),
      token: (actor) => Promise.resolve('token-' + actor)
    }
  };
}

test('every page loads the shared script before its own scripts', () => {
  for (const page of ['by-act/ui/index.html', 'data-view/ui/actions.html', 'data-view/ui/data.html']) {
    const scripts = [...read(page).matchAll(/<script\b[^>]*>/g)].map((tag) => tag[0]);
    assert.ok(scripts.length > 1, page);
    assert.equal(scripts[0], '<script src="/common/scenario-script.js">', page);
  }
});

test('neither console keeps its own copy of the cast, the steps or their helpers', () => {
  for (const file of ['by-act/ui/app.js', 'data-view/ui/shared.js']) {
    const text = read(file);
    assert.doesNotMatch(text, /\b(const|var|let)\s+(PERSONAS|ACTS|SCENARIOS|NOTEBOOK|STEPS)\s*=\s*[[{]/, file);
    assert.doesNotMatch(text, /\bfunction\s+(deepFind|deepFindAll|mk|offer)\s*\(|\b(const|var|let)\s+(deepFind|deepFindAll|mk|offer)\s*=/, file);
    assert.match(text, /\bamis_ad_script\.steps\(/, file);
  }
});

test('every step runs through the console transport under a stable per-scenario id', async () => {
  const script = load();
  const { calls, api } = consoleApi();
  const steps = script.steps(api);
  assert.ok(steps.length > 0);
  const ids = steps.map((step) => step.id);
  assert.equal(new Set(ids).size, ids.length, 'step ids are unique');
  for (const id of ids) assert.match(id, /^s\d{3}-\d{2}$/);
  const scenario_ids = script.SCENARIOS.map((scenario) => scenario.id);
  for (const id of scenario_ids) assert.ok(steps.some((step) => step.scenario === id), 'no step in ' + id);
  for (const step of steps) {
    assert.ok(scenario_ids.includes(step.scenario), step.id);
    assert.ok(script.PERSONA_ORDER.includes(step.persona) && step.persona in script.PERSONAS, step.id);
    for (const need of step.needs || []) assert.ok(need in script.NOTEBOOK, step.id + ' needs ' + need);
    assert.ok(Array.isArray(step.touches), step.id);
  }
  // The topology comes after the code makes the steps. A step reads it when it runs.
  Object.assign(api.topo, { core: '192.0.2.1', edge_a: '192.0.2.2', edge_b: '192.0.2.3' });
  Object.assign(api.state, NOTEBOOK_SEED);
  for (const step of steps) {
    const before = calls.length;
    const results = await step.run();
    assert.ok(Array.isArray(results) && results.length > 0, step.id);
    for (const result of results) assert.deepEqual(Object.keys(result), ['label', 'status', 'data'], step.id);
    assert.ok(calls.length > before, step.id + ' made no call');
    if (step.capture) step.capture(results.map((result) => result.data));
  }
  const edges = calls.filter((call) => call.url === 'core/30082/v1/edges').map((call) => call.body.endpoint);
  assert.deepEqual(edges, ['http://192.0.2.2:8080', 'http://192.0.2.3:8080']);
  // Captures go into the notebook that the console supplied.
  assert.match(String(api.state.s001_match), /^match-\d+$/);
});

test("Sam's support case writes carry his identity token", async () => {
  // platform-svc takes support case writes only with the support agent's token.
  const { calls, api } = consoleApi();
  Object.assign(api.state, NOTEBOOK_SEED);
  for (const step of load().steps(api)) await step.run();
  const writes = calls.filter((call) => call.method === 'POST' && call.url.startsWith('core/30086/v1/support/cases'));
  assert.deepEqual(writes.map((call) => call.url).sort(), [
    'core/30086/v1/support/cases', 'core/30086/v1/support/cases/disclosure/request', 'core/30086/v1/support/cases/refund'
  ]);
  for (const call of writes) assert.equal(call.body.token, 'token-sam', call.url);
});

test('both consoles keep their journal IDs when a step caption changes', () => {
  const labels = Object.fromEntries(load().steps(consoleApi().api).map(step => [step.id, step.label]));
  assert.equal(labels['s001-02'], 'Submit');
  assert.equal(labels['s005-03'], 'Briefs');
  assert.equal(labels['s005-08'], 'Accept');
  assert.equal(labels['s005-11'], 'Attribution');
  assert.equal(labels['s006-03'], 'Open delegate mode');
  assert.equal(labels['s006-04'], 'Buy within the per-item limit');
  assert.equal(labels['s006-06'], 'Approve the pending match');
});

test('the coordinator status is displayed without changing the returned record', () => {
  const data = { status: 'held-for-approval', handle: 'h6' };
  const pending = load().mk('delegated need', { status: 201, data });
  assert.equal(pending.label, 'delegated need (pending approval)');
  assert.equal(pending.status, 201);
  assert.equal(pending.data.status, 'held-for-approval');
  assert.equal(load().mk('delegated need', { status: 201, data: { status: 'committed' } }).label, 'delegated need');
});

test('Pause and Resume explain and change exactly the advertised consent grants', async () => {
  for (const [label, expected] of [
    ['Pause', ['revoke participation']],
    ['Resume', ['grant contribution', 'grant participation']]
  ]) {
    const { api, calls } = consoleApi();
    const step = load().steps(api).find((s) => s.scenario === 's003' && s.label === label);
    assert.ok(step, label);
    assert.match(step.explain, /participation/i);
    assert.match(step.explain, /contribution/i);
    await step.run();
    assert.deepEqual(calls.map((c) => c.body.action + ' ' + c.body.grant_type), expected);
    assert.ok(calls.every((c) => c.url === 'core/30080/v1/consents' && c.body.token === 'token-maya'));
  }
});

test('the s003 silence step reads the notification list the coordinator answers', () => {
  const { api } = consoleApi();
  const silence = load().steps(api).find((step) => step.scenario === 's003' && step.label === '...silence');
  assert.ok(silence && silence.check);
  // fabric-coordinator answers GET /v1/notifications/<handle> with {"notifications": [...]}.
  assert.equal(silence.check([{ label: 'notifications', status: 200, data: { notifications: [] } }]).ok, true);
  assert.equal(silence.check([{ label: 'notifications', status: 200, data: { notifications: [{ kind: 'match' }] } }]).ok, false);
});

// This page element has only the parts that the consoles use. As in a browser, append() adds text and not markup.
function element() {
  return {
    attributes: {}, children: [], classList: { add() {} }, html: '', style: {},
    get childElementCount() { return this.children.length; },
    get innerHTML() { return this.html; },
    set innerHTML(value) { this.html = value; this.children = []; },
    get lastChild() { return this.children[this.children.length - 1]; },
    append(text) { this.html += text.replaceAll('&', '&amp;').replaceAll('<', '&lt;'); },
    appendChild(child) { this.children.push(child); },
    getAttribute(name) { return this.attributes[name]; },
    insertBefore(child) { this.children.unshift(child); },
    querySelector() { return null; },
    querySelectorAll() { return this.children.flatMap((child) => [child, ...child.querySelectorAll()]); },
    removeChild(child) { this.children.splice(this.children.indexOf(child), 1); },
    setAttribute(name, value) { this.attributes[name] = value; }
  };
}

const settle = () => new Promise((resolve) => setImmediate(resolve));

// Runs the scripts of a console page in the sequence of the page. No request gets a response.
async function openConsole(page, storage = {}) {
  const parts = {};
  const $ = (selector) => parts[selector] || (parts[selector] = element());
  const context = {
    document: { querySelector: $, createElement: element },
    localStorage: { getItem: (key) => storage[key] || null, setItem() {} },
    setInterval() {},
    fetch: async () => { throw new TypeError('fixture: no response'); }
  };
  vm.createContext(context);
  for (const [, source] of read(page).matchAll(/<script src="\/([^"]+)"><\/script>/g)) {
    const file = source.startsWith('common/') ? source : path.join(path.dirname(page), '..', source);
    vm.runInContext(read(file), context, { filename: file });
  }
  await settle();
  // A click on the slot of a step shows this step in the runner panel of the Actions window.
  const show = (id) => {
    $('#timeline').querySelectorAll().find((slot) => slot.getAttribute('data-step') === id).onclick();
    return $('#runner').innerHTML;
  };
  return { $, show, AD: context.AD };
}

test('the Actions window shows no step as passed if no request gets a response', async () => {
  const { $, show, AD } = await openConsole('data-view/ui/actions.html');
  const passed = [];
  for (const { id } of AD.STEPS) {
    show(id);
    $('#run-step').onclick();
    await settle();
    if (!show(id).includes('<div class="verdict bad">[X] ')) passed.push(id);
  }
  assert.ok(AD.STEPS.length > 0);
  assert.deepEqual(passed, []);
});

test('the Actions window shows the label "done" only for a step that passed in a different window', async () => {
  const { show, AD } = await openConsole('data-view/ui/actions.html');
  const steps = { 's001-01': 'ok', 's001-02': 'refused-pass', 's001-03': 'fail' };
  AD.journal.on_events(Object.entries(steps).map(([id, status]) => ({ ts: 0, kind: 'step', step: { id, status } })));
  const done = Object.keys(steps).filter((id) => show(id).includes('<span class="pill ok">done</span>'));
  assert.deepEqual(done, ['s001-01', 's001-02']);
});

test('the by-act notebook shows a value from a lab service as text', async () => {
  const { $ } = await openConsole('by-act/ui/index.html', { 'amisad-demo-state': '{"s001_match":"<b>m&1"}' });
  assert.deepEqual($('#notebook').children.map((chip) => chip.innerHTML), ['<b>s001 match</b> &lt;b>m&amp;1']);
});

test('the shared script holds the Safari 13.1 baseline of the data-view pages', () => {
  const text = fs.readFileSync(SCRIPT, 'utf8');
  assert.doesNotMatch(text, /^\s*(import|export)\b/m, 'a plain script, not a module');
  for (const api of ['replaceAll(', '.at(', 'structuredClone(']) assert.ok(!text.includes(api), api);
});

// A page for the question: only the parts of the document that question.js uses.
function questionPage() {
  const listeners = [];
  const element = () => {
    const el = { style: {}, attributes: {}, children: [], parent: null, hidden: false, value: '', textContent: '', id: '',
      setAttribute(name, value) { el.attributes[name] = value; },
      appendChild(child) { child.parent = el; el.children.push(child); },
      removeChild(child) { el.children.splice(el.children.indexOf(child), 1); },
      focus() { document.activeElement = el; } };
    return el;
  };
  const document = { createElement: element, body: element(),
    addEventListener: (_, fn) => listeners.push(fn),
    removeEventListener: (_, fn) => listeners.splice(listeners.indexOf(fn), 1) };
  const context = vm.createContext({ document });
  vm.runInContext(read('common/question.js'), context, { filename: 'question.js' });
  const opener = element();
  opener.focus();
  const all = (el) => [el].concat(...el.children.map(all));
  const page = {
    opener, document, listeners,
    ask: () => vm.runInContext('amis_ad_question', context).ask('Reset?'),
    find: (test) => all(document.body).find(test),
    key(key) {
      const event = { key, target: document.activeElement, preventDefault() {}, stopPropagation() {} };
      listeners.slice().forEach((fn) => fn(event));
    }
  };
  return page;
}
const settled = (answer) => Promise.race([answer, new Promise((resolve) => setImmediate(resolve, 'open'))]);

test('a console asks a numbered question before a reset, and only a typed CONFIRM is Yes', async () => {
  for (const file of ['by-act/ui/app.js', 'data-view/ui/actions.js', 'data-view/ui/data.js']) {
    assert.doesNotMatch(read(file), /(^|[^.\w])(window\.)?confirm\(/m, file);
    assert.match(read(file), /if \(!await amis_ad_question\.ask\(/, file);
  }
  for (const html of ['by-act/ui/index.html', 'data-view/ui/actions.html', 'data-view/ui/data.html']) {
    assert.ok(read(html).includes('<script src="/common/question.js"></script>'), html);
  }

  for (const key of ['2', 'Escape']) {
    const page = questionPage();
    const answer = page.ask();
    const box = page.find((el) => el.attributes.role === 'dialog');
    assert.equal(box.attributes['aria-labelledby'], page.find((el) => el.textContent === 'Reset?').id);
    assert.equal(page.document.activeElement.textContent, '2 No');
    page.key(key);
    assert.equal(await settled(answer), false, key);
    assert.equal(page.document.activeElement, page.opener);
    assert.equal(page.document.body.children.length + page.listeners.length, 0, 'the question leaves nothing on the page');
  }

  const page = questionPage();
  const answer = page.ask();
  page.key('1');
  const word = page.document.activeElement;
  assert.equal(word.id, 'question-word');
  for (const wrong of ['', 'yes', 'confirm']) {
    word.value = wrong;
    page.key('Enter');
    assert.equal(await settled(answer), 'open', wrong);
  }
  assert.equal(word.attributes['aria-invalid'], 'true');
  page.key('Tab');
  assert.equal(page.document.activeElement.textContent, '1 Yes');
  page.key('Tab');
  page.key('Tab');
  assert.equal(page.document.activeElement, word, 'Tab keeps the focus in the question');
  word.value = 'CONFIRM';
  page.key('Enter');
  assert.equal(await settled(answer), true);
});
