#!/usr/bin/env python3
"""Naiwa's browser hands inside the sandbox.

The Worker can't run Playwright, so each browser tool call runs this once over the AIO shell API:

    python3 /opt/naiwa/nb.py <command> <base64 JSON args>

It attaches to the sandbox's own Chrome over CDP (the one on the VNC screen, so the live view in the app
shows exactly what happens), does one thing, and prints one JSON result between <<NB>> markers (the shell
API returns a PTY's combined output, so anything else printed is ignored).

Commands: open, snapshot, act, state_export, state_import.
"""
import base64
import json
import os
import sys
import time
import urllib.request

from playwright.sync_api import sync_playwright

MARK = "<<NB>>"
TEXT_CHARS = 6000
MAX_ELEMENTS = 120

# Marks the interactive elements in view-order with data-nb-ref and describes them, plus the page text.
SNAPSHOT_JS = r"""
(max) => {
  const sel = 'a[href], button, input, textarea, select, summary, [role=button], [role=link], [role=checkbox], [role=tab], [role=menuitem], [role=option], [contenteditable=""], [contenteditable=true], [onclick]';
  document.querySelectorAll('[data-nb-ref]').forEach(e => e.removeAttribute('data-nb-ref'));
  const seen = [];
  for (const el of document.querySelectorAll(sel)) {
    const r = el.getBoundingClientRect();
    const st = getComputedStyle(el);
    if (r.width < 2 || r.height < 2 || st.visibility === 'hidden' || st.display === 'none') continue;
    if (el.disabled) continue;
    seen.push({ el, top: r.top + window.scrollY, inView: r.bottom > 0 && r.top < innerHeight });
  }
  // What's on screen first, then the rest of the page from the top.
  seen.sort((a, b) => (b.inView - a.inView) || (a.top - b.top));
  const out = [];
  for (const [i, { el, inView }] of seen.slice(0, max).entries()) {
    const ref = i + 1;
    el.setAttribute('data-nb-ref', String(ref));
    const tag = el.tagName.toLowerCase();
    const type = el.getAttribute('type');
    const labelled = el.labels && el.labels[0] ? el.labels[0].innerText : '';
    const isField = tag === 'input' || tag === 'textarea' || tag === 'select';
    const label = (el.getAttribute('aria-label') || labelled || (isField ? '' : el.innerText) || el.getAttribute('placeholder') || el.getAttribute('title') || el.getAttribute('alt') || el.getAttribute('name') || (isField ? '' : el.value) || '').replace(/\s+/g, ' ').trim().slice(0, 80);
    let d = `[${ref}] ${tag}${type ? `[${type}]` : ''}${el.getAttribute('role') ? `(${el.getAttribute('role')})` : ''} "${label}"`;
    if ((tag === 'input' || tag === 'textarea') && type !== 'password' && el.value) d += ` value="${String(el.value).slice(0, 60)}"`;
    if (type === 'checkbox' || type === 'radio') d += el.checked ? ' checked' : ' unchecked';
    if (tag === 'select') d += ` options=${JSON.stringify([...el.options].slice(0, 15).map(o => o.text.trim()))}`;
    if (tag === 'a') { try { d += ` -> ${new URL(el.href).pathname.slice(0, 60)}`; } catch (e) {} }
    if (!inView) d += ' (below)';
    out.push(d);
  }
  return {
    url: location.href,
    title: document.title,
    text: (document.body ? document.body.innerText : '').replace(/\n{3,}/g, '\n\n').slice(0, %d),
    elements: out,
    more: Math.max(0, seen.length - max),
    scroll: { y: Math.round(scrollY), height: document.documentElement.scrollHeight, view: innerHeight },
  };
}
""" % TEXT_CHARS


def emit(obj):
    sys.stdout.write("\n" + MARK + json.dumps(obj, ensure_ascii=False) + MARK + "\n")
    sys.stdout.flush()


def cdp_url():
    key = os.environ.get("SANDBOX_API_KEY", "")
    req = urllib.request.Request("http://127.0.0.1:8080/v1/browser/info", headers={"X-AIO-API-Key": key} if key else {})
    with urllib.request.urlopen(req, timeout=10) as res:
        body = json.loads(res.read())
    return (body.get("data") or body).get("cdp_url")


ACTIVE = "/tmp/nb-active"
BLANK = ("about:blank", "chrome://newtab/", "chrome://new-tab-page/")


def target_id(page):
    try:
        s = page.context.new_cdp_session(page)
        tid = s.send("Target.getTargetInfo")["targetInfo"]["targetId"]
        s.detach()
        return tid
    except Exception:
        return None


def remember(page):
    """The tab the agent is working in, by CDP target id: every call is a new connection, and the tab order
    Playwright reports then isn't the order they were opened in."""
    tid = target_id(page)
    if tid:
        with open(ACTIVE, "w") as f:
            f.write(tid)


def page_of(context):
    pages = [p for p in context.pages if not p.url.startswith("devtools://")]
    if not pages:
        page = context.new_page()
    else:
        page = None
        try:
            with open(ACTIVE) as f:
                want = f.read().strip()
            page = next((p for p in pages if target_id(p) == want), None)
        except OSError:
            pass
        if page is None:
            real = [p for p in pages if p.url not in BLANK]
            page = (real or pages)[-1]
    page.bring_to_front()
    return page


def settle(page):
    try:
        page.wait_for_load_state("domcontentloaded", timeout=15000)
    except Exception:
        pass
    try:
        page.wait_for_load_state("networkidle", timeout=4000)
    except Exception:
        pass


def snapshot(page):
    settle(page)
    snap = page.evaluate(SNAPSHOT_JS, MAX_ELEMENTS)
    snap["tabs"] = len(page.context.pages)
    return snap


def act(context, page, a):
    action = a.get("action")
    ref = a.get("ref")
    target = page.locator(f'[data-nb-ref="{ref}"]').first if ref is not None else None
    before = len(context.pages)
    if action in ("click", "type", "select", "check") and target is None:
        raise ValueError(f"{action} needs ref (a number from the last snapshot)")
    if action == "click":
        target.click(timeout=10000)
    elif action == "type":
        target.fill(str(a.get("text", "")), timeout=10000)
        if a.get("submit"):
            target.press("Enter")
    elif action == "select":
        target.select_option(label=str(a.get("text", "")), timeout=10000)
    elif action == "check":
        target.set_checked(bool(a.get("checked", True)), timeout=10000)
    elif action == "press":
        page.keyboard.press(str(a.get("key", "Enter")))
    elif action == "scroll":
        page.mouse.wheel(0, int(a.get("dy", 700)))
        time.sleep(0.5)
    elif action == "back":
        page.go_back(timeout=15000)
    elif action == "wait":
        time.sleep(min(10, float(a.get("seconds", 2))))
    else:
        raise ValueError(f"unknown action {action}")
    time.sleep(0.8)
    # A link that opened a new tab: follow it there.
    if len(context.pages) > before:
        page = context.pages[-1]
        page.bring_to_front()
    return page


def site_of(domain):
    parts = domain.lstrip(".").split(".")
    return ".".join(parts[-3:]) if len(parts) > 2 and len(parts[-1]) == 2 and len(parts[-2]) <= 3 else ".".join(parts[-2:])


def state_export(context):
    state = context.storage_state()
    sites = {}
    for c in state.get("cookies", []):
        sites.setdefault(site_of(c["domain"]), {"cookies": [], "origins": []})["cookies"].append(c)
    for o in state.get("origins", []):
        host = o["origin"].split("://", 1)[-1].split(":")[0]
        sites.setdefault(site_of(host), {"cookies": [], "origins": []})["origins"].append(o)
    return {"sites": sites}


def state_import(context, a):
    cookies, origins = [], []
    for site in (a.get("sites") or {}).values():
        cookies += site.get("cookies", [])
        origins += site.get("origins", [])
    if cookies:
        context.add_cookies(cookies)
    if origins:
        # localStorage can only be written from its own origin: set it the first time a page of that origin loads.
        context.add_init_script(
            "(() => { const all = %s; const o = all.find(x => x.origin === location.origin); if (!o || sessionStorage.__nbSeeded) return;"
            " for (const kv of o.localStorage) { try { if (localStorage.getItem(kv.name) === null) localStorage.setItem(kv.name, kv.value); } catch (e) {} }"
            " sessionStorage.__nbSeeded = '1'; })()" % json.dumps(origins)
        )
    return {"cookies": len(cookies), "origins": len(origins)}


def main():
    cmd = sys.argv[1]
    raw = sys.argv[2] if len(sys.argv) > 2 else ""
    if raw.startswith("@"):
        with open(raw[1:]) as f:
            a = json.load(f)
        os.remove(raw[1:])
    else:
        a = json.loads(base64.b64decode(raw).decode()) if raw else {}
    with sync_playwright() as pw:
        key = os.environ.get("SANDBOX_API_KEY", "")
        # The image's nginx fronts CDP with the same key as its API.
        browser = pw.chromium.connect_over_cdp(cdp_url(), timeout=20000, headers={"X-AIO-API-Key": key} if key else None)
        context = browser.contexts[0] if browser.contexts else browser.new_context()
        if cmd == "open":
            url = str(a.get("url", ""))
            if "://" not in url:
                url = "https://" + url
            page = page_of(context) if a.get("same_tab") else context.new_page()
            page.bring_to_front()
            # Empty tabs only clutter the screen the user may be watching.
            for p in context.pages:
                if p != page and p.url in BLANK:
                    p.close()
            page.goto(url, timeout=45000, wait_until="domcontentloaded")
            remember(page)
            emit({"ok": True, **snapshot(page)})
        elif cmd == "snapshot":
            page = page_of(context)
            remember(page)
            emit({"ok": True, **snapshot(page)})
        elif cmd == "act":
            page = act(context, page_of(context), a)
            remember(page)
            emit({"ok": True, **snapshot(page)})
        elif cmd == "state_export":
            emit({"ok": True, **state_export(context)})
        elif cmd == "state_import":
            emit({"ok": True, **state_import(context, a)})
        else:
            emit({"ok": False, "error": f"unknown command {cmd}"})
        # Leaves Chrome and its tabs running: only this connection closes.


if __name__ == "__main__":
    try:
        main()
    except Exception as e:  # noqa: BLE001 - every failure goes back to the model as text
        emit({"ok": False, "error": f"{type(e).__name__}: {str(e)[:500]}"})
