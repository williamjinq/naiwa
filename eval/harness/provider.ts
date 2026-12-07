import { runCase, type BrainConfig, type EvalCase, type TurnOutcome } from './run';
import { caseItemId, ensureDataset, experimentId, langfuseConfigured, upsertItem } from './langfuse';

/** Every case of one `npm run eval` shares a run name, so Langfuse can compare runs. */
const RUN = process.env.EVAL_RUN_NAME?.trim() || new Date().toISOString().slice(0, 16).replace('T', ' ');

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
  /** The column label from promptfooconfig.yaml: promptfoo sets it after construction, only if unset. */
  label?: string;

  constructor(options: { id?: string; label?: string; config?: BrainConfig } = {}) {
    this.brain = options.config ?? {};
  }

  id(): string {
    return this.label ?? 'naiwa-router';
  }

  async callApi(_prompt: string, context?: { vars?: Record<string, unknown>; test?: { description?: string; metadata?: Record<string, unknown> } }) {
    const c = (context?.vars ?? {}) as EvalCase;
    const label = this.label ?? 'naiwa-router';
    const run = `${RUN} · ${label}`;
    const description = context?.test?.description;
    const suite = typeof context?.test?.metadata?.suite === 'string' ? context.test.metadata.suite : undefined;
    let out: TurnOutcome;
    try {
      // Langfuse: the case is a dataset item, this run an experiment over it (one per provider column).
      let experiment;
      if (langfuseConfigured()) {
        const itemId = caseItemId(suite, description, c);
        const [datasetId] = await Promise.all([ensureDataset(), upsertItem(itemId, c, { description, suite })]);
        experiment = { id: experimentId(run), name: run, datasetId, itemId, description: 'promptfoo eval (eval/)', metadata: { provider: label } };
      }
      out = await runCase(c, this.brain, { provider: label, run, description, suite, experiment });
    } catch (err) {
      return { error: err instanceof Error ? err.message : String(err) };
    }
    return {
      output: render(out),
      latencyMs: out.ms,
      metadata: { reply: out.reply, reaction: out.reaction, calls: out.calls, system: out.system, traceId: out.traceId, traceRootId: out.traceRootId, run },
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
