import { nextSlot } from './wallTime.js';
import type { AgentStore } from './db.js';
import type { CloudEventBus } from './events.js';
import { runAgentTurn } from './llm.js';
import type { Routine, RoutineRun } from './types.js';

export class CloudRoutineScheduler {
  private timer: NodeJS.Timeout | null = null;
  private running = new Set<string>();

  constructor(
    private store: AgentStore,
    private bus: CloudEventBus,
    private tickMs = 30_000,
  ) {}

  start(): void {
    if (this.timer) return;
    this.timer = setInterval(() => {
      void this.tick();
    }, this.tickMs);
  }

  stop(): void {
    if (this.timer) {
      clearInterval(this.timer);
      this.timer = null;
    }
  }

  async tick(): Promise<void> {
    const due = this.store.listAllDueRoutines();
    for (const routine of due) {
      if (!this.running.has(routine.id)) {
        void this.executeRoutine(routine.userId, routine);
      }
    }
  }

  async executeRoutineById(userId: string, id: string): Promise<RoutineRun | null> {
    const routine = this.store.getRoutine(userId, id);
    if (!routine) return null;
    return this.executeRoutine(userId, routine);
  }

  async executeRoutine(userId: string, routine: Routine): Promise<RoutineRun> {
    this.running.add(routine.id);
    const startedAt = new Date().toISOString();

    try {
      const prompt = `[Cloud Routine: ${routine.name}]\n${routine.prompt}\nWrite the result as a short note to the user: lead with what matters, no preamble, no emoji. If nothing notable came up, say so in one line.`;
      const result = await runAgentTurn(
        userId,
        prompt,
        this.store,
        this.bus,
        {
          onToken: () => {},
          onToolEvent: () => {},
        },
        { history: [] },
      );

      const finishedAt = new Date().toISOString();
      const firstLine = result.content.split('\n').find((l) => l.trim().length > 0) || 'Routine completed';
      const summary = firstLine.replace(/[*#`]/g, '').slice(0, 72);

      const run = this.store.addRoutineRun(userId, {
        routineId: routine.id,
        routineName: routine.name,
        emoji: routine.emoji,
        status: 'completed',
        summary,
        output: result.content,
        startedAt,
        finishedAt,
      });

      const nextRunAt = nextSlot(routine.scheduleLabel, routine.intervalMinutes, this.store.getSettings(userId).timezone);
      const updated = this.store.updateRoutine(userId, routine.id, {
        lastRunAt: finishedAt,
        lastOutput: summary,
        nextRunAt,
      });

      if (updated) this.bus.emit(userId, 'routine_updated', updated);
      this.bus.emit(userId, 'routine_run', run);
      return run;
    } catch (err) {
      const finishedAt = new Date().toISOString();
      this.store.updateRoutine(userId, routine.id, {
        nextRunAt: nextSlot(routine.scheduleLabel, routine.intervalMinutes, this.store.getSettings(userId).timezone),
      });
      const message = err instanceof Error ? err.message : String(err);
      const run = this.store.addRoutineRun(userId, {
        routineId: routine.id,
        routineName: routine.name,
        emoji: routine.emoji,
        status: 'failed',
        summary: `Failed: ${message.slice(0, 60)}`,
        output: message,
        startedAt,
        finishedAt,
      });
      this.bus.emit(userId, 'routine_run', run);
      return run;
    } finally {
      this.running.delete(routine.id);
    }
  }
}
