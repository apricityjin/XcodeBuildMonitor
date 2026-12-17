import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, realpathSync, rmSync, symlinkSync, existsSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { createInterface } from 'node:readline';
import { promisify } from 'node:util';
import { execFile } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';
import { createQuery, packageVersion } from '../lib/snapshot.mjs';

const root = fileURLToPath(new URL('..', import.meta.url));
const bin = process.env.XBM_TEST_BIN
  ? resolve(process.env.XBM_TEST_BIN)
  : join(root, 'bin', 'xbm.mjs');
const fixture = join(root, 'test', 'fixture-server.mjs');
const run = promisify(execFile);
const fixtureID = 'xbm_0123456789abcdef01234567';

function scratch(t) {
  const base = join(root, '.build');
  mkdirSync(base, { recursive: true });
  const dir = realpathSync(mkdtempSync(join(base, 'probe workspace ')));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

test('packed CLI reports its npm version', async () => {
  const { stdout, stderr } = await run(process.execPath, [bin, '--version']);
  assert.equal(stdout.trim(), packageVersion);
  assert.equal(stderr, '');
});

test('public xbm status --json reads native OS with an isolated empty workspace', { timeout: 8_000 }, async (t) => {
  assert.ok(existsSync(join(dirname(realpathSync(bin)), '..', 'native/bin/xbm-snapshot')), 'run npm run build:native first');
  const { stdout, stderr } = await run(process.execPath, [bin, 'status', '--json', '--workspace', scratch(t)]);
  assert.deepEqual(JSON.parse(stdout), { schema_version: 1, state: 'ok', builds: [] });
  assert.equal(stderr, '');
  assert.equal(stdout.trim().split('\n').length, 1);
});

test('real legacy JSON-RPC handshake with 2025-06-18 and the public xbm mcp executable', { timeout: 8_000 }, async (t) => {
  const child = spawn(process.execPath, [bin, 'mcp', '--workspace', scratch(t)], {
    stdio: ['pipe', 'pipe', 'pipe'],
  });
  const finished = once(child, 'exit');
  t.after(async () => {
    child.stdin.end();
    await finished;
  });
  let stderr = '';
  child.stderr.on('data', (data) => { stderr += data; });
  const rl = createInterface({ input: child.stdout });
  const iter = rl[Symbol.asyncIterator]();
  const send = (message) => child.stdin.write(JSON.stringify({ jsonrpc: '2.0', ...message }) + '\n');
  async function request(id, method, params) {
    send({ id, method, params });
    const next = await Promise.race([
      iter.next(),
      new Promise((_, reject) => {
        const timer = setTimeout(() => reject(new Error('MCP response timed out')), 5_000);
        timer.unref();
      }),
    ]);
    assert.equal(next.done, false);
    const message = JSON.parse(next.value);
    assert.equal(message.jsonrpc, '2.0');
    assert.equal(message.id, id);
    assert.equal(message.error, undefined);
    return message.result;
  }

  const init = await request(1, 'initialize', {
    protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'strict-legacy-probe', version: '1' },
  });
  assert.equal(init.protocolVersion, '2025-06-18');
  assert.deepEqual(init.serverInfo, { name: 'xbm', version: packageVersion });
  send({ method: 'notifications/initialized' });
  const { tools } = await request(2, 'tools/list', {});
  assert.deepEqual(tools.map((tool) => tool.name).sort(), ['get_build_status', 'list_builds']);
  assert.ok(tools.every((tool) => tool.annotations.readOnlyHint === true && tool.annotations.destructiveHint === false));
  const listed = await request(3, 'tools/call', { name: 'list_builds', arguments: {} });
  assert.deepEqual(listed.structuredContent, { schema_version: 1, state: 'ok', builds: [] });
  const absent = await request(4, 'tools/call', { name: 'get_build_status', arguments: { id: fixtureID } });
  assert.deepEqual(absent.structuredContent, { schema_version: 1, state: 'not_running_or_not_visible', build: null });
  assert.equal(stderr, '');
});

test('public xbm mcp negotiates the modern protocol with the official SDK', { timeout: 8_000 }, async (t) => {
  const client = new Client({ name: 'xbm-native-probe', version: '1.0.0' }, { versionNegotiation: { mode: { pin: '2026-07-28' } } });
  const transport = new StdioClientTransport({
    command: process.execPath, args: [bin, 'mcp', '--workspace', scratch(t)], stderr: 'pipe',
  });
  let stderr = '';
  transport.stderr.on('data', (data) => { stderr += data; });
  t.after(() => client.close());
  await client.connect(transport, { timeout: 5_000 });
  assert.equal(client.getNegotiatedProtocolVersion(), '2026-07-28');
  assert.equal(client.getServerVersion().version, packageVersion);
  const { tools } = await client.listTools();
  assert.deepEqual(tools.map((tool) => tool.name).sort(), ['get_build_status', 'list_builds']);
  const result = await client.callTool({ name: 'list_builds', arguments: {} });
  assert.deepEqual(result.structuredContent, { schema_version: 1, state: 'ok', builds: [] });
  const one = await client.callTool({ name: 'get_build_status', arguments: { id: fixtureID } });
  assert.equal(one.structuredContent.state, 'not_running_or_not_visible');
  assert.equal(stderr, '');
});

test('real official v2 SDK stdio handshake, positive status, unknown stage, privacy and scope', { timeout: 12_000 }, async (t) => {
  const scratchRoot = scratch(t);
  const workspace = join(scratchRoot, 'owned project');
  const other = join(scratchRoot, 'owned project sibling');
  mkdirSync(workspace);
  mkdirSync(other);
  symlinkSync(other, join(workspace, 'escape'));
  const client = new Client({ name: 'xbm-real-sdk-test', version: '1.0.0' }, { versionNegotiation: { mode: { pin: '2026-07-28' } } });
  const transport = new StdioClientTransport({
    command: process.execPath, args: [fixture, workspace], stderr: 'pipe',
  });
  let stderr = '';
  transport.stderr.on('data', (data) => { stderr += data; });
  const clientErrors = [];
  client.onerror = (error) => clientErrors.push(String(error));
  t.after(() => client.close());
  await client.connect(transport, { timeout: 5_000 });
  assert.equal(client.getServerVersion().name, 'xbm');
  assert.equal(client.getNegotiatedProtocolVersion(), '2026-07-28');
  assert.equal(client.getServerVersion().version, packageVersion);
  const { tools } = await client.listTools();
  assert.deepEqual(tools.map((tool) => tool.name).sort(), ['get_build_status', 'list_builds']);
  const all = await client.callTool({ name: 'list_builds', arguments: {} });
  assert.equal(all.structuredContent.builds.length, 2);
  assert.deepEqual(all.structuredContent.builds[1].progress, { state: 'unknown', stage: null });
  assert.doesNotMatch(JSON.stringify(all), /XBMSENSITIVE_FIXTURE|41761|raw_log|\"argv\"|\"env\"/);
  const one = await client.callTool({ name: 'get_build_status', arguments: { id: fixtureID } });
  assert.equal(one.structuredContent.state, 'running');
  assert.equal(one.structuredContent.build.id, fixtureID);
  assert.equal(one.structuredContent.build.progress.stage, 'compiling');
  for (const outside of [other, join(workspace, 'escape')]) {
    const denied = await client.callTool({ name: 'get_build_status', arguments: { id: fixtureID, workspace: outside } });
    assert.deepEqual(denied.structuredContent, { schema_version: 1, state: 'unavailable', reason: 'outside_workspace', build: null });
    assert.ok(!JSON.stringify(denied).includes(outside));
  }
  assert.equal(stderr, '');
  assert.deepEqual(clientErrors, []);
});

test('backend failure is explicit and untrusted exceptions never escape', async () => {
  const query = createQuery({ snapshot: async () => { throw new Error('XBMSENSITIVE_FIXTURE'); } });
  const result = await query({});
  assert.deepEqual(result, { schema_version: 1, state: 'unavailable', reason: 'snapshot_unavailable', builds: [] });
});


test('server does not follow a replaced workspace scope into another tree', async (t) => {
  const dir = scratch(t);
  const restricted = join(dir, 'again');
  const other = join(dir, 'other');
  mkdirSync(restricted);
  mkdirSync(other);
  const query = createQuery({ base: restricted, snapshot: async () => assert.fail('must not sample') });
  rmSync(restricted, { recursive: true });
  symlinkSync(other, restricted);
  assert.deepEqual(await query({}), { schema_version: 1, state: 'unavailable', reason: 'invalid_workspace', builds: [] });
});
