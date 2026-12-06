import { DatabaseSync, type SQLInputValue } from 'node:sqlite';
import { readdirSync, readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

/**
 * Just enough of Cloudflare D1 over node:sqlite for the worker's stores to run unchanged.
 * Every eval case gets its own in-memory database: worker/schema.sql, then every migration on top
 * (schema.sql can lag behind them; statements that are already applied are skipped).
 */
const WORKER = fileURLToPath(new URL('../../worker/', import.meta.url));
const SQL_FILES = [
  `${WORKER}schema.sql`,
  ...readdirSync(`${WORKER}migrations`)
    .filter((f) => f.endsWith('.sql'))
    .sort()
    .map((f) => `${WORKER}migrations/${f}`),
];
const STATEMENTS = SQL_FILES.flatMap((f) =>
  readFileSync(f, 'utf8')
    .split(/;\s*(?:\n|$)/)
    .map((s) => s.replace(/^\s*--.*$/gm, '').trim())
    .filter(Boolean),
);
const ALREADY_APPLIED = /already exists|duplicate column|no such column|no such table/i;

function applySchema(db: DatabaseSync): void {
  for (const sql of STATEMENTS) {
    try {
      db.exec(sql);
    } catch (err) {
      if (!ALREADY_APPLIED.test(err instanceof Error ? err.message : String(err))) throw err;
    }
  }
}

type Row = Record<string, unknown>;

function toSql(v: unknown): SQLInputValue {
  if (v === undefined || v === null) return null;
  if (typeof v === 'boolean') return v ? 1 : 0;
  if (typeof v === 'number' || typeof v === 'string' || typeof v === 'bigint') return v;
  if (v instanceof Uint8Array) return v;
  return JSON.stringify(v);
}

class Statement {
  constructor(
    private db: DatabaseSync,
    private sql: string,
    private params: SQLInputValue[] = [],
  ) {}

  bind(...values: unknown[]): Statement {
    return new Statement(this.db, this.sql, values.map(toSql));
  }

  private plain(row: unknown): Row {
    return { ...(row as Row) };
  }

  async all<T = Row>(): Promise<{ results: T[]; success: true; meta: Record<string, unknown> }> {
    const rows = this.db.prepare(this.sql).all(...this.params).map((r) => this.plain(r) as T);
    return { results: rows, success: true, meta: {} };
  }

  async first<T = Row>(column?: string): Promise<T | null> {
    const row = this.db.prepare(this.sql).get(...this.params);
    if (!row) return null;
    const r = this.plain(row);
    return (column ? (r[column] as T) : (r as T)) ?? null;
  }

  async run(): Promise<{ success: true; meta: { changes: number; last_row_id: number } }> {
    const info = this.db.prepare(this.sql).run(...this.params);
    return { success: true, meta: { changes: Number(info.changes), last_row_id: Number(info.lastInsertRowid) } };
  }

  async raw<T = unknown[]>(): Promise<T[]> {
    return this.db
      .prepare(this.sql)
      .all(...this.params)
      .map((r) => Object.values(r as Row) as T);
  }
}

export function createD1(): D1Database {
  const db = new DatabaseSync(':memory:');
  applySchema(db);
  const d1 = {
    prepare: (sql: string) => new Statement(db, sql),
    batch: async (stmts: Statement[]) => {
      const out = [];
      for (const s of stmts) out.push(await s.run());
      return out;
    },
    exec: async (sql: string) => {
      db.exec(sql);
      return { count: 0, duration: 0 };
    },
    dump: async () => new ArrayBuffer(0),
  };
  return d1 as unknown as D1Database;
}
