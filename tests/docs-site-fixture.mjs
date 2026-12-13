import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const defaultBuilder = process.env.DOCS_SITE_BUILDER || fileURLToPath(new URL('../scripts/build-docs-site.mjs', import.meta.url));

export function buildDocsFixture(t, files, { builder = defaultBuilder, timeout = 10000 } = {}) {
  const root = mkdtempSync(path.join(tmpdir(), 'peekaboo-docs-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  for (const [relativePath, content] of Object.entries(files)) {
    const file = path.join(root, 'docs', relativePath);
    mkdirSync(path.dirname(file), { recursive: true });
    writeFileSync(file, content);
  }
  const result = spawnSync(process.execPath, [builder], { cwd: root, encoding: 'utf8', timeout });
  assert.equal(result.error, undefined);
  assert.equal(result.signal, null);
  assert.equal(result.status, 0, result.stderr || result.stdout);
  return {
    diagnostics: result.stderr,
    readPage: (relativePath = 'index.html') => readFileSync(path.join(root, '_site', relativePath), 'utf8'),
  };
}

export function articleFromHTML(html) {
  const article = html.match(/<article class="doc">([\s\S]*?)<\/article>/)?.[1];
  assert.notEqual(article, undefined, 'Generated page must contain its documentation article');
  return article;
}

export function renderCode(t, language, source) {
  const html = buildDocsFixture(t, {
    'index.md': `# Fixture\n\n\`\`\`${language}\n${source}\n\`\`\`\n`,
  }).readPage();
  const code = html.match(/<pre><code[^>]*>([\s\S]*?)<\/code><\/pre>/)?.[1];
  assert.ok(code !== undefined, 'missing rendered code block');
  // Remove only exact span wrappers that this renderer owns. Literal source
  // markup remains escaped until these wrappers have been removed.
  let text = code.replaceAll('</span>', '');
  for (const cls of ['hl-s', 'hl-c', 'hl-p', 'hl-f', 'hl-cmd', 'hl-n', 'hl-k', 'hl-m', 'hl-t']) {
    text = text.replaceAll(`<span class="${cls}">`, '');
  }
  const copyable = text.replace(/&quot;/g, '"').replace(/&#39;/g, "'")
    .replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&');
  assert.equal(copyable, source);
  return code;
}
