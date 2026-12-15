#!/usr/bin/env python3
"""Smoke test for a built site in headless Chromium.

usage: smoke_test.py URL [SWF] [options]

Steps, each with its own time limit:
  1. start-up: wait until the FFDec main window is shown (launcher event "ready");
  2. self-test: the launcher shapes text through HarfBuzz and draws 128 times on the window
     (blits and anti-aliased fills). Fails if the VM stops (e.g. a function signature trap) or
     if the bytes allocated with malloc grow by more than --max-leak MB;
  3. open a SWF (a generated test SWF unless one is given) and wait until FFDec reports it
     loaded; then check that the VM is still running after --settle seconds.

The checks count work, not time: the self-test does a fixed number of draws, and the leak
check reads malloc statistics exported by the runtime, not the size of WebAssembly memory.

Browser: Playwright's Chromium, or $CHROME (path to a Chrome/Chromium executable).
"""
import argparse
import asyncio
import os
import sys
import tempfile
import time

from playwright.async_api import async_playwright

HERE = os.path.dirname(os.path.abspath(__file__))
BENIGN_PAGE_ERRORS = ('ResizeObserver loop',)
HEAP = "(ffdec.M && typeof ffdec.M._wasmfix_heap_in_use === 'function') ? ffdec.M._wasmfix_heap_in_use() >>> 0 : -1"
WATCH = """() => {
  const s = window.__smoke = { events: [], exit: null, abort: null, log: [] };
  ffdec.on('event', (name, args) => s.events.push([name, args]));
  ffdec.on('exit', (code) => { s.exit = code; });
  ffdec.on('abort', (what) => { s.abort = String(what); });
  ffdec.on('log', (line) => { s.log.push(line); if (s.log.length > 200) s.log.shift(); });
}"""


class Failure(Exception):
    pass


async def run(a):
    t0 = time.time()
    errors = []

    def log(msg):
        print('%6.1fs %s' % (time.time() - t0, msg), flush=True)

    def on_error(e):
        if not any(b in str(e) for b in BENIGN_PAGE_ERRORS):
            errors.append(str(e))

    async with async_playwright() as p:
        browser = await p.chromium.launch(executable_path=os.environ.get('CHROME') or None, headless=True)
        page = await browser.new_page(viewport={'width': 1280, 'height': 800})
        page.on('pageerror', on_error)

        async def state():
            return await page.evaluate('window.__smoke')

        async def check_alive(step):
            s = await state()
            if s['abort'] or s['exit'] is not None or errors:
                tail = '\n'.join(s['log'][-30:])
                raise Failure('%s: Java VM stopped (abort=%r, exit=%r, page errors=%r)\n%s' % (
                    step, s['abort'], s['exit'], errors[:3], tail))

        async def wait_event(name, limit, step):
            end = time.time() + limit
            while time.time() < end:
                await check_alive(step)
                for ev, args in (await state())['events']:
                    if ev == name:
                        return args
                    if ev == 'error':
                        raise Failure('%s: launcher reported an error: %s' % (step, ' '.join(args)))
                await asyncio.sleep(1)
            raise Failure('%s: no "%s" event within %d s' % (step, name, limit))

        try:
            # 1. start-up (coi-serviceworker may reload the page once)
            await page.goto(a.url)
            end = time.time() + a.start_timeout
            while True:
                try:
                    ready, err = await page.evaluate(
                        "[!!(window.ffdec && window.ffdec.ready),"
                        " (document.getElementById('loadError') || {}).textContent || '']")
                except Exception:
                    ready, err = False, ''
                if err.strip():
                    raise Failure('start-up: the page reported: ' + err.strip())
                if errors:
                    raise Failure('start-up: page error: ' + errors[0])
                if ready:
                    break
                if time.time() > end:
                    raise Failure('start-up: FFDec not ready within %d s' % a.start_timeout)
                await asyncio.sleep(2)
            await page.evaluate(WATCH)
            log('ready')

            # 2. self-test with leak check
            heap0 = await page.evaluate(HEAP)
            if heap0 < 0 and not a.no_heap_check:
                raise Failure('self-test: the runtime does not export wasmfix_heap_in_use')
            await page.evaluate("ffdec.command('selftest')")
            args = await wait_event('selftest', a.step_timeout, 'self-test')
            if not args or args[0] != 'ok':
                raise Failure('self-test failed: ' + ' '.join(args))
            heap1 = await page.evaluate(HEAP)
            if heap0 >= 0:
                grown = (heap1 - heap0) / 1048576
                log('self-test passed (%s draws), malloc in use %+.1f MB' % (args[2], grown))
                if grown > a.max_leak:
                    raise Failure('self-test: malloc in use grew by %.1f MB (limit %d MB)' % (grown, a.max_leak))
            else:
                log('self-test passed (leak check skipped)')

            # 3. open a SWF
            swf = a.swf
            if not swf:
                swf = os.path.join(tempfile.mkdtemp(), 'smoke-test.swf')
                sys.path.insert(0, HERE)
                import make_test_swf
                sys.argv = ['make_test_swf.py', swf]
                make_test_swf.main()
            await page.set_input_files('#filePick', swf)
            await wait_event('loaded', a.step_timeout, 'open')
            log('loaded ' + os.path.basename(swf))
            await asyncio.sleep(a.settle)
            await check_alive('after open')
            if a.screenshot:
                await page.screenshot(path=a.screenshot)
            log('OK')
        finally:
            await browser.close()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('url')
    ap.add_argument('swf', nargs='?', help='SWF to open (default: a generated test SWF)')
    ap.add_argument('--start-timeout', type=int, default=600, help='seconds for start-up')
    ap.add_argument('--step-timeout', type=int, default=300, help='seconds for each later step')
    ap.add_argument('--max-leak', type=int, default=32, help='MB of malloc growth allowed in the self-test')
    ap.add_argument('--settle', type=int, default=10, help='seconds to keep running after opening')
    ap.add_argument('--no-heap-check', action='store_true', help='allow runtimes without heap statistics')
    ap.add_argument('--screenshot')
    a = ap.parse_args()
    try:
        asyncio.run(run(a))
    except Failure as e:
        print('FAILED: %s' % e, file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
