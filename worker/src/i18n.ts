import type { ToolSpec } from './tools';

/** The app's language, sent with every request (X-Naiwa-Language) and kept per user for work done in the background. */
export type Lang = 'zh' | 'en';

export const LANGUAGE_KEY = 'language';

export const tr = (lang: Lang | undefined, zh: string, en: string): string => (lang === 'en' ? en : zh);

/** "zh-Hans" → zh, anything else that's there → en, nothing → null. */
export function parseLang(header: string | null | undefined): Lang | null {
  const v = (header ?? '').trim().toLowerCase();
  return !v ? null : v.startsWith('zh') ? 'zh' : 'en';
}

/** Accounts from before the app said its language were all Chinese: they have messages but no setting. */
export async function userLang(db: D1Database, userId: string): Promise<Lang> {
  const row = await db
    .prepare(
      `SELECT (SELECT value FROM user_settings WHERE user_id = ?1 AND key = '${LANGUAGE_KEY}') AS saved,
              EXISTS (SELECT 1 FROM messages WHERE user_id = ?1) AS used`,
    )
    .bind(userId)
    .first<{ saved: string | null; used: number }>();
  return row?.saved === 'zh' || row?.saved === 'en' ? row.saved : row?.used ? 'zh' : 'en';
}

/** For the prompts: what language to write in when the conversation doesn't settle it. */
export const languageRule = (lang: Lang) =>
  tr(
    lang,
    "The app is set to Chinese: when the user's language isn't clear, write Chinese.",
    'The app is set to English. Everything the user will see (replies, titles, labels, cards, pages, files, reports) is in English unless they write to you in another language, even when a source or an old note is in Chinese.',
  );

/** A routine's brief is what the user asked for, then this and the run's instructions. */
export const ROUTINE_NOTE: Record<Lang, string> = {
  zh: '\n\n（这是用户设置的定时任务',
  en: '\n\n(This is a routine the user set up',
};

/** The Chinese in the tool descriptions, for a user whose app is in English. Longest first; tab names last. */
const SPEC_TEXT: Array<[string, string]> = [
  ["At most 24 Chinese characters: the fact itself, with the date or number, in the user's language (「护照 3 月 2 日到期」), not a label (「证件提醒」).", 'At most 48 characters: the fact itself, with the date or number ("Passport expires Mar 2"), not a label ("Document reminder").'],
  ['Narrow category, 2–6 characters, e.g. 信用卡账单, 日程冲突, 证件到期, 待回邮件. The user can mute a topic, and ones they ignore come up less, so never something as broad as 邮件, and the same wording every time.', 'Narrow category, 1–3 words, e.g. Card bill, Schedule conflict, Expiring document, Unanswered mail. The user can mute a topic, and ones they ignore come up less, so never something as broad as Mail, and the same wording every time.'],
  ['Gmail · 房东 Linda, 日历, 提醒事项', 'Gmail · Linda (landlord), Calendar, Reminders'],
  ['「帮我给 Linda 回邮件，确认周六看房」', '"Reply to Linda and confirm the viewing on Saturday"'],
  ['2–6 characters, a verb: 起草回复, 看行程', '1–2 words, a verb: Draft reply, See trip'],
  ['"填国航订票乘机人"', '"passenger details for a flight booking"'],
  ['中国护照, 国航知音卡, 家里地址', 'US passport, United MileagePlus, Home address'],
  ['任天堂博物馆有余票', 'Nintendo Museum has tickets'],
  ["in 2–8 characters, in the user's language: 没有余票, 余 4 张, ¥2,980, 官网打不开", 'in 1–4 words: Sold out, 4 left, $299, Site down'],
  ['每天 08:30 or 12月12日 09:00', 'Daily · 08:30 or Dec 12, 09:00'],
  ['京都三日行程.html or 预算.csv', 'Kyoto 3-day trip.html or Budget.csv'],
  ['reports/周报.md', 'reports/Weekly.md'],
  ['4–12 characters, e.g. 周末市集调研', '2–5 words, e.g. Weekend market research'],
  ['reports/东京酒店比价.xlsx', 'reports/Tokyo hotels.xlsx'],
  ['登录一下淘宝（扫码就行）', 'Log in to Amazon'],
  ['2–10 characters, e.g. 京都行李', '1–3 words, e.g. Kyoto packing'],
  ['3/12 已收好', '3/12 packed'],
  ['"让奶蛙…"', '"Ask Naiwa…"'],
  ['连上 Gmail 我就能帮你查邮件', 'Connect Gmail and I can check your mail'],
  ['(滴答清单, international accounts)', '(international accounts)'],
  ["the user's 证件夹", "the user's Documents"],
  ['证件夹', 'Documents'],
  ['留意', 'Heads-up'],
  ['空间', 'Spaces'],
];

export function specsFor(lang: Lang, specs: ToolSpec[]): ToolSpec[] {
  if (lang !== 'en') return specs;
  const walk = (v: unknown): unknown => {
    if (typeof v === 'string') return /[\u3000-\u303f\u4e00-\u9fff]/.test(v) ? SPEC_TEXT.reduce((s, [zh, en]) => s.replaceAll(zh, en), v) : v;
    if (Array.isArray(v)) return v.map(walk);
    if (v && typeof v === 'object') return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, walk(x)]));
    return v;
  };
  return specs.map((s) => walk(s) as ToolSpec);
}
