import { startStdio } from '../lib/mcp.mjs';
import { createQuery } from '../lib/snapshot.mjs';

const root = process.argv[2];
const key = 'xbm_0123456789abcdef01234567';
const query = createQuery({
  base: root,
  async snapshot({ workspace, id }) {
    if (workspace !== root || (id && id !== key)) return { builds: [] };
    return {
      builds: [{
        id: key, pid: 44123, title: 'Fixture scheme', project_name: 'Fixture.xcworkspace',
        configuration: 'Debug', action: 'build', elapsed_seconds: 12,
        progress: { state: 'observed', stage: 'compiling', raw_log: 'XBMSENSITIVE_FIXTURE' },
        argv: 'XBMSENSITIVE_FIXTURE', env: 'XBMSENSITIVE_FIXTURE',
      }, {
        id: 'xbm_111111111111111111111111', pid: 44201, title: 'Other fixture',
        action: 'build', elapsed_seconds: 2, progress: { state: 'unknown', stage: null },
      }],
      raw_logs: 'XBMSENSITIVE_FIXTURE',
    };
  },
});
await startStdio(query);
