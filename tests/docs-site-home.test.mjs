import assert from 'node:assert/strict';
import test from 'node:test';
import { articleFromHTML, buildDocsFixture } from './docs-site-fixture.mjs';

test('only a page with the home layout gets the start page', (t) => {
  const site = buildDocsFixture(t, {
    'index.md': '---\nlayout: home\n---\n# Fixture\n\nIntro text.\n',
    'install.md': '# Install\n\nSteps.\n',
  });
  const home = site.readPage();
  assert.match(home, /<body class="home">/);
  assert.match(home, /class="home-hero"/);
  assert.match(home, /src="\.\/demo\/calculator-see\.png"[^>]* alt="[^"]+"/);
  assert.match(articleFromHTML(home), /Intro text\./);
  const install = site.readPage('install.html');
  assert.doesNotMatch(install, /class="home-hero"|<body class="home">/);
  assert.match(install, /<h1>Install<\/h1>/);
});

test('code marks do not leak into page titles', (t) => {
  const site = buildDocsFixture(t, {
    'index.md': '# Fixture\n',
    'commands/click.md': '# `peekaboo click`\n\nBody.\n',
  });
  const html = site.readPage('commands/click.html');
  assert.match(html, /<title>peekaboo click — /);
  assert.match(html, /<h1>peekaboo click<\/h1>/);
  assert.match(html, /class="nav-link active"[^>]*>click</);
});
