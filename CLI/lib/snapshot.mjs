import { promisify } from 'node:util';
import { execFile } from 'node:child_process';
import { readFileSync, realpathSync, statSync } from 'node:fs';
import { isAbsolute, relative, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { z } from 'zod';

export const packageVersion = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8')).version;
const nativePath = fileURLToPath(new URL('../native/bin/xbm-snapshot', import.meta.url));
const run = promisify(execFile);
const unavailableReasons = z.enum(['invalid_workspace', 'outside_workspace', 'snapshot_unavailable']);
export const buildID = z.string().regex(/^xbm_[a-f0-9]{24}$/);
export const workspaceInput = z.string().min(1).max(4096).optional();
const stage = z.enum([
  'preparing_dependencies', 'preparing', 'compiling', 'processing_resources', 'running_script',
  'linking', 'packaging', 'signing_and_validating', 'testing',
]);
const progress = z.discriminatedUnion('state', [
  z.object({ state: z.literal('unknown'), stage: z.null() }),
  z.object({ state: z.literal('observed'), stage }),
]);
const summary = z.object({
  id: buildID,
  pid: z.number().int().min(2),
  title: z.string().min(1).max(8192),
  project_name: z.string().max(8192).optional(),
  configuration: z.string().max(8192).optional(),
  action: z.enum(['build', 'test', 'clean', 'archive']),
  elapsed_seconds: z.number().int().nonnegative(),
  progress,
});
const nativeEnvelope = z.object({ builds: z.array(summary).max(1024) });
export const listOutput = z.object({
  schema_version: z.literal(1),
  state: z.enum(['ok', 'unavailable']),
  reason: unavailableReasons.optional(),
  builds: z.array(summary).max(1024),
});
export const statusOutput = z.object({
  schema_version: z.literal(1),
  state: z.enum(['running', 'not_running_or_not_visible', 'unavailable']),
  reason: unavailableReasons.optional(),
  build: summary.nullable(),
});

export class WorkspaceError extends Error {}

function canonicalWorkspace(value) {
  if (value === undefined) return undefined;
  if (typeof value !== 'string' || !isAbsolute(value) || value.length > 4096 || value.includes('\0')) {
    throw new WorkspaceError('invalid_workspace');
  }
  try {
    const path = realpathSync(value);
    if (!statSync(path).isDirectory()) throw new Error();
    return path;
  } catch {
    throw new WorkspaceError('invalid_workspace');
  }
}

export function resolveWorkspace(requested, base) {
  const scope = canonicalWorkspace(requested);
  const root = canonicalWorkspace(base);
  if (!root) return scope;
  if (!scope) return root;
  const path = relative(root, scope);
  if (path === '..' || path.startsWith('..' + sep) || isAbsolute(path)) {
    throw new WorkspaceError('outside_workspace');
  }
  return scope;
}

export async function nativeSnapshot({ workspace, id }) {
  if (process.platform !== 'darwin') throw new Error('snapshot_unavailable');
  const args = [];
  if (workspace) args.push('--workspace', workspace);
  if (id) args.push('--build-id', id);
  // Spawn only the fixed helper shipped beside this wrapper. Capture any helper output.
  // A deadline applies to that helper subprocess only, never to an observed build.
  const { stdout } = await run(nativePath, args, {
    timeout: 5_000, maxBuffer: 512 * 1024, encoding: 'utf8',
  });
  return JSON.parse(stdout);
}

export function createQuery({ base, snapshot = nativeSnapshot } = {}) {
  // Validate permitted scope at launch. Revalidate on each call to fail closed if removed.
  const root = resolveWorkspace(undefined, base);
  const errorResult = (reason, id) => id
    ? { schema_version: 1, state: 'unavailable', reason, build: null }
    : { schema_version: 1, state: 'unavailable', reason, builds: [] };

  return async ({ workspace, id }) => {
    let scope;
    try {
      if (root && canonicalWorkspace(root) !== root) throw new WorkspaceError('invalid_workspace');
      scope = resolveWorkspace(workspace, root);
    } catch (err) {
      return errorResult(err instanceof WorkspaceError ? err.message : 'invalid_workspace', id);
    }
    try {
      // Strip private/unexpected fields at the protocol boundary, including nested fields.
      const data = nativeEnvelope.parse(await snapshot({ workspace: scope, id }));
      if (!id) return { schema_version: 1, state: 'ok', builds: data.builds };
      const build = data.builds.find((entry) => entry.id === id);
      return build
        ? { schema_version: 1, state: 'running', build }
        : { schema_version: 1, state: 'not_running_or_not_visible', build: null };
    } catch {
      return errorResult('snapshot_unavailable', id);
    }
  };
}
