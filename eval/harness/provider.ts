import { runCase, type BrainConfig, type EvalCase, type TurnOutcome } from './run';

/**
 * promptfoo provider: one real Naiwa router turn per test. The output shown in the web UI is the
 * reply, preceded by one ⟦…⟧ line per tool call so routing is visible at a glance:
 *
 *   ⟦delegate_task 周末市集调研⟧
 *   ⟦react 👍⟧
 *   好，我去翻翻，弄好叫你。
 */
export default class NaiwaRouterProvider {
  private brain: BrainConfig;
  private label: string;

  constructor(options: { id?: string; label?: string; config?: BrainConfig } = {}) {
    this.brain = options.config ?? {};
    this.label = options.label ?? options.id ?? 'naiwa-router';
  }

  id(): string {
    return this.label;
  }

  async callApi(_prompt: string, context?: { vars?: Record<string, unknown> }) {
    const c = (context?.vars ?? {}) as EvalCase;
    let out: TurnOutcome;
    try {
      out = await runCase(c, this.brain);
    } catch (err) {
      return { error: err instanceof Error ? err.message : String(err) };
    }
    return {
      output: render(out),
      latencyMs: out.ms,
      metadata: { reply: out.reply, reaction: out.reaction, calls: out.calls, system: out.system },
    };
  }
}

export function render(out: Pick<TurnOutcome, 'reply' | 'calls'>): string {
  const lines = out.calls.map((c) => {
    if (c.name === 'react_to_message') return `⟦react ${String(c.args.emoji ?? '')}⟧`;
    const gist = String(c.args.title ?? c.args.query ?? c.args.url ?? c.args.message ?? c.args.taskId ?? c.args.name ?? '').replace(/\s+/g, ' ').slice(0, 60);
    return `⟦${c.name}${gist ? ` ${gist}` : ''}${c.rejected ? ' (rejected)' : c.mocked ? ' (stub)' : ''}⟧`;
  });
  return [...lines, out.reply || (lines.length ? '' : '(silent)')].filter(Boolean).join('\n');
}
