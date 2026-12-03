export const name = 'pocketdesk-stream';

/**
 * Forward live LLM streaming frames (agent/assistant-stream) over stdio JSON-RPC
 * before DSH commits assistant/message at the end of a step.
 */
export function apply(ctx) {
  ctx.on('agent/assistant-stream', (payload) => {
    const frame = payload && payload.frame;
    const sessionId = payload && payload.agent && payload.agent.session && payload.agent.session.id;
    if (!frame || !sessionId) {
      return;
    }
    try {
      process.stdout.write(JSON.stringify({
        jsonrpc: '2.0',
        method: 'pocketdesk/stream',
        params: { sessionId, frame },
      }) + '\n');
    } catch {
      // Ignore write failures during shutdown.
    }
  }, { global: true });
}
