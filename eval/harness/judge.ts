import { runModelRound } from '../../worker/src/agent/model';
import type { ResolvedBrain } from '../../worker/src/llm';

/**
 * Grader for llm-rubric assertions, called through the worker's own model client so it works with
 * whatever key you have. JUDGE_* env vars pick the model; each falls back to the LLM_* one.
 */
export default class NaiwaJudge {
  id(): string {
    return 'naiwa-judge';
  }

  async callApi(prompt: string) {
    const e = process.env;
    const provider = (e.JUDGE_PROVIDER || e.LLM_PROVIDER || 'gemini') as ResolvedBrain['provider'];
    const brain: ResolvedBrain = {
      provider,
      baseUrl: e.JUDGE_BASE_URL || e.LLM_BASE_URL || '',
      model: e.JUDGE_MODEL || e.LLM_MODEL || 'gemini-4-neon',
      apiKey: e[e.JUDGE_API_KEY_ENV || 'JUDGE_API_KEY'] || e.LLM_API_KEY || '',
      ...(provider === 'gemini' ? { thinkingLevel: e.JUDGE_THINKING_LEVEL || 'low' } : {}),
    };
    if (!brain.apiKey) return { error: 'No judge key: set JUDGE_API_KEY or LLM_API_KEY in eval/.env' };
    // promptfoo sends the rubric prompt as a JSON chat array or plain text.
    let system = 'You grade replies from a chat assistant. Answer with JSON only.';
    let user = prompt;
    try {
      const msgs = JSON.parse(prompt) as Array<{ role: string; content: string }>;
      if (Array.isArray(msgs)) {
        system = msgs.filter((m) => m.role === 'system').map((m) => m.content).join('\n\n') || system;
        user = msgs.filter((m) => m.role !== 'system').map((m) => m.content).join('\n\n');
      }
    } catch {}
    try {
      const res = await runModelRound(brain, { system, transcript: [{ role: 'user', text: user }], tools: [], maxTokens: 1024 });
      return { output: res.text, tokenUsage: res.usage ? { prompt: res.usage.input, completion: res.usage.output, total: res.usage.input + res.usage.output } : undefined };
    } catch (err) {
      return { error: err instanceof Error ? err.message : String(err) };
    }
  }
}
