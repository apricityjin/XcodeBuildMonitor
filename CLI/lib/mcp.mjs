import { McpServer } from '@modelcontextprotocol/server';
import { serveStdio } from '@modelcontextprotocol/server/stdio';
import { z } from 'zod';
import { packageVersion, buildID, workspaceInput, listOutput, statusOutput } from './snapshot.mjs';

const annotations = { readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false };

export function startStdio(query) {
  // The SDK's era-aware entry supports both legacy initialize and modern server/discover
  // on one stdio command. Only the SDK writes JSON-RPC to stdout.
  return serveStdio(() => {
    const server = new McpServer({ name: 'xbm', version: packageVersion }, { capabilities: { tools: {} } });
    const result = async (args) => {
      const value = await query(args);
      return {
        structuredContent: value,
        content: [{ type: 'text', text: JSON.stringify(value) }],
      };
    };

    server.registerTool('list_builds', {
      description: 'List active xcodebuild processes for the local macOS user. Optional absolute workspace path narrows visibility. Missing progress is unknown, not zero.',
      inputSchema: z.strictObject({ workspace: workspaceInput }),
      outputSchema: listOutput,
      annotations,
    }, result);

    server.registerTool('get_build_status', {
      description: 'Find one active build by its exact id from list_builds. Missing does not imply success or failure.',
      inputSchema: z.strictObject({ id: buildID, workspace: workspaceInput }),
      outputSchema: statusOutput,
      annotations,
    }, result);
    return server;
  }, { onerror: () => process.stderr.write('xbm: MCP transport error\n') });
}
