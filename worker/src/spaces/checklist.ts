import { tr, type Lang } from '../i18n';

/** The one space that needs no model: a list you can tick, add to and clear. Data: { items: [{ id, title, note, place, done }] }. */
export const checklistHtml = (lang: Lang): string => {
  const t = (zh: string, en: string) => tr(lang, zh, en);
  return `<div class="card"><div class="row"><span class="num" id="count"></span><span class="grow muted" id="left"></span></div><div class="bar"><i id="bar"></i></div></div>
<div class="card list" id="list"></div>
<form class="row" data-act="add"><input class="grow" id="new" placeholder="${t('添加一项', 'Add an item')}" autocomplete="off" enterkeyhint="done"><button class="primary">${t('添加', 'Add')}</button></form>
<div class="row"><button class="plain" data-act="clear" id="clear">${t('清掉已完成的', 'Clear completed')}</button></div>
<script>
const d = naiwa.data; if (!Array.isArray(d.items)) d.items = [];
const $ = (id) => document.getElementById(id);
naiwa.render(() => {
  const done = d.items.filter((x) => x.done).length, all = d.items.length;
  $('count').textContent = done + '/' + all;
  $('left').textContent = !all ? '${t('还没有内容', 'Nothing here yet')}' : done === all ? '${t('都完成了', 'All done')}' : '${t('还剩 ', '')}' + (all - done) + '${t(' 项', ' left')}';
  $('bar').style.width = (all ? (done / all) * 100 : 0) + '%';
  $('clear').hidden = !done;
  $('list').hidden = !all;
  $('list').innerHTML = d.items.map((x) => '<div class="row"><input type="checkbox" aria-label="' + naiwa.esc(x.title) + '" data-act="toggle" data-id="' + naiwa.esc(x.id) + '"' + (x.done ? ' checked' : '') + '><div class="grow"><div class="' + (x.done ? 'done' : '') + '">' + naiwa.esc(x.title) + '</div>' + [x.note, x.place].filter(Boolean).map((t) => '<div class="muted small">' + naiwa.esc(t) + '</div>').join('') + '</div><button class="plain" aria-label="${t('删除', 'Delete')}" data-act="remove" data-id="' + naiwa.esc(x.id) + '">${t('删除', 'Delete')}</button></div>').join('');
  naiwa.summary(all ? done + '/' + all + '${t(' 已完成', ' done')}' : '${t('空清单', 'Empty list')}');
});
naiwa.on('toggle', (el) => { const x = d.items.find((i) => String(i.id) === el.dataset.id); if (!x) return; x.done = el.checked; naiwa.haptic(d.items.every((i) => i.done) ? 'success' : 'light'); naiwa.save(); });
naiwa.on('remove', (el) => { d.items = d.items.filter((i) => String(i.id) !== el.dataset.id); naiwa.save(); });
naiwa.on('clear', () => { d.items = d.items.filter((i) => !i.done); naiwa.save(); });
naiwa.on('add', () => { const t = $('new').value.trim(); if (!t) return; $('new').value = ''; d.items.push({ id: naiwa.id(), title: t, note: '', place: '', done: false }); naiwa.save(); });
</script>`;
};

/** The tile line, as the page itself writes it. */
export function checklistSummary(items: unknown[], lang: Lang): string {
  const done = items.filter((x) => (x as { done: boolean }).done).length;
  return items.length ? tr(lang, `${done}/${items.length} 已完成`, `${done}/${items.length} done`) : tr(lang, '空清单', 'Empty list');
}

export function checklistData(raw: unknown): { items: unknown[] } {
  const items = (raw as { items?: unknown } | null)?.items;
  return {
    items: (Array.isArray(items) ? items : []).slice(0, 500).flatMap((x: Record<string, unknown> | null, i) => {
      const title = String(x?.title ?? '').trim().slice(0, 500);
      return title ? [{ id: String(x?.id ?? i), title, note: String(x?.note ?? '').slice(0, 4000), place: String(x?.place ?? '').slice(0, 300), done: x?.done === true }] : [];
    }),
  };
}
