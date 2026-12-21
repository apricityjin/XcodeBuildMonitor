import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn, execFile } from 'node:child_process';
import { mkdir, mkdtemp, readFile, readdir, rm, stat, symlink } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Writable } from 'node:stream';
import { setTimeout as delay } from 'node:timers/promises';
import { promisify } from 'node:util';
import { BuildUsageError, parseBuildArguments, runTrackedBuild } from '../lib/tracked-build.mjs';

const run = promisify(execFile);
const captures = () => {
  const chunks = [];
  return [new Writable({ write(chunk, _, done) { chunks.push(chunk); done(); } }),
    () => Buffer.concat(chunks).toString()];
};

async function temp(t) {
  const work = await mkdtemp(join(tmpdir(), 'xbm-tracked-test-'));
  t.after(() => rm(work, { recursive: true, force: true }));
  return work;
}

async function session(work) {
  const directory = join(work, 'sessions');
  const names = (await readdir(directory)).filter(name => name.endsWith('.json'));
  assert.equal(names.length, 1);
  const file = join(directory, names[0]);
  const data = JSON.parse(await readFile(file, 'utf8'));
  assert.equal((await stat(file)).mode & 0o777, 0o600);
  assert.equal((await stat(directory)).mode & 0o777, 0o700);
  assert.equal(names[0], data.id + '.json');
  return data;
}

async function until(predicate) {
  for (let n = 0; n < 100; n++) {
    const outcome = await predicate().catch(() => undefined);
    if (outcome) return outcome;
    await delay(30);
  }
  assert.fail('pending session change not observed');
}

test('build wrapper validates stable project identity and keeps argv opaque after --', () => {
  const meta = ['--project-id', 'org.sample.app', '--project-name', 'My iOS App'];
  assert.deepEqual(parseBuildArguments([...meta, '--variant', 'QA', '--', '-scheme', 'space; echo unsafe', 'test']),
    { projectID: 'org.sample.app', projectName: 'My iOS App', variant: 'QA', args: ['-scheme', 'space; echo unsafe', 'test'] });
  for (const args of [[], [...meta, '--'], [...meta, ...meta, '--', 'build'],
    ['--project-id', '../app', '--project-name', 'App', '--', 'build'],
    ['--project-id', 'app', '--project-name', '../App', '--', 'build']]) {
    assert.throws(() => parseBuildArguments(args), BuildUsageError);
  }
});

test('one session is observable during build, preserves exit and forwards both streams unchanged', async t => {
  const work = await temp(t);
  const [stdout, getOut] = captures();
  const [stderr, getErr] = captures();
  const expected = "SwiftCompile normal arm64 Compiling\\ A.swift,\\ File\\ Name.swift /tmp/A.swift /tmp/File\\ Name.swift (in target 'A' from project 'A')\n"
    + "SwiftCompile normal arm64 /tmp/File\\ Name.swift (in target 'A' from project 'A')\n";
  const err = '/private/x.swift:5:12: error: invalid fixture\n';
  const fixture = "process.stdout.write(" + JSON.stringify(expected.slice(0, 30)) + ");setTimeout(()=>{process.stdout.write(" +
    JSON.stringify(expected.slice(30)) + ");process.stderr.write(" + JSON.stringify(err) +
    ");process.stderr.write('xcodebuild: error: token=private-value\\n');},40);setTimeout(()=>process.exit(65),1400)";
  const promise = runTrackedBuild({ projectID: 'org.fixture', projectName: 'Fixture', variant: 'QA',
    args: ['-e', fixture, '--', '-authenticationKeyPath', 'do-not-persist'] },
  { executable: process.execPath, dataDirectory: work, stdout, stderr });
  const live = await until(async () => {
    const current = await session(work);
    return current.stage === 'compiling' ? current : undefined;
  });
  assert.equal(live.endedAt, undefined);
  assert.equal(live.result, undefined);
  assert.equal(live.latestFile, 'File Name.swift');
  assert.equal(live.compileTasks, 1);
  assert.ok(live.pid > 1);
  assert.equal(live.runnerPID, process.pid);
  assert.doesNotThrow(() => process.kill(live.pid, 0));
  assert.equal(await promise, 65);
  const final = await session(work);
  assert.equal(final.version, 1);
  assert.equal(final.id, live.id);
  assert.equal(final.result, 'failed');
  assert.equal(final.projectID, 'org.fixture');
  assert.equal(final.variant, 'QA');
  assert.ok(final.endedAt >= final.startedAt);
  assert.deepEqual(final.errors, [err.trimEnd(), '[redacted diagnostic]']);
  assert.doesNotMatch(JSON.stringify(final), /do-not-persist|private-value/);
  assert.equal(getOut(), expected);
  assert.equal(getErr(), err + 'xcodebuild: error: token=private-value\n');
});

test('successful build stores no diagnostics, even if a child prints error-like text', async t => {
  const work = await temp(t);
  const [stdout] = captures();
  const [stderr] = captures();
  const code = await runTrackedBuild({ projectID: 'app', projectName: 'App',
    args: ['-e', "console.error('error: prior step'); console.log('Ld app')"] },
  { executable: process.execPath, dataDirectory: work, stdout, stderr });
  assert.equal(code, 0);
  assert.equal((await session(work)).result, 'succeeded');
  assert.deepEqual((await session(work)).errors, []);
  assert.equal((await session(work)).stage, 'linking');
});

test('session directory symlinks are rejected without changing the underlying build', async t => {
  const work = await temp(t);
  const destination = join(work, 'destination');
  await mkdir(destination, { mode: 0o700 });
  await symlink(destination, join(work, 'sessions'));
  const [stdout, getOut] = captures();
  const [stderr, getErr] = captures();
  const code = await runTrackedBuild({ projectID: 'app', projectName: 'App', args: ['-e', "console.log('build still ran')"] },
    { executable: process.execPath, dataDirectory: work, stdout, stderr });
  assert.equal(code, 0);
  assert.equal(getOut(), 'build still ran\n');
  assert.match(getErr(), /monitor recording is unavailable/);
  assert.deepEqual(await readdir(destination), []);
});

test('CLI invalid build metadata does not start xcodebuild or create a session', async t => {
  const work = await temp(t);
  const cli = new URL('../bin/xbm.mjs', import.meta.url);
  await assert.rejects(run(process.execPath, [cli.pathname, 'build', '--', 'build'], {
    env: { ...process.env, XBM_DATA_DIR: work },
  }), { code: 2 });
  assert.deepEqual(await readdir(work), []);
});

test('interruption forwards to the owned child and records stopped', async t => {
  const work = await temp(t);
  const module = new URL('../lib/tracked-build.mjs', import.meta.url);
  const runner = "const {runTrackedBuild}=await import(" + JSON.stringify(module.href) +
    ");process.exitCode=await runTrackedBuild({projectID:'app',projectName:'App',args:['-e','setInterval(()=>{},500)']},{executable:process.execPath});";
  const wrapper = spawn(process.execPath, ['--input-type=module', '-e', runner], {
    env: { ...process.env, XBM_DATA_DIR: work }, stdio: 'ignore',
  });
  const done = new Promise(resolve => wrapper.once('close', resolve));
  t.after(() => { if (wrapper.exitCode === null) wrapper.kill(); });
  await until(async () => (await session(work)).pid);
  wrapper.kill('SIGTERM');
  assert.equal(await done, 143);
  assert.equal((await session(work)).result, 'stopped');
});
