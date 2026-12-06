#!/usr/bin/env python3
"""Naiwa's always-on browser bridge inside the sandbox (port 8090, run by supervisord).

It holds one CDP connection to the sandbox's Chrome for the computer's whole life, which is what lets it:

- keep every tab in phone mode (iPhone viewport, touch, mobile UA): Chrome drops a DevTools session's
  emulation when that session detaches, so a short-lived client can't hold it;
- serve the live view the app shows: just the page, phone-shaped, plus what has focus (so the app can raise
  the right keyboard) — no desktop, no tab strip;
- turn the user's taps, swipes and typing into touch and key events on the page;
- run the agent's browser commands (open, snapshot, act, state_export, state_import) without starting
  Playwright again on every call.

Every request needs X-AIO-API-Key = $SANDBOX_API_KEY (the port is reachable from outside through E2B, behind
the sandbox's traffic token too).
"""
import asyncio
import base64
import hashlib
import json
import math
import os
import urllib.request

from aiohttp import web
from playwright.async_api import async_playwright

PORT = 8090
KEY = os.environ.get("SANDBOX_API_KEY", "")
TEXT_CHARS = 6000
MAX_ELEMENTS = 120
BLANK = ("about:blank", "chrome://newtab/", "chrome://new-tab-page/")

UA = os.environ.get(
    "NAIWA_MOBILE_UA",
    "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1",
)
ACCEPT_LANGUAGE = "zh-CN,zh;q=0.9,en;q=0.8"
SCALE = 3  # iPhone pixel density, so pages pick their sharpest images
FRAME_SCALE = 2  # live-view pixels per CSS pixel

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

# What has focus in this frame, if it takes typing: the app raises a matching keyboard for it.
FOCUS_JS = r"""
() => {
  const el = document.activeElement;
  if (!el || el === document.body || el === document.documentElement) return null;
  if (el.tagName === 'IFRAME') return { iframe: true };
  const tag = el.tagName.toLowerCase();
  const type = (el.getAttribute('type') || 'text').toLowerCase();
  const fieldTypes = ['text', 'password', 'email', 'tel', 'number', 'search', 'url'];
  const editable = (tag === 'input' && fieldTypes.includes(type)) || tag === 'textarea' || el.isContentEditable;
  if (!editable || el.readOnly || el.disabled) return null;
  const hint = [el.name, el.id, el.placeholder, el.getAttribute('aria-label'), el.getAttribute('autocomplete')].join(' ').toLowerCase();
  let kind = 'text';
  if (type === 'password') kind = 'password';
  else if (el.getAttribute('autocomplete') === 'one-time-code' || /验证码|校验码|动态码|动态密码|otp|sms|verif|code/.test(hint)) kind = 'code';
  else if (type === 'tel' || /手机|电话|phone|mobile|\btel\b/.test(hint)) kind = 'tel';
  else if (type === 'email' || /邮箱|email/.test(hint)) kind = 'email';
  else if (type === 'number' || el.inputMode === 'numeric' || el.inputMode === 'decimal') kind = 'number';
  else if (type === 'search' || el.getAttribute('enterkeyhint') === 'search') kind = 'search';
  else if (tag === 'textarea' || el.isContentEditable) kind = 'multiline';
  const r = el.getBoundingClientRect();
  const label = (el.getAttribute('placeholder') || el.getAttribute('aria-label') || (el.labels && el.labels[0] ? el.labels[0].innerText : '') || '').replace(/\s+/g, ' ').trim().slice(0, 40);
  return { kind, label, rect: [r.left, r.top, r.width, r.height].map(Math.round), filled: !!(el.value || (el.isContentEditable && el.textContent)) };
}
"""

# A <select> under the finger: its popup isn't part of the page's pixels, so the app shows its own picker.
SELECT_AT_JS = r"""
([x, y]) => {
  const el = document.elementFromPoint(x, y);
  const s = el && el.closest('select');
  if (!s || s.disabled) return null;
  return { options: [...s.options].slice(0, 200).map(o => o.text.trim()), selected: s.selectedIndex };
}
"""

SELECT_SET_JS = r"""
([x, y, i]) => {
  const el = document.elementFromPoint(x, y);
  const s = el && el.closest('select');
  if (!s) return false;
  s.selectedIndex = i;
  s.dispatchEvent(new Event('input', { bubbles: true }));
  s.dispatchEvent(new Event('change', { bubbles: true }));
  return true;
}
"""


def cdp_url():
    req = urllib.request.Request("http://127.0.0.1:8080/v1/browser/info", headers={"X-AIO-API-Key": KEY} if KEY else {})
    with urllib.request.urlopen(req, timeout=10) as res:
        body = json.loads(res.read())
    return (body.get("data") or body).get("cdp_url")


def site_of(domain):
    parts = domain.lstrip(".").split(".")
    return ".".join(parts[-3:]) if len(parts) > 2 and len(parts[-1]) == 2 and len(parts[-2]) <= 3 else ".".join(parts[-2:])


class Bridge:
    def __init__(self):
        self.browser = None
        self.context = None
        self.page = None  # the tab the agent (and the live view) is on
        self.sessions = {}  # page -> its CDP session, held open: emulation lasts as long as it does
        self.viewport = (390, 844)

    async def start(self):
        pw = await async_playwright().start()
        url = None
        for _ in range(60):  # Chrome may still be coming up
            try:
                url = cdp_url()
                if url:
                    break
            except Exception:
                pass
            await asyncio.sleep(1)
        self.browser = await pw.chromium.connect_over_cdp(url, timeout=30000, headers={"X-AIO-API-Key": KEY} if KEY else None)
        # Lost Chrome: exit and let supervisord start a fresh bridge.
        self.browser.on("disconnected", lambda: os._exit(1))
        self.context = self.browser.contexts[0] if self.browser.contexts else await self.browser.new_context()
        self.context.on("page", lambda p: asyncio.ensure_future(self.adopt(p, focus=True)))
        for p in self.context.pages:
            await self.adopt(p)
        real = [p for p in self.context.pages if p.url not in BLANK and not p.url.startswith("devtools://")]
        if real:
            self.page = real[-1]

    async def adopt(self, page, focus=False):
        if page.url.startswith("devtools://") or page in self.sessions:
            return
        try:
            s = await page.context.new_cdp_session(page)
            self.sessions[page] = s
            await self.emulate(page)
        except Exception as e:  # a tab that closed right away
            print("adopt failed", e, flush=True)
            self.sessions.pop(page, None)
            return
        page.on("close", lambda p=page: self.forget(p))
        # Alerts and confirms would block the page (and every later command): say yes, like a tap on OK.
        page.on("dialog", lambda d: asyncio.ensure_future(d.accept()))
        if focus:  # a link that opened a new tab: that's where things continue
            self.page = page

    def forget(self, page):
        self.sessions.pop(page, None)
        if self.page == page:
            rest = [p for p in self.context.pages if p != page and not p.url.startswith("devtools://")]
            self.page = rest[-1] if rest else None

    async def emulate(self, page):
        s = self.sessions[page]
        w, h = self.viewport
        await s.send("Emulation.setDeviceMetricsOverride", {
            "width": w, "height": h, "deviceScaleFactor": SCALE, "mobile": True,
            "screenWidth": w, "screenHeight": h, "screenOrientation": {"type": "portraitPrimary", "angle": 0},
        })
        await s.send("Emulation.setTouchEmulationEnabled", {"enabled": True, "maxTouchPoints": 5})
        # No userAgentMetadata: Chrome then sends no client hints, like Safari.
        await s.send("Emulation.setUserAgentOverride", {"userAgent": UA, "acceptLanguage": ACCEPT_LANGUAGE, "platform": "iPhone"})

    async def set_viewport(self, w, h):
        w = max(320, min(500, int(w)))
        h = max(400, min(1100, int(h)))
        if (w, h) == self.viewport:
            return
        self.viewport = (w, h)
        for p in list(self.sessions):
            try:
                await self.emulate(p)
            except Exception:
                pass

    async def current(self):
        if self.page is None or self.page.is_closed():
            pages = [p for p in self.context.pages if not p.url.startswith("devtools://")]
            self.page = pages[-1] if pages else await self.context.new_page()
            await self.adopt(self.page)
        return self.page

    # The agent's commands --------------------------------------------------------------------------------

    async def settle(self, page):
        try:
            await page.wait_for_load_state("domcontentloaded", timeout=15000)
        except Exception:
            pass
        try:
            await page.wait_for_load_state("networkidle", timeout=4000)
        except Exception:
            pass

    async def snapshot(self, page):
        await self.settle(page)
        snap = await page.evaluate(SNAPSHOT_JS, MAX_ELEMENTS)
        snap["tabs"] = len(page.context.pages)
        return snap

    async def command(self, cmd, a):
        if cmd == "open":
            url = str(a.get("url", ""))
            if "://" not in url and not url.startswith(("data:", "about:")):
                url = "https://" + url
            if a.get("same_tab"):
                page = await self.current()
            else:
                page = await self.context.new_page()
                await self.adopt(page)  # phone mode before the first request
            self.page = page
            await page.bring_to_front()
            # Empty tabs only clutter things.
            for p in self.context.pages:
                if p != page and p.url in BLANK:
                    await p.close()
            await page.goto(url, timeout=45000, wait_until="domcontentloaded")
            return {"ok": True, **await self.snapshot(page)}
        if cmd == "snapshot":
            return {"ok": True, **await self.snapshot(await self.current())}
        if cmd == "act":
            await self.act(await self.current(), a)
            return {"ok": True, **await self.snapshot(await self.current())}
        if cmd == "state_export":
            return {"ok": True, **await self.state_export()}
        if cmd == "state_import":
            return {"ok": True, **await self.state_import(a)}
        return {"ok": False, "error": f"unknown command {cmd}"}

    async def act(self, page, a):
        action = a.get("action")
        ref = a.get("ref")
        target = page.locator(f'[data-nb-ref="{ref}"]').first if ref is not None else None
        if action in ("click", "type", "select", "check") and target is None:
            raise ValueError(f"{action} needs ref (a number from the last snapshot)")
        if action == "click":
            await target.click(timeout=10000)
        elif action == "type":
            await target.fill(str(a.get("text", "")), timeout=10000)
            if a.get("submit"):
                await target.press("Enter")
        elif action == "select":
            await target.select_option(label=str(a.get("text", "")), timeout=10000)
        elif action == "check":
            await target.set_checked(bool(a.get("checked", True)), timeout=10000)
        elif action == "press":
            await page.keyboard.press(str(a.get("key", "Enter")))
        elif action == "scroll":
            w, h = self.viewport
            await page.mouse.move(w / 2, h / 2)
            await page.mouse.wheel(0, int(a.get("dy", 700)))
        elif action == "back":
            await page.go_back(timeout=15000)
        elif action == "wait":
            await asyncio.sleep(min(10, float(a.get("seconds", 2))))
        else:
            raise ValueError(f"unknown action {action}")
        await asyncio.sleep(0.8)

    async def state_export(self):
        state = await self.context.storage_state()
        sites = {}
        for c in state.get("cookies", []):
            sites.setdefault(site_of(c["domain"]), {"cookies": [], "origins": []})["cookies"].append(c)
        for o in state.get("origins", []):
            host = o["origin"].split("://", 1)[-1].split(":")[0]
            sites.setdefault(site_of(host), {"cookies": [], "origins": []})["origins"].append(o)
        return {"sites": sites}

    async def state_import(self, a):
        cookies, origins = [], []
        for site in (a.get("sites") or {}).values():
            cookies += site.get("cookies", [])
            origins += site.get("origins", [])
        if cookies:
            await self.context.add_cookies(cookies)
        if origins:
            # localStorage can only be written from its own origin: set it the first time a page of that origin loads.
            await self.context.add_init_script(
                "(() => { const all = %s; const o = all.find(x => x.origin === location.origin); if (!o || sessionStorage.__nbSeeded) return;"
                " for (const kv of o.localStorage) { try { if (localStorage.getItem(kv.name) === null) localStorage.setItem(kv.name, kv.value); } catch (e) {} }"
                " sessionStorage.__nbSeeded = '1'; })()" % json.dumps(origins)
            )
        return {"cookies": len(cookies), "origins": len(origins)}

    # The live view and the user's hands ------------------------------------------------------------------

    async def frame(self):
        page = await self.current()
        s = self.sessions.get(page)
        if s is None:
            await self.adopt(page)
            s = self.sessions[page]
        vv = (await asyncio.wait_for(s.send("Page.getLayoutMetrics"), timeout=3))["cssVisualViewport"]
        # 2x, not the page's 3x: less than half the bytes, and still crisp on a phone.
        clip = {"x": vv["pageX"], "y": vv["pageY"], "width": vv["clientWidth"], "height": vv["clientHeight"], "scale": FRAME_SCALE / SCALE}  # clip scale is on top of the 3x
        shot = await asyncio.wait_for(
            s.send("Page.captureScreenshot", {"format": "jpeg", "quality": 62, "clip": clip, "optimizeForSpeed": True}), timeout=6
        )
        meta = {"url": page.url, "title": "", "focus": None, "viewport": list(self.viewport), "tabs": len(self.context.pages)}
        try:
            meta["title"] = await asyncio.wait_for(page.title(), timeout=1.5)
            meta["focus"] = await asyncio.wait_for(self.focus(page), timeout=1.5)
            hist = await asyncio.wait_for(s.send("Page.getNavigationHistory"), timeout=1.5)
            meta["canGoBack"] = hist.get("currentIndex", 0) > 0
        except Exception:
            pass  # mid-navigation: the picture alone will do
        meta["loading"] = await self.loading(page)
        return base64.b64decode(shot["data"]), meta

    async def loading(self, page):
        try:
            return await asyncio.wait_for(page.evaluate("document.readyState"), timeout=0.8) != "complete"
        except Exception:
            return True

    async def focus(self, page):
        f = await page.main_frame.evaluate(FOCUS_JS)
        if not (f and f.get("iframe")):
            return f
        # Focus is inside a frame (login boxes often are): find it, and place its rect on the page.
        for fr in page.frames[1:]:
            try:
                inner = await fr.evaluate(FOCUS_JS)
                if not inner or inner.get("iframe"):
                    continue
                el = await fr.frame_element()
                box = await el.bounding_box()
                if box:
                    x, y, w, h = inner["rect"]
                    inner["rect"] = [round(box["x"] + x), round(box["y"] + y), w, h]
                return inner
            except Exception:
                continue
        return None

    async def swipe(self, page, x, y, dx, dy, velocity=0.0):
        """Replays the user's finger drag of (dx, dy) from (x, y) as touch events, at the speed they let go
        with: a flick keeps gliding (Chrome's own fling), a drag that stopped stays put. Touch rather than a
        wheel, so pages that run their own touch scrolling (common in mobile sites) move too."""
        dist = math.hypot(dx, dy)
        if dist < 1:
            return
        w, h = self.viewport
        # Keep the whole drag on the screen.
        x = min(max(x, 1 - min(dx, 0)), w - 1 - max(dx, 0)) if abs(dx) < w - 2 else x
        y = min(max(y, 1 - min(dy, 0)), h - 1 - max(dy, 0)) if abs(dy) < h - 2 else y
        s = self.sessions[page]
        dur = min(0.45, max(0.08, dist / max(float(velocity), 1.0)))
        steps = max(5, int(dur / 0.016))
        send = lambda kind, px, py: s.send("Input.dispatchTouchEvent", {"type": kind, "touchPoints": [{"x": px, "y": py, "radiusX": 4, "radiusY": 4, "force": 1}]})
        await send("touchStart", x, y)
        for i in range(1, steps + 1):
            await send("touchMove", x + dx * i / steps, y + dy * i / steps)
            await asyncio.sleep(dur / steps)
        if velocity < 300:  # the finger rested before lifting: no glide
            await asyncio.sleep(0.12)
            await send("touchMove", x + dx, y + dy)
        await s.send("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})

    async def tap(self, page, x, y):
        s = self.sessions[page]
        await s.send("Input.dispatchTouchEvent", {"type": "touchStart", "touchPoints": [{"x": x, "y": y, "radiusX": 4, "radiusY": 4, "force": 1}]})
        await asyncio.sleep(0.05)
        await s.send("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})

    async def user_input(self, b):
        page = await self.current()
        if page not in self.sessions:
            await self.adopt(page)
        t = b.get("type")
        x, y = float(b.get("x") or 0), float(b.get("y") or 0)
        if t == "tap":
            try:
                sel = await page.evaluate(SELECT_AT_JS, [x, y])
            except Exception:
                sel = None
            if sel:
                return {"ok": True, "select": sel}
            await self.tap(page, x, y)
        elif t == "choose":
            await page.evaluate(SELECT_SET_JS, [x, y, int(b.get("index", 0))])
        elif t == "swipe":
            await self.swipe(page, x, y, float(b.get("dx") or 0), float(b.get("dy") or 0), float(b.get("velocity") or 0))
        elif t == "scroll":  # older app builds: dy > 0 scrolls down
            w, h = self.viewport
            await page.mouse.move(w / 2, h / 2)
            await page.mouse.wheel(0, float(b.get("dy") or 0))
        elif t == "text":
            await page.keyboard.insert_text(str(b.get("text", ""))[:2000])
        elif t == "key":
            key = {"backspace": "Backspace", "enter": "Enter", "tab": "Tab", "escape": "Escape"}.get(str(b.get("key", "")).lower(), str(b.get("key") or "Enter"))
            for _ in range(max(1, min(200, int(b.get("count") or 1)))):
                await page.keyboard.press(key)
        elif t == "back":
            await page.go_back(timeout=10000)
        elif t == "forward":
            await page.go_forward(timeout=10000)
        elif t == "reload":
            await page.reload(timeout=15000, wait_until="commit")
        elif t == "viewport":
            await self.set_viewport(b.get("width") or 390, b.get("height") or 844)
        else:
            return {"ok": False, "error": f"unknown input {t}"}
        return {"ok": True}


bridge = Bridge()


@web.middleware
async def auth(request, handler):
    if KEY and request.headers.get("X-AIO-API-Key") != KEY:
        return web.json_response({"ok": False, "error": "unauthorized"}, status=401)
    return await handler(request)


async def health(_):
    return web.json_response({"ok": True, "viewport": list(bridge.viewport), "tabs": len(bridge.context.pages)})


async def nb(request):
    cmd = request.match_info["cmd"]
    a = await request.json() if request.can_read_body else {}
    try:
        return web.json_response(await bridge.command(cmd, a))
    except Exception as e:  # every failure goes back to the model as text
        return web.json_response({"ok": False, "error": f"{type(e).__name__}: {str(e)[:500]}"})


async def frame(request):
    try:
        img, meta = await bridge.frame()
    except Exception as e:
        return web.json_response({"ok": False, "error": f"{type(e).__name__}: {str(e)[:300]}"}, status=503)
    meta_b64 = base64.b64encode(json.dumps(meta, ensure_ascii=False).encode()).decode()
    etag = '"%s"' % hashlib.md5(img).hexdigest()[:16]
    headers = {"X-Naiwa-Frame": meta_b64, "ETag": etag, "Cache-Control": "no-store"}
    if request.headers.get("If-None-Match") == etag:  # same picture as last time: just the state
        return web.Response(status=304, headers=headers)
    return web.Response(body=img, content_type="image/jpeg", headers=headers)


async def user_input(request):
    b = await request.json()
    try:
        return web.json_response(await bridge.user_input(b))
    except Exception as e:
        return web.json_response({"ok": False, "error": f"{type(e).__name__}: {str(e)[:300]}"}, status=500)


async def main():
    await bridge.start()
    app = web.Application(middlewares=[auth], client_max_size=32 * 1024 * 1024)
    app.add_routes([
        web.get("/health", health),
        web.post("/nb/{cmd}", nb),
        web.get("/frame", frame),
        web.post("/input", user_input),
    ])
    runner = web.AppRunner(app, access_log=None)
    await runner.setup()
    await web.TCPSite(runner, "0.0.0.0", PORT).start()
    print(f"naiwa live bridge on :{PORT}", flush=True)
    await asyncio.Event().wait()


if __name__ == "__main__":
    asyncio.run(main())
