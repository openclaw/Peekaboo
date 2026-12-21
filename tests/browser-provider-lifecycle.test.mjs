import assert from 'node:assert/strict';
import { once } from 'node:events';
import test from 'node:test';
import { devtoolsFixture } from './fixtures/devtools-websocket.mjs';
import { BrowserManager, McpServer, ServerConfig } from './browser-provider-fixture.mjs';

const { BrowserManager: UnpatchedBrowserManager } = await import(
  '../node_modules/chrome-devtools-mcp/out/Default/gen/src/BrowserManager.js?unpatched-retry-regression');

async function provider(endpoint) {
  const config = ServerConfig.create({
    cliArgs: { usageStatistics: false, devtoolsComments: false, wsEndpoint: endpoint }, fileArgs: {}, env: {},
  });
  const manager = new BrowserManager(config);
  const server = await McpServer.from(config, {browserManager: manager});
  return {manager, server, verify: server.server._registeredTools.peekaboo_browser_connect.handler};
}

test('an expired connection deadline never starts a handshake', {timeout: 15_000}, async () => {
  const fixture = await devtoolsFixture();
  let owner;
  try {
    owner = await provider(fixture.endpoint);
    await assert.rejects(owner.manager.ensureBrowser(0), error => {
      assert.match(error.cause?.message, /timed out before starting the WebSocket handshake/);
      return true;
    });
    await assert.rejects(owner.manager.ensureBrowser(), /reconnect explicitly/);
    assert.equal(fixture.attaches, 0);
  } finally {
    await owner?.server.close();
    await fixture.close();
  }
});

test('transient upgrade failures never retry inside one provider owner', {timeout: 15_000}, async () => {
  const fixture = await devtoolsFixture({reset: true});
  let server;
  let negativeControl;
  try {
    const config = ServerConfig.create({
      cliArgs: { usageStatistics: false, devtoolsComments: false, wsEndpoint: fixture.endpoint }, fileArgs: {}, env: {},
    });
    assert.equal(config.resolved.idleTimeout, undefined, 'idle reconnects must remain disabled');
    negativeControl = new UnpatchedBrowserManager(config);
    await assert.rejects(negativeControl.ensureBrowser());
    assert.equal(fixture.attaches, 3, 'the unpatched manager must reproduce the transient retries');
    await negativeControl.close();

    const owner = await provider(fixture.endpoint);
    server = owner.server;
    const result = await owner.verify({});
    assert.equal(result.isError, true);
    assert.equal(fixture.attaches, 4, 'the patched manager must make exactly one upgrade attempt');
    assert.deepEqual(await owner.verify({}), result);
    assert.equal((await server.server._registeredTools.list_pages.handler({})).isError, true);
    owner.manager.abandonPendingAttempt();
    await assert.rejects(owner.manager.ensureBrowser(), /reconnect explicitly/);
    assert.equal(fixture.attaches, 4, 'later calls must retain the failed attempt');
  } finally {
    await server?.close();
    await negativeControl?.close();
    await fixture.close();
  }
});

test('ordinary provider calls retain the initial approval refusal', {timeout: 15_000}, async () => {
  const fixture = await devtoolsFixture({refuse: true});
  let server;
  try {
    const owner = await provider(fixture.endpoint);
    server = owner.server;
    const {verify} = owner;
    const result = await verify({});
    assert.equal(result.isError, true);
    assert.match(result.content[0].text, /403/);
    assert.equal((await server.server._registeredTools.list_pages.handler({})).isError, true);
    assert.equal((await server.server._registeredTools.list_pages.handler({})).isError, true);
    const concurrent = await Promise.all([
      server.server._registeredTools.list_pages.handler({}),
      server.server._registeredTools.list_pages.handler({}),
    ]);
    assert.ok(concurrent.every(result => result.isError));
    assert.equal(fixture.attaches, 1, 'ordinary calls must not reopen approval after the verifier failed');
    assert.deepEqual(await verify({}), result);
  } finally {
    await server?.close();
    await fixture.close();
  }
});

test('connection verification stops reporting success after the socket disconnects', {timeout: 15_000}, async () => {
  const fixture = await devtoolsFixture();
  let server;
  try {
    const owner = await provider(fixture.endpoint);
    server = owner.server;
    const {manager, verify} = owner;
    const verified = await verify({});
    assert.equal(verified.isError, undefined);
    assert.deepEqual(await verify({}), verified);
    const browser = await manager.ensureBrowser();
    const disconnected = once(browser, 'disconnected');
    fixture.drop();
    await disconnected;
    const stale = await verify({});
    assert.equal(stale.isError, true, 'a cached version is not proof of a live persistent connection');
    assert.match(stale.content[0].text, /disconnected/);
    assert.deepEqual(await verify({}), stale);
    assert.equal(fixture.attaches, 1, 'stale verification must not reconnect');
  } finally {
    await server?.close();
    await fixture.close();
  }
});
