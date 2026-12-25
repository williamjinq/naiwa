/** Edits to a space's data. The page sends what changed (not the whole document), so an edit on the phone and one by
 *  the agent at the same time both land. */
export interface SpaceOp {
  op: 'set' | 'remove' | 'insert';
  /** Keys from the root. In a list, a string is an item's id (or its index), a number an index, { id } an id. */
  path: Array<string | number | { id: string }>;
  value?: unknown;
  /** insert only: where in the list; the end when absent. */
  index?: number;
}

const FORBIDDEN = new Set(['__proto__', 'constructor', 'prototype']);

export function parseOps(raw: unknown): SpaceOp[] {
  if (!Array.isArray(raw)) throw new Error('ops must be a list');
  if (raw.length > 500) throw new Error('at most 500 ops at a time');
  return raw.map((o, i) => {
    const x = (o ?? {}) as Record<string, unknown>;
    if (x.op !== 'set' && x.op !== 'remove' && x.op !== 'insert') throw new Error(`ops[${i}].op must be set, remove or insert`);
    // The agent writes paths as text: items/passport/done
    const path = typeof x.path === 'string' ? x.path.split('/').filter(Boolean) : x.path;
    if (!Array.isArray(path) || !path.length || path.length > 12) throw new Error(`ops[${i}].path is missing`);
    for (const seg of path) {
      const ok = typeof seg === 'number' || (typeof seg === 'string' && !FORBIDDEN.has(seg)) || typeof (seg as { id?: unknown } | null)?.id === 'string';
      if (!ok) throw new Error(`ops[${i}].path is invalid`);
    }
    if (x.op !== 'remove' && x.value === undefined) throw new Error(`ops[${i}].value is missing`);
    return { op: x.op, path: path as SpaceOp['path'], value: x.value, ...(typeof x.index === 'number' ? { index: x.index } : {}) };
  });
}

/** Applies ops to a copy. An op whose target is gone (deleted elsewhere meanwhile) is skipped and listed. */
export function applyOps(data: Record<string, unknown>, ops: SpaceOp[]): { data: Record<string, unknown>; skipped: string[] } {
  const root = structuredClone(data);
  const skipped: string[] = [];
  for (const op of ops) if (!applyOne(root, op)) skipped.push(`${op.op} ${op.path.map((s) => (typeof s === 'object' ? s.id : s)).join('/')}`);
  return { data: root, skipped };
}

function applyOne(root: Record<string, unknown>, { op, path, value, index }: SpaceOp): boolean {
  let at: unknown = root;
  for (const seg of path.slice(0, -1)) {
    at = child(at, seg);
    if (at === null || typeof at !== 'object') return false;
  }
  const last = path[path.length - 1];
  if (op === 'insert') {
    const list = child(at, last);
    if (!Array.isArray(list)) return false;
    const id = (value as { id?: unknown } | null)?.id;
    // Sent twice (a retry after a lost answer): already there.
    if (id !== undefined && list.some((x) => (x as { id?: unknown } | null)?.id === id)) return true;
    list.splice(index === undefined ? list.length : Math.max(0, Math.min(list.length, index)), 0, value);
    return true;
  }
  if (Array.isArray(at)) {
    const i = indexIn(at, last);
    if (op === 'remove') {
      if (i < 0 || i >= at.length) return false;
      at.splice(i, 1);
    } else {
      if (i < 0 || i > at.length) return false;
      at[i] = value;
    }
    return true;
  }
  const key = String(typeof last === 'object' ? last.id : last);
  const obj = at as Record<string, unknown>;
  if (op === 'remove') {
    if (!Object.hasOwn(obj, key)) return false;
    delete obj[key];
  } else obj[key] = value;
  return true;
}

function indexIn(list: unknown[], seg: string | number | { id: string }): number {
  if (typeof seg === 'number') return seg;
  const id = typeof seg === 'object' ? seg.id : seg;
  const i = list.findIndex((x) => (x as { id?: unknown } | null)?.id === id || String((x as { id?: unknown } | null)?.id) === id);
  return i >= 0 || typeof seg === 'object' || !/^\d+$/.test(seg) ? i : Number(seg);
}

function child(at: unknown, seg: string | number | { id: string }): unknown {
  if (Array.isArray(at)) return at[indexIn(at, seg)];
  if (at === null || typeof at !== 'object') return undefined;
  const key = String(typeof seg === 'object' ? seg.id : seg);
  return Object.hasOwn(at, key) ? (at as Record<string, unknown>)[key] : undefined;
}
