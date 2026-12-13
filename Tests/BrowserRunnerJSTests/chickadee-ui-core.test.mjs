// Unit tests for the core of Public/chickadee-ui.js — the module loaded from
// BaseLayout on EVERY page, and the one with the fewest tests relative to its
// reach.
//
// This covers the utilities the rest of the frontend is built on: escaping,
// the CSRF token, the shared fetch-error extractor, and the JSON fetch
// wrapper.
//
// NOT covered here: the pane swap, which moved to surface-swap.js. Its
// behaviour, including the re-wire of the edit half (#1957), is covered by
// swap-half.test.mjs and refresh-edit-surface.test.mjs.
//
// Each of these exists because it replaced drifted copies — escapeHtml
// replaced per-file variants that disagreed on which characters they escaped,
// extractErrorMessage replaced two copies flowing through the same slot (one
// parsing JSON, the other scraping the Leaf error page). A shared
// implementation only helps while it stays correct, and nothing was checking.

import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import path from 'node:path';
import vm from 'node:vm';

const source = await fs.readFile(path.resolve('Public/chickadee-ui.js'), 'utf8');

function load({ meta = null, csrfField = null, fetchImpl } = {}) {
  const created = [];
  const doc = {
    readyState: 'complete',
    querySelector: (sel) => {
      if (sel === 'meta[name="csrf-token"]') return meta === null ? null : { content: meta };
      if (sel === 'input[name="_csrf"]') return csrfField === null ? null : { value: csrfField };
      return null;
    },
    querySelectorAll: () => [],
    createElement: (tag) => {
      const el = { tagName: tag.toUpperCase(), textContent: '', type: '', attrs: {},
        setAttribute(n, v) { this.attrs[n] = v; }, appendChild() {}, addEventListener() {} };
      created.push(el);
      return el;
    },
    addEventListener() {},
    body: { appendChild() {}, addEventListener() {} },
  };

  const warnings = [];
  const sandbox = { document: doc, Promise, JSON, Object, Error, Array, String, setTimeout,
    console: { error() {}, warn: (...args) => warnings.push(args.join(' ')) } };
  if (fetchImpl) sandbox.fetch = fetchImpl;
  sandbox.window = sandbox;
  sandbox.self = sandbox;
  vm.createContext(sandbox);
  vm.runInContext(source, sandbox);
  return { UI: sandbox.ChickadeeUI, created, doc, warnings };
}

const UI = load().UI;

// ── Escaping ────────────────────────────────────────────────────────────────

test('escapeHtml covers all five characters, and escapeAttr is the same function', () => {
  assert.equal(UI.escapeHtml('<a href="x">O\'Brien & co</a>'),
    '&lt;a href=&quot;x&quot;&gt;O&#39;Brien &amp; co&lt;/a&gt;');
  // The per-file copies this replaced disagreed on " and ': both are escaped.
  assert.equal(UI.escapeAttr('"\''), '&quot;&#39;');
});

test('escaping is ampersand-first, so an escape is never double-escaped wrong', () => {
  assert.equal(UI.escapeHtml('&lt;'), '&amp;lt;');
});

test('null and undefined escape to the empty string rather than "null"', () => {
  assert.equal(UI.escapeHtml(null), '');
  assert.equal(UI.escapeHtml(undefined), '');
  assert.equal(UI.escapeHtml(0), '0');
});

// ── CSRF token ──────────────────────────────────────────────────────────────

test('the CSRF token comes from the meta tag, falling back to the hidden field', () => {
  assert.equal(load({ meta: 'from-meta', csrfField: 'from-field' }).UI.getCsrfToken(), 'from-meta');
  assert.equal(load({ meta: null, csrfField: 'from-field' }).UI.getCsrfToken(), 'from-field');
  assert.equal(load({}).UI.getCsrfToken(), '', 'a page with neither yields "" rather than undefined');
});

// ── Error extraction ────────────────────────────────────────────────────────

test('a JSON error body is read by reason, then error, then message', () => {
  assert.equal(UI.extractErrorMessage('{"reason":"Name is required"}'), 'Name is required');
  assert.equal(UI.extractErrorMessage('{"error":"nope"}'), 'nope');
  assert.equal(UI.extractErrorMessage('{"message":"also nope"}'), 'also nope');
  assert.equal(UI.extractErrorMessage('{"reason":"first","error":"second"}'), 'first');
});

test('the Leaf error page is scraped for its message', () => {
  const page = '<html><body><p class="error-message">Assignment not found</p></body></html>';
  assert.equal(UI.extractErrorMessage(page), 'Assignment not found');
});

// The scrape strips tags to a FIXPOINT, so a nested fragment cannot survive
// one pass and reassemble into markup at the sink.
test('tag stripping is run to a fixpoint', () => {
  const page = '<p class="error-message">a<scr<script>ipt>b</p>';
  const out = UI.extractErrorMessage(page);
  assert.ok(!out.includes('<'), `nothing tag-like survives: ${out}`);
});

// Entities decode with &amp; LAST, so "&amp;lt;" becomes "&lt;" — one level —
// and never "<". Decoding &amp; first would re-create markup from text that
// was already safely escaped.
test('entity decoding is one level, ampersand last', () => {
  assert.equal(UI.extractErrorMessage('<p class="error-message">&amp;lt;script&amp;gt;</p>'), '&lt;script&gt;');
  assert.equal(UI.extractErrorMessage('<p class="error-message">a &amp; b</p>'), 'a & b');
});

test('an unrecognized body is returned, truncated past 200 characters', () => {
  assert.equal(UI.extractErrorMessage('plain text'), 'plain text');
  const long = 'x'.repeat(500);
  const out = UI.extractErrorMessage(long);
  assert.equal(out.length, 201);
  assert.ok(out.endsWith('…'));
});

test('an empty body extracts to the empty string', () => {
  assert.equal(UI.extractErrorMessage(''), '');
  assert.equal(UI.extractErrorMessage(null), '');
});

// errorMessage is what a person reads (UI audit #3424, U7): the server's
// reason, else a sentence that says what to do. Never a status, a proxy's
// HTML page or raw JSON.
test('errorMessage shows the server reason from JSON or the error page', () => {
  assert.equal(UI.errorMessage('{"error":true,"reason":"Name is required"}'), 'Name is required');
  assert.equal(UI.errorMessage('{"message":"also nope"}'), 'also nope');
  assert.equal(UI.errorMessage('<html><p class="error-message">Assignment not found</p></html>'),
    'Assignment not found');
});

test('errorMessage falls back to a next step for HTML, raw JSON, long or empty bodies', () => {
  const retry = 'Try again.';
  assert.equal(UI.RETRY_TEXT, retry);
  assert.equal(UI.errorMessage('<html><body><h1>502 Bad Gateway</h1></body></html>'), retry);
  assert.equal(UI.errorMessage('{"error":true}'), retry, 'a non-string field is not a reason');
  assert.equal(UI.errorMessage('{"detail":"x"}'), retry, 'raw JSON is never shown');
  assert.equal(UI.errorMessage('upstream connect error'), retry, 'plain text from a proxy is not a reason');
  assert.equal(UI.errorMessage('line one\nline two'), retry, 'a stack trace is not a reason');
  assert.equal(UI.errorMessage(''), retry);
  assert.equal(UI.errorMessage(null, 'Choose a file.'), 'Choose a file.');
  assert.equal(UI.errorMessage('', ''), '', 'an empty fallback means no reason');
});

// ── fetchJSON ───────────────────────────────────────────────────────────────

function fetchHarness(response) {
  const calls = [];
  const impl = (url, opts) => {
    calls.push({ url, opts });
    return Promise.resolve(response);
  };
  return { calls, impl };
}

test('a body is JSON-encoded and declared, and the CSRF token rides the header', async () => {
  const h = fetchHarness({ ok: true, status: 200, json: () => Promise.resolve({ ok: 1 }) });
  const { UI: ui } = load({ meta: 'tok', fetchImpl: h.impl });

  const result = await ui.fetchJSON('/x', { method: 'PUT', body: { a: 1 } });
  assert.deepEqual(result, { ok: 1 });
  assert.equal(h.calls[0].opts.method, 'PUT');
  assert.equal(h.calls[0].opts.headers['Content-Type'], 'application/json');
  assert.equal(h.calls[0].opts.headers['x-csrf-token'], 'tok');
  assert.equal(h.calls[0].opts.body, '{"a":1}');
});

test('a GET sends no body and no Content-Type', async () => {
  const h = fetchHarness({ ok: true, status: 200, json: () => Promise.resolve(null) });
  const { UI: ui } = load({ meta: 'tok', fetchImpl: h.impl });

  await ui.fetchJSON('/x');
  assert.equal(h.calls[0].opts.method, 'GET');
  assert.equal(h.calls[0].opts.body, undefined);
  assert.equal(h.calls[0].opts.headers['Content-Type'], undefined);
});

test('an explicit csrfToken wins over the page token', async () => {
  const h = fetchHarness({ ok: true, status: 204 });
  const { UI: ui } = load({ meta: 'page-token', fetchImpl: h.impl });

  await ui.fetchJSON('/x', { method: 'DELETE', csrfToken: 'explicit' });
  assert.equal(h.calls[0].opts.headers['x-csrf-token'], 'explicit');
});

test('204 resolves to null rather than failing to parse an empty body', async () => {
  const h = fetchHarness({ ok: true, status: 204 });
  const { UI: ui } = load({ fetchImpl: h.impl });
  assert.equal(await ui.fetchJSON('/x', { method: 'DELETE' }), null);
});

test('a non-JSON success body resolves to null rather than throwing', async () => {
  const h = fetchHarness({ ok: true, status: 200, json: () => Promise.reject(new Error('not json')) });
  const { UI: ui } = load({ fetchImpl: h.impl });
  assert.equal(await ui.fetchJSON('/x'), null);
});

test('a failure rejects with the SERVER message, not a bare status', async () => {
  const h = fetchHarness({ ok: false, status: 422, text: () => Promise.resolve('{"reason":"Name is required"}') });
  const { UI: ui } = load({ fetchImpl: h.impl });

  await assert.rejects(() => ui.fetchJSON('/x', { method: 'POST', body: {} }),
    /Name is required/);
});

// The status is for the console, not the page (UI audit #3424): the message
// with no server reason says what to do instead.
test('a failure with an unreadable body rejects with a next step and logs the status', async () => {
  const h = fetchHarness({ ok: false, status: 500, text: () => Promise.resolve('') });
  const { UI: ui, warnings } = load({ fetchImpl: h.impl });
  await assert.rejects(() => ui.fetchJSON('/x'), (err) => {
    assert.equal(err.message, 'Try again.');
    assert.ok(!/500/.test(err.message), 'the status is not in the message');
    return true;
  });
  assert.ok(warnings.some((w) => w.includes('HTTP 500')), `the status is logged: ${warnings}`);
});

test('a network failure rejects with plain text, not the browser exception', async () => {
  const { UI: ui, warnings } = load({ fetchImpl: () => Promise.reject(new TypeError('Load failed')) });
  await assert.rejects(() => ui.fetchJSON('/x'), (err) => {
    assert.equal(err.message, 'The server could not be reached. Check the connection and try again.');
    return true;
  });
  assert.ok(warnings.some((w) => w.includes('unreachable')), `the failure is logged: ${warnings}`);
});

// ── setStatus ───────────────────────────────────────────────────────────────
//
// The one status-line setter, which replaced six drifted copies. Its whole job
// is that the three state classes are mutually exclusive: leaving a stale one
// behind is how a status line reads green while saying something failed.

function statusEl() {
  const el = { textContent: 'stale', classes: new Set(['text-error']) };
  el.classList = {
    add: (...c) => c.forEach((n) => el.classes.add(n)),
    remove: (...c) => c.forEach((n) => el.classes.delete(n)),
  };
  return el;
}

test('a status kind replaces the previous one rather than stacking', () => {
  const el = statusEl();
  UI.setStatus(el, 'Saved.', 'ok');
  assert.equal(el.textContent, 'Saved.');
  assert.deepEqual([...el.classes], ['text-ok'], 'the stale error class must not survive');
});

test('error, ok/success and everything else map to the three classes', () => {
  const cases = [['error', 'text-error'], ['ok', 'text-ok'], ['success', 'text-ok'],
    ['info', 'text-quiet'], [undefined, 'text-quiet']];
  for (const [kind, expected] of cases) {
    const el = statusEl();
    UI.setStatus(el, 'x', kind);
    assert.deepEqual([...el.classes], [expected], String(kind));
  }
});

test('an empty message clears the text rather than printing "undefined"', () => {
  const el = statusEl();
  UI.setStatus(el, '', 'info');
  assert.equal(el.textContent, '');
  UI.setStatus(el, undefined, 'info');
  assert.equal(el.textContent, '');
});

test('a missing element is a no-op, not a throw', () => {
  UI.setStatus(null, 'x', 'ok');
});
