import assert from 'node:assert/strict';
import test from 'node:test';
import { renderCode } from './docs-site-fixture.mjs';

test('string URLs stay strings while real comments stay comments', (t) => {
  const js = renderCode(
    t,
    'js',
    'const url = "https://example.com/a"; // see https://example.com\n/* "quoted" */',
  );
  assert.match(js, /class="hl-s">&quot;https:\/\/example.com\/a&quot;/);
  assert.match(js, /class="hl-c">\/\/ see https:\/\/example.com/);
  assert.match(js, /class="hl-c">\/\* &quot;quoted&quot; \*\//);

  const swift = renderCode(t, 'swift', 'let baseURL = URL(string: "https://api.x.ai/v1")!');
  assert.match(swift, /class="hl-s">&quot;https:\/\/api\.x\.ai\/v1&quot;/);
  assert.doesNotMatch(swift, /class="hl-c"/);
});
