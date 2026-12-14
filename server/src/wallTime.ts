/** Fixed slots used by the iOS subscriptions. Preserve the user's wall time across DST changes. */
export function nextSlot(label: string | undefined, interval: number, zone: string, now = new Date()): string {
  const fallback = new Date(now.getTime() + interval * 60_000).toISOString();
  const match = /^(每天|周五)\s+(\d{1,2}):(\d{2})$/.exec(label ?? '');
  if (!match || +match[2] > 23 || +match[3] > 59) return fallback;
  const weekly = match[1] === '周五';
  if (interval !== (weekly ? 10080 : 1440)) return fallback;
  try {
    const formatter = new Intl.DateTimeFormat('en-CA', {
      timeZone: zone, hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit',
      hour: '2-digit', minute: '2-digit', second: '2-digit',
    });
    const wall = (time: number) => {
      const p = Object.fromEntries(formatter.formatToParts(time).map(({ type, value }) => [type, Number(value)]));
      return Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second);
    };
    const target = new Date(wall(now.getTime()));
    target.setUTCHours(+match[2], +match[3], 0, 0);
    if (weekly) target.setUTCDate(target.getUTCDate() + (5 - target.getUTCDay() + 7) % 7);
    if (target.getTime() <= wall(now.getTime())) target.setUTCDate(target.getUTCDate() + (weekly ? 7 : 1));
    let guess = target.getTime();
    for (let i = 0; i < 3; i++) guess += target.getTime() - wall(guess);
    return new Date(guess).toISOString();
  } catch {
    return fallback;
  }
}
