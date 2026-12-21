#!/usr/bin/env node
import { parseArgs } from 'node:util';
import { parseBuildArguments, runTrackedBuild, BuildUsageError } from '../lib/tracked-build.mjs';
import { readFileSync } from 'node:fs';

let WorkspaceError;

const usage = 'Usage: xbm status --json [--workspace /absolute/path]\n       xbm mcp [--workspace /absolute/path]\n       xbm build --project-id <slug> --project-name <name> [--variant <label>] -- <xcodebuild arguments>\n';

async function main(args) {
  const [command, ...rest] = args;
  if (command === 'build') {
    process.exitCode = await runTrackedBuild(parseBuildArguments(rest));
    return;
  }
  if (command === '--version' || command === '-v') {
    process.stdout.write(JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8')).version + '\n');
    return;
  }
  if (command === '--help' || command === '-h') {
    process.stdout.write(usage);
    return;
  }
  if (!(command === 'status' || command === 'mcp')) {
    process.stderr.write(usage);
    process.exitCode = 2;
    return;
  }
  const options = { workspace: { type: 'string' } };
  if (command === 'status') options.json = { type: 'boolean' };
  const { values } = parseArgs({ args: rest, options, allowPositionals: false, strict: true });
  const snapshot = await import('../lib/snapshot.mjs');
  WorkspaceError = snapshot.WorkspaceError;
  const query = snapshot.createQuery({ base: values.workspace });
  if (command === 'mcp') {
    const { startStdio } = await import('../lib/mcp.mjs');
    await startStdio(query);
    return;
  }
  const result = await query({});
  process.stdout.write(JSON.stringify(result) + '\n');
  if (result.state !== 'ok') process.exitCode = 1;
}

main(process.argv.slice(2)).catch((error) => {
  // Do not print helper errors, user arguments, paths, or environment variables.
  let message = 'xbm: unable to start\n';
  if (WorkspaceError && error instanceof WorkspaceError) message = 'xbm: workspace must be an existing absolute directory\n';
  if (error instanceof BuildUsageError || typeof error?.code === 'string' && error.code.startsWith('ERR_PARSE_ARGS_')) message = usage;
  process.stderr.write(message);
  process.exitCode = 2;
});
