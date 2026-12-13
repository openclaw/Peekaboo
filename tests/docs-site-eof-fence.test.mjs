import assert from 'node:assert/strict';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { buildDocsFixture } from './docs-site-fixture.mjs';

const builder = fileURLToPath(new URL('../scripts/build-docs-site.mjs', import.meta.url));

function renderFence(t, markdown) {
  return buildDocsFixture(t, { 'index.md': markdown }, { builder, timeout: 0 }).readPage();
}

for (const closed of [false, true]) {
  test(`fenced code survives ${closed ? 'an explicit closer' : 'the end of its document'}`, (t) => {
    const html = renderFence(t, '# Fixture\n\n```bash\npeekaboo --help\n' + (closed ? '```\n' : ''));
    assert.match(html, /<pre><code class="language-bash">/);
    const code = html.match(/<pre><code[^>]*>([\s\S]*?)<\/code><\/pre>/)?.[1];
    assert.equal(code, '<span class="hl-cmd">peekaboo</span> <span class="hl-f">--help</span>' + (closed ? '' : '\n'));
  });
}

for (const closed of [false, true]) {
  test(`literal HTML stays code at ${closed ? 'an explicit closer' : 'document EOF'}`, (t) => {
    const source = '<article title="example">A & B</article>';
    const html = renderFence(t, '# Fixture\n\n```text\n' + source + (closed ? '\n```\n' : ''));
    const code = html.match(/<pre><code[^>]*>([\s\S]*?)<\/code><\/pre>/)?.[1];
    assert.equal(code, '&lt;article title=&quot;example&quot;&gt;A &amp; B&lt;/article&gt;');
  });
}
