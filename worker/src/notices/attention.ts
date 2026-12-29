/**
 * 留意 learns from being ignored: a topic the user keeps leaving alone comes up less, one they act on never does.
 * Worked out from the cards themselves each time, so there is no score to keep. No imports: mac/test runs it as is.
 */

const DAY = 86_400_000;
/** Ignored this many times in a row: no push, not urgent, and only what the agent calls urgent still gets a card. */
export const QUIET_AFTER = 3;
/** And this many: no cards at all. */
export const HOLD_AFTER = 5;
/** An open card nobody touched for this long after the app showed it was ignored. */
const LEFT_ALONE_MS = 3 * DAY;
/** Older cards don't count, so a quieted topic gets another chance. */
export const ATTENTION_MS = 60 * DAY;
const NEAR_DUE_MS = 3 * DAY;

export interface TopicCard {
  topic: string;
  status: string;
  createdAt: string;
  /** When an app that also reports used buttons first loaded it, still open. */
  seenAt: string | null;
  /** When the user last showed they want it: 知道了, its button, put back, or its topic asked for. Never an automatic close. */
  actedAt: string | null;
  atStake: boolean;
}

export interface QuietTopic {
  topic: string;
  /** quiet and held come from being ignored; muted is the user's own 少提这类. */
  level: 'quiet' | 'held' | 'muted';
  ignored: number;
}

/** The same topic in slightly different words: case, spaces, punctuation, 的, a plural, a trailing 提醒. */
export function topicKey(topic: string): string {
  const plain = topic.normalize('NFKC').toLowerCase().replace(/([a-z]{3,})s\b/g, '$1').replace(/[\p{P}\p{S}\s的]/gu, '');
  return plain.replace(/(?<=..)(提醒|通知|reminder|alert)$/u, '') || plain;
}

/** Topics that come up less now, and why. Expects the newest card first. */
export function quietTopics(cards: TopicCard[], now: number): QuietTopic[] {
  const topics = new Map<string, TopicCard[]>();
  for (const c of cards) {
    const key = topicKey(c.topic);
    if (key) topics.set(key, [...(topics.get(key) ?? []), c]);
  }
  return [...topics.values()].flatMap((all): QuietTopic[] => {
    const lastAct = all.reduce((t, c) => (c.actedAt && c.actedAt > t ? c.actedAt : t), new Date(now - ATTENTION_MS).toISOString());
    const ignored = all.filter(
      (c) => !c.atStake && c.createdAt > lastAct && (c.status === 'dismissed' || (c.status === 'open' && !!c.seenAt && now - Date.parse(c.seenAt) >= LEFT_ALONE_MS)),
    );
    // Several cards from one day are one time: clearing the list in one go isn't three hints.
    const times = new Set(ignored.map((c) => c.createdAt.slice(0, 10))).size;
    const muted = all.find((c) => c.status === 'muted');
    if (muted) return [{ topic: muted.topic, level: 'muted', ignored: times }];
    return times < QUIET_AFTER ? [] : [{ topic: all[0].topic, level: times < HOLD_AFTER ? 'quiet' : 'held', ignored: times }];
  });
}

export const levelOf = (quiet: QuietTopic[], topic: string) => quiet.find((q) => topicKey(q.topic) === topicKey(topic))?.level ?? null;

/** For when the agent forgets to say what's at risk. */
const LOSS =
  /(付款|支付|扣款|还款|缴费|续费|转账|扣费)[^。！？]{0,8}(失败|被拒|没成|不成功|未成功)|逾期|欠费|盗刷|被盗|泄露|异地登录|(可疑|异常|陌生)[^。！？]{0,4}(登录|活动|交易|设备)|安全(警告|警报)|\b(payment|charge|card|autopay|transfer)\b.{0,30}\b(fail(ed|ure)?|declined|unsuccessful)\b|\bpast due\b|\b(suspicious|unauthori[sz]ed|fraud|breach(ed)?|hacked)\b|\bsecurity (alert|warning)\b/i;

/** Missing this one costs the user something real, whatever they did with its topic before. A reminder past due is their own list. */
export function isAtStake(card: { key: string; title: string; body?: string; topic?: string; dueAt?: string | null; risk?: string }, now: number): boolean {
  if (card.risk && card.risk !== 'none') return true;
  if (card.dueAt && !card.key.startsWith('reminder:') && Date.parse(card.dueAt) <= now + NEAR_DUE_MS) return true;
  return LOSS.test(`${card.topic ?? ''}\n${card.title}\n${card.body ?? ''}`);
}

/** What happens to a card about to be raised. `asked`: from work the user set up, which has no other way to reach them. */
export function verdict(level: QuietTopic['level'] | null, card: { weight?: string; dueAt?: string | null; atStake: boolean }, asked: boolean, now: number): 'normal' | 'quiet' | 'hold' {
  if (!level || card.atStake) return 'normal';
  if (level === 'muted') return 'hold';
  // Held back now, one due later might not be found again once it's close: it gets its card, quietly.
  if (asked || (card.dueAt && Date.parse(card.dueAt) > now)) return 'quiet';
  return level === 'quiet' && card.weight === 'urgent' ? 'quiet' : 'hold';
}
