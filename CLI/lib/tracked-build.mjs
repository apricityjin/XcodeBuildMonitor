import { execFile, spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { closeSync, fsyncSync, lstatSync, mkdirSync, openSync, renameSync, unlinkSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, isAbsolute, join, resolve } from 'node:path';
import { StringDecoder } from 'node:string_decoder';
import { parseArgs, promisify } from 'node:util';

export class BuildUsageError extends Error {}
const run = promisify(execFile);
const maxLine = 32_768;
const maxErrors = 20;
const maxText = 1_024;
const sensitive = /(?:password|passwd|passphrase|secret|credentials?|token|auth[_-]?key|api[_-]?key|private[_-]?key|access[_-]?key|authorization|auth(?:entication)?key(?:path|id|issuerid))(?=$|[\s=:])|:\/\/[^\s/]+@|\bbearer\s+\S|(?:github_pat_|gh[pousr]_|xox[baprs]-)\w+/i;
const controls = /[\p{Cc}\p{Cf}]/u;
const ansi = /\x1b\[[0-?]*[ -/]*[@-~]/g;
const bounded = (value, size) => Buffer.byteLength(value) <= size
  ? value : Buffer.from(value).subarray(0, size).toString('utf8').replace(/\ufffd$/, '');
const printable = (value) => !controls.test(value) && !sensitive.test(value);

function label(value, required) {
  return typeof value === 'string' && value.length <= 96 && !!value.trim()
    && printable(value) && !/[\\/]/.test(value) && Buffer.byteLength(value) <= 192
    || (!required && value === undefined);
}

export function parseBuildArguments(args) {
  const separator = args.indexOf('--');
  if (separator < 0 || separator === args.length - 1) throw new BuildUsageError();
  const { values } = parseArgs({
    args: args.slice(0, separator),
    options: { 'project-id': { type: 'string', multiple: true }, 'project-name': { type: 'string', multiple: true }, variant: { type: 'string', multiple: true } },
  });
  if (Object.values(values).some(list => list.length !== 1)) throw new BuildUsageError();
  const projectID = values['project-id']?.[0];
  const projectName = values['project-name']?.[0];
  const variant = values.variant?.[0];
  if (!/^[a-z0-9][a-z0-9._-]{0,79}$/.test(projectID ?? '') ||
      !label(projectName, true) || !label(variant, false)) throw new BuildUsageError();
  return { projectID, projectName, variant, args: args.slice(separator + 1) };
}

const stageByCommand = new Map(Object.entries({
  Resolve: 'preparing_dependencies', Fetching: 'preparing_dependencies', Updating: 'preparing_dependencies', Prepare: 'preparing_dependencies',
  ComputePackagePrebuildTargetDependencyGraph: 'preparing', ComputeTargetDependencyGraph: 'preparing',
  GatherProvisioningInputs: 'preparing', CreateBuildDescription: 'preparing', CreateBuildOperation: 'preparing', CreateBuildRequest: 'preparing',
  SendProjectDescription: 'preparing', ExecuteExternalTool: 'preparing',
  CompileC: 'compiling', CompileSwift: 'compiling', SwiftCompile: 'compiling', SwiftEmitModule: 'compiling',
  SwiftDriver: 'compiling', ProcessPCH: 'compiling', CompileMetalFile: 'compiling', PrecompileModule: 'compiling', ScanDependencies: 'compiling',
  CompileAssetCatalog: 'processing_resources', CompileAssetCatalogVariant: 'processing_resources', CompileStoryboard: 'processing_resources',
  CompileXIB: 'processing_resources', ProcessInfoPlistFile: 'processing_resources', CpResource: 'processing_resources',
  Copy: 'processing_resources', CopySwiftLibs: 'processing_resources', LinkAssetCatalog: 'processing_resources',
  PhaseScriptExecution: 'running_script', Ld: 'linking', Libtool: 'linking', CreateUniversalBinary: 'linking',
  GenerateDSYMFile: 'packaging', Strip: 'packaging', ExtractAppIntentsMetadata: 'packaging', Touch: 'packaging',
  CodeSign: 'signing_and_validating', Validate: 'signing_and_validating', ValidateEmbeddedBinary: 'signing_and_validating',
  Testing: 'testing', Test: 'testing',
}));

function compileFile(line, command) {
  let file;
  if (command === 'SwiftCompile' || command === 'CompileSwift') {
    // Xcode 27 can print a shell-escaped summary followed by absolute file
    // arguments and a second, path-only headline for the same task.
    const title = line.match(/^\w+\s+normal\s+\S+\s+Compiling(\\ | )(.+?)(?: \(in target |$)/);
    if (title?.[1] === '\\ ') {
      const words = title[2].match(/(?:\\.|"[^"]*"|[^\s\\"])+/g) ?? [];
      file = words.map(word => word.replace(/\\(.)/g, '$1').replace(/^"|"$/g, ''))
        .filter(word => word.startsWith('/') && word.toLowerCase().endsWith('.swift')).at(-1);
    }
    file ??= title?.[2].split(', ').at(-1)?.replace(/\\ /g, ' ').replace(/^"|"$/g, '');
    if (!file?.toLowerCase().endsWith('.swift')) return;
  } else if (command === 'CompileC') {
    const words = line.match(/(?:\\.|"[^"]*"|[^\s\\"])+/g);
    if (!words || words[3] !== 'normal') return;
    file = words[2].replace(/\\(.)/g, '$1').replace(/^"|"$/g, '');
    if (!/\.(?:c|cc|cp|cpp|cxx|m|mm|s)$/i.test(file)) return;
  } else return;
  file = basename(file);
  return /^[^-][^"\\]*$/.test(file) && printable(file) && Buffer.byteLength(file) <= 192 ? file : undefined;
}

// No raw output is written to disk. Only top-level progress and error diagnostics are retained.
function diagnostic(value) {
  if (typeof value !== 'string') return;
  const line = value.replace(ansi, '').replace(/\s+/gu, ' ').trim();
  if (!line) return;
  return printable(line) ? bounded(line, maxText) : '[redacted diagnostic]';
}

function addError(state, message) {
  const clean = diagnostic(message);
  const normalized = clean?.replace(/^.*?\berror:\s*/i, '').toLowerCase();
  if (clean && state.errors.length < maxErrors && !state.errors.some(prior =>
    prior.replace(/^.*?\berror:\s*/i, '').toLowerCase() === normalized)) state.errors.push(clean);
}

function observeLine(state, line) {
  line = line.replace(ansi, '').replace(/\r$/, '');
  const command = line.match(/^\w+/)?.[0];
  const stage = stageByCommand.get(command);
  if (stage) state.stage = stage;
  const file = compileFile(line, command);
  if (file) {
    state.latestFile = file;
    state.compileTasks = Math.min(state.compileTasks + 1, 1_000_000);
  }
  const trimmed = line.trimStart();
  if (/^(?:(?:.+?:\d+(?::\d+)?: |xcodebuild: |clang(?:\+\+)?: |swiftc: |swift-frontend: |ld: ))?(?:fatal )?error:\s+\S/i.test(trimmed) &&
      !/^[|]|^(?:note|warning|remark):/i.test(trimmed)) addError(state, trimmed);
  else if (/^ld: (?:symbol\(s\) not found|library not found|framework not found)\b/i.test(trimmed) ||
          /^Command \w+ failed with a nonzero exit code\b/.test(trimmed)) addError(state, trimmed);
  else if (/^.{1,8192}\bXCTAssert\w*\s+failed\b/i.test(trimmed) ||
          /^Test Case '.{1,768}' failed\b/.test(trimmed)) addError(state, trimmed);
}

function lineReader(onLine) {
  const decoder = new StringDecoder('utf8');
  let partial = '';
  let dropped = false;
  function ingest(text) {
    for (const [index, fragment] of text.split('\n').entries()) {
      if (index > 0) {
        if (!dropped) onLine(partial);
        partial = '';
        dropped = false;
      }
      if (!dropped) {
        if (partial.length + fragment.length > maxLine) { partial = ''; dropped = true; }
        else partial += fragment;
      }
    }
  }
  return {
    chunk: data => ingest(decoder.write(data)),
    end: () => { ingest(decoder.end()); if (!dropped && partial) onLine(partial); },
  };
}

function safeCommand(args) {
  let hideNext = false;
  const quote = (value) => /^[A-Za-z0-9_@%+=:,./-]+$/.test(value) ? value : "'" + value.replaceAll("'", "'\\''") + "'";
  const printed = ['/usr/bin/xcodebuild', ...args.map(value => {
    if (hideNext) { hideNext = false; return "'[redacted]'"; }
    if (!printable(value)) {
      hideNext = value.startsWith('-') && !value.includes('=');
      return "'[redacted]'";
    }
    return quote(value);
  })].join(' ');
  return Buffer.byteLength(printed) <= 4_096 ? printed : undefined;
}

function absent(path) {
  try { lstatSync(path); return false; } catch (error) { return error.code === 'ENOENT'; }
}

function explicitResultBundle(args) {
  if (args.filter(arg => arg === '-resultBundlePath').length !== 1) return;
  const value = args[args.indexOf('-resultBundlePath') + 1];
  if (!value || value.startsWith('-')) return;
  const path = resolve(value);
  if (!absent(path)) return;
  if (path.endsWith('.xcresult')) return [path];
  const extended = path + '.xcresult';
  return absent(extended) ? [path, extended] : undefined;
}

async function structuredErrors(state, candidates) {
  if (!candidates) return;
  const eligible = candidates.filter(path => {
    try {
      const stat = lstatSync(path);
      return stat.isDirectory() && stat.uid === process.getuid() && stat.birthtimeMs >= state.startedAt * 1000 - 2000;
    } catch { return false; }
  });
  if (eligible.length !== 1) return;
  const hasTests = state.testAction;
  await Promise.all([['build-results'], ...(hasTests ? [['test-results', 'summary']] : [])].map(async kinds => {
    try {
      const { stdout } = await run('/usr/bin/xcrun', ['xcresulttool', 'get', ...kinds, '--path', eligible[0], '--compact'],
        { maxBuffer: 512 * 1024, timeout: 2_000, killSignal: 'SIGKILL' });
      const summary = JSON.parse(stdout);
      for (const value of summary.errors ?? []) addError(state, typeof value?.message === 'string' ? 'error: ' + value.message : undefined);
      for (const value of summary.testFailures ?? []) {
        if (typeof value?.failureText === 'string') addError(state, 'Test failed: ' +
          (typeof value.testName === 'string' ? value.testName + ': ' : '') + value.failureText);
      }
    } catch { /* The exit result remains authoritative if structured diagnostics are unavailable. */ }
  }));
}

function secureDirectory(path) {
  try { mkdirSync(path, { mode: 0o700 }); } catch (error) { if (error.code !== 'EEXIST') throw error; }
  const directory = lstatSync(path);
  if (!directory.isDirectory() || directory.uid !== process.getuid() || (directory.mode & 0o077) !== 0) {
    throw new Error('insecure session directory');
  }
}

function sessionWriter(home, id, stderr) {
  let directory;
  let warned = false;
  function unavailable() {
    if (!warned) stderr.write('xbm: monitor recording is unavailable; build output and exit are unchanged.\n');
    warned = true;
  }
  try {
    if (!isAbsolute(home)) throw new Error();
    secureDirectory(home);
    directory = join(home, 'sessions');
    secureDirectory(directory);
  } catch { directory = undefined; unavailable(); }
  return function write(state) {
    if (!directory) return;
    const path = join(directory, id + '.json');
    const temp = join(directory, '.' + randomUUID() + '.tmp');
    let fd;
    try {
      const { testAction, ...publicRecord } = state;
      const json = JSON.stringify(publicRecord);
      if (Buffer.byteLength(json) > 65_536) throw new Error('session too large');
      fd = openSync(temp, 'wx', 0o600);
      writeFileSync(fd, json);
      fsyncSync(fd);
      closeSync(fd);
      fd = undefined;
      renameSync(temp, path);
    } catch {
      if (fd !== undefined) { try { closeSync(fd); } catch {} }
      try { unlinkSync(temp); } catch {}
      unavailable();
    }
  };
}

export async function runTrackedBuild(options, {
  executable = '/usr/bin/xcodebuild',
  dataDirectory = process.env.XBM_DATA_DIR || join(homedir(), '.xbm'),
  stdout = process.stdout,
  stderr = process.stderr,
} = {}) {
  const id = randomUUID();
  const { projectID, projectName, variant, args } = options;
  const write = sessionWriter(dataDirectory, id, stderr);
  const candidates = explicitResultBundle(args);
  const startedAt = Date.now() / 1000;
  const child = spawn(executable, args, { stdio: ['inherit', 'pipe', 'pipe'], shell: false });
  const state = {
    version: 1, id, projectID, projectName, variant, startedAt, pid: child.pid, runnerPID: process.pid,
    compileTasks: 0, errors: [], command: safeCommand(args),
    testAction: args.some(arg => arg === 'test' || arg === 'test-without-building'),
  };
  let lastWrite = 0;
  let timer;
  let receivedSignal;
  const afterLine = (line) => {
    if (!line || !child.pid) return;
    const before = [state.stage, state.compileTasks, state.errors.length];
    observeLine(state, line);
    if (state.stage === before[0] && state.compileTasks === before[1] && state.errors.length === before[2]) return;
    if (timer) return;
    timer = setTimeout(() => { timer = undefined; lastWrite = Date.now(); write(state); }, Math.max(0, 350 - (Date.now() - lastWrite)));
    timer.unref();
  };
  function monitor(source, target) {
    const reader = lineReader(afterLine);
    source.on('data', reader.chunk);
    source.on('end', reader.end);
    source.pipe(target, { end: false });
  }
  monitor(child.stdout, stdout);
  monitor(child.stderr, stderr);
  const signals = { SIGINT: 130, SIGTERM: 143, SIGHUP: 129, SIGQUIT: 131, SIGKILL: 137 };
  const handlers = Object.entries(signals).filter(([name]) => name !== 'SIGKILL').map(([name]) => {
    const forward = () => { receivedSignal = name; child.kill(name); };
    process.on(name, forward);
    return [name, forward];
  });
  try {
    if (child.pid) { lastWrite = Date.now(); write(state); }
    const { code, signal, spawnFailed } = await new Promise(resolveClose => {
      let spawnFailed = false;
      child.on('error', () => { spawnFailed = true; });
      child.once('close', (code, signal) => resolveClose({ code, signal, spawnFailed }));
    });
    clearTimeout(timer);
    if (spawnFailed) {
      stderr.write('xbm: unable to start xcodebuild.\n');
      return 127;
    }
    const result = code === 0 ? 'succeeded'
      : ['SIGINT', 'SIGTERM', 'SIGHUP', 'SIGQUIT'].includes(signal ?? receivedSignal) ? 'stopped'
      : Number.isInteger(code) ? 'failed' : 'unknown';
    const endedAt = Math.max(Date.now() / 1000, startedAt);
    if (result === 'failed') await structuredErrors(state, candidates);
    if (result !== 'failed') state.errors = [];
    write({ ...state, endedAt, result });
    return code ?? signals[signal] ?? 1;
  } finally {
    clearTimeout(timer);
    for (const [name, handler] of handlers) process.removeListener(name, handler);
  }
}
