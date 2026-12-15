#!/usr/bin/env python3
"""Smoke test for a built site: start FFDec in headless Chrome and open a SWF.

usage: smoke_test.py URL [SWF] [--timeout SECONDS] [--screenshot PNG]

Checks, in order:
  1. the FFDec main window comes up (the launcher reports "ready");
  2. the launcher's self-test passes: text shaping through HarfBuzz and a repaint
     (an indirect-call signature mismatch in the runtime traps here);
  3. if a SWF is given, it opens ("opened"), and while its preview plays for 20 seconds the
     WebAssembly memory grows by less than --max-growth MB (catches native image leaks).
Fails on a page error, a VM abort or exit, or a timeout.

Requires the `playwright` Python package. Browser: $CHROME=bundled uses Playwright's own
Chromium (`python -m playwright install chromium`); $CHROME=/path uses that executable;
unset uses /usr/bin/google-chrome if present, else Playwright's Chromium.
"""
import argparse
import asyncio
import os
import sys
import time

from playwright.async_api import async_playwright

MEM = "Math.round(ffdec.M.HEAPU8.buffer.byteLength / 1048576)"
WATCH = """() => {
  window.__smoke = { events: [], exit: null, abort: null };
  ffdec.on('event', (name, args) => window.__smoke.events.push(name));
  ffdec.on('exit', (code) => { window.__smoke.exit = code; });
  ffdec.on('abort', (what) => { window.__smoke.abort = String(what); });
}"""


async def run(a):
    errors = []
    t0 = time.time()

    def log(msg):
        print('%6.1fs %s' % (time.time() - t0, msg), flush=True)

    async with async_playwright() as p:
        exe = os.environ.get('CHROME') or ('/usr/bin/google-chrome' if os.path.exists('/usr/bin/google-chrome') else None)
        if exe == 'bundled':
            exe = None
        browser = await p.chromium.launch(executable_path=exe, headless=True, args=['--no-sandbox'])
        page = await browser.new_page(viewport={'width': 1280, 'height': 800})
        page.on('pageerror', lambda e: errors.append(str(e)))
        await page.goto(a.url)
        # coi-serviceworker may reload the page once to enable cross-origin isolation
        deadline = t0 + a.timeout
        while time.time() < deadline:
            try:
                state = await page.evaluate(
                    "() => [window.crossOriginIsolated, !!(window.ffdec && window.ffdec.ready),"
                    " (document.getElementById('loadError') || {}).textContent || '']")
            except Exception:
                state = [False, False, '']
            if state[2].strip():
                raise SystemExit('page reported an error: ' + state[2].strip())
            if state[1]:
                break
            if errors:
                raise SystemExit('page error before start-up: ' + errors[0])
            await asyncio.sleep(2)
        else:
            raise SystemExit('FFDec did not start within %d s' % a.timeout)
        log('ready: ' + await page.inner_text('#status'))
        await page.evaluate(WATCH)

        await page.evaluate("ffdec.command('selftest')")
        while time.time() < deadline:
            st = await page.evaluate('window.__smoke')
            if 'selftest' in st['events'] or st['abort'] or st['exit'] is not None or errors:
                break
            await asyncio.sleep(1)
        st = await page.evaluate('window.__smoke')
        if st['abort'] or st['exit'] is not None or errors:
            raise SystemExit('Java VM stopped during the self-test: %s' % (st['abort'] or errors or st['exit']))
        if 'selftest' not in st['events']:
            raise SystemExit('self-test did not report back')
        log('self-test passed')

        if a.swf:
            await page.set_input_files('#filePick', a.swf)
            while time.time() < deadline:
                ev = await page.evaluate('window.__smoke.events')
                if 'opened' in ev:
                    break
                if 'error' in ev:
                    raise SystemExit('launcher reported an error while opening ' + a.swf)
                await asyncio.sleep(1)
            else:
                raise SystemExit('SWF not opened within the time limit')
            log('opened ' + os.path.basename(a.swf))
            await asyncio.sleep(5)
            m0 = await page.evaluate(MEM)
            await asyncio.sleep(20)          # preview playing: blits and repaints
            m1 = await page.evaluate(MEM)
            log('wasm memory while the preview plays: %d -> %d MB' % (m0, m1))
            if m1 - m0 > a.max_growth:
                raise SystemExit('wasm memory grew by %d MB in 20 s (leak?)' % (m1 - m0))

        state = await page.evaluate('window.__smoke')
        if a.screenshot:
            await page.screenshot(path=a.screenshot)
        mem = await page.evaluate(MEM)
        await browser.close()
    if state['abort'] or state['exit'] is not None:
        raise SystemExit('Java VM stopped: abort=%r exit=%r' % (state['abort'], state['exit']))
    if errors:
        raise SystemExit('page errors: ' + '; '.join(errors[:5]))
    log('OK (wasm memory %d MB)' % mem)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('url')
    ap.add_argument('swf', nargs='?')
    ap.add_argument('--timeout', type=int, default=300)
    ap.add_argument('--max-growth', type=int, default=48)
    ap.add_argument('--screenshot')
    asyncio.run(run(ap.parse_args()))


if __name__ == '__main__':
    sys.exit(main())
