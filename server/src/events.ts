import type { CloudEvent } from './types.js';

type Listener = (event: CloudEvent) => void;

export class CloudEventBus {
  private listeners = new Set<Listener>();

  subscribe(listener: Listener): () => void {
    this.listeners.add(listener);
    return () => {
      this.listeners.delete(listener);
    };
  }

  emit(userId: string, type: CloudEvent['type'], payload: unknown): void {
    const event: CloudEvent = {
      userId,
      type,
      payload,
      timestamp: new Date().toISOString(),
    };
    for (const listener of this.listeners) {
      try {
        listener(event);
      } catch {
        // Ignore subscriber errors
      }
    }
  }
}
