import { readFileSync } from 'node:fs';
import { delimiter } from 'node:path';
import { fileURLToPath } from 'node:url';

const swift = readFileSync(new URL('../Core/PeekabooCore/Sources/PeekabooAgentRuntime/Browser/BrowserMCPProviderBootstrap.swift', import.meta.url), 'utf8');
const bootstrap = swift.match(/static let source = #"""\n([\s\S]*?)\n    """#/)[1].replace(/^    /gm, '');
process.env.PATH = fileURLToPath(new URL('../node_modules/.bin', import.meta.url)) + delimiter + process.env.PATH;
await import('data:text/javascript,' + encodeURIComponent(bootstrap.split('process.argv =')[0]));
const { McpServer } = await import('../node_modules/chrome-devtools-mcp/out/Default/gen/src/index.js');
const { BrowserManager } = await import('../node_modules/chrome-devtools-mcp/out/Default/gen/src/BrowserManager.js');
const { ServerConfig } = await import('../node_modules/chrome-devtools-mcp/out/Default/gen/src/config/ServerConfig.js');

export { bootstrap, BrowserManager, McpServer, ServerConfig };
