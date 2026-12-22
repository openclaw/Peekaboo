import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { articleFromHTML, buildDocsFixture } from './docs-site-fixture.mjs';

test('wide command tables scroll independently of the page', (t) => {
  const markdown = readFileSync(new URL('../docs/commands/window.md', import.meta.url), 'utf8');
  const html = buildDocsFixture(t, { 'index.md': markdown }).readPage();
  const article = articleFromHTML(html);
  assert.match(article, /<div class="table-scroll"[^>]*tabindex="0"[^>]*><table>.*<th>Key options<\/th>.*<\/table><\/div>/s);
  assert.match(html, /\.table-scroll\s*\{[^}]*overflow-x:\s*auto/);
});

test('smart-select metadata rows keep source, key, and purpose', (t) => {
  const markdown = readFileSync(new URL('../docs/window-screenshot-smart-select.md', import.meta.url), 'utf8');
  const article = articleFromHTML(buildDocsFixture(t, { 'index.md': markdown }).readPage());
  const table = article.match(/<table>[\s\S]*?<\/table>/)?.[0];
  assert.ok(table, 'metadata table missing');
  const rows = [...table.matchAll(/<tr>([\s\S]*?)<\/tr>/g)];
  assert.ok(rows.length >= 2);
  for (const row of rows) {
    const cells = row[1].match(/<t[dh]\b/g) ?? [];
    assert.equal(cells.length, 3, row[1]);
  }
  assert.match(table, /<td><code>kCGWindowLayer<\/code><\/td>/);
  assert.match(table, /<td><code>CGWindowListCopyWindowInfo<\/code><\/td>[\s\S]*<td><code>kCGWindowLayer<\/code><\/td>/);
  assert.match(table, /<td><code>isExcludedFromWindowsMenu<\/code><\/td>/);
});
