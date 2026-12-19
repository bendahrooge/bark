#!/usr/bin/env node
// A wheel gesture can begin before the page has enough content to scroll.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import {Browser, expectTitle} from './test_chromium_browser.mjs';

assert.equal(process.platform, 'darwin');
const resultRoot = path.resolve('test-results/chromium-scroll');
fs.mkdirSync(resultRoot, {recursive: true});
const reports = fs.mkdtempSync(path.join(resultRoot, 'run-'));
const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'bark-scroll-'));
const report = {passed: false, checks: [], gestures: {}};
const cases = ['root', 'moving', 'boundary', 'outside', 'nested'];
const server = http.createServer((request, response) => {
  // Keep the page loading throughout the gesture, independent of machine speed.
  if (request.url === '/pending.gif') return;
  const name = request.url.slice(1);
  if (!cases.includes(name)) return response.writeHead(404).end();
  response.writeHead(200, {'Content-Type': 'text/html', 'Cache-Control': 'no-store'});
  response.end(`<!doctype html><link rel="icon" href="data:,">
    <style>
      body { margin: 0 }
      body:not(.root) main { height: 100vh; overflow: auto }
      /* The start position matters. Scroll updates alone have no coordinates. */
      .outside main, .nested main { margin-left: 64px }
      article { height: 100vh; background: repeating-linear-gradient(#eee, #fff 100px) }
      /* Keep the pointer over the panel even when the document moves. */
      .moving main { position: sticky; top: 0 }
      .moving::after, .boundary::after { content: ''; display: block; height: 2400px }
      .boundary article { height: calc(100vh + 180px) }
    </style>
    <body class="${name}">
    <main><article>Reading <img src="/pending.gif" width="1" height="1"></article></main>
    <script>
      const panel = document.querySelector('main');
      const state = () => ({
        page: scrollY, panel: panel.scrollTop,
        pageRange: document.scrollingElement.scrollHeight - innerHeight,
        panelRange: panel.scrollHeight - panel.clientHeight
      });
      let distance = 0, before = null, wheelsAfter = 0;
      addEventListener('wheel', event => {
        if (before) { wheelsAfter++; return; }
        // Change the layout well into one real gesture, after Chromium has
        // selected its initial scroll target. No second gesture or JS scroll.
        distance += event.deltaY;
        if (distance < 220) return;
        before = state();
        if (!document.body.classList.contains('boundary')) {
          document.querySelector('article').style.height = 'calc(100vh + 2400px)';
        }
      }, {passive: true});
      const afterPaint = callback => requestAnimationFrame(() => requestAnimationFrame(callback));
      window.readGesture = () => new Promise(resolve => afterPaint(() =>
        resolve({before, after: state(), wheelsAfter, ready: document.readyState})));
      afterPaint(() => document.title = 'Ready ${name}');
    </script>`);
});

let browser;
try {
  await new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', resolve);
  });
  const base = `http://127.0.0.1:${server.address().port}`;
  browser = new Browser(profile, path.join(reports, 'browser.log'), {
    nativeWindow: true, nativeUI: true, loadFixture: false,
  });
  const {targetId} = await browser.send('Target.createTarget', {url: 'about:blank'});
  const {sessionId} = await browser.send('Target.attachToTarget', {targetId, flatten: true});
  const page = (method, params) => browser.send(method, params, sessionId);
  await page('Page.enable');
  for (const name of cases) {
    const navigation = await page('Page.navigate', {url: `${base}/${name}`});
    assert.ok(!navigation.errorText, navigation.errorText);
    await expectTitle(browser, sessionId, 'Ready ' + name);
    await page('Input.synthesizeScrollGesture', {
      x: name === 'outside' ? 32 : 100, y: 100,
      yDistance: -1050, speed: 1000, gestureSourceType: 'mouse', preventFling: true,
    });
    const {result, exceptionDetails} = await page('Runtime.evaluate', {
      expression: 'readGesture()', awaitPromise: true, returnByValue: true,
    });
    assert.ok(!exceptionDetails, JSON.stringify(exceptionDetails));
    report.gestures[name] = result.value;
    const {before, after, wheelsAfter, ready} = result.value;
    assert.ok(before && wheelsAfter > 0, `${name} received wheel input on both sides of the checkpoint`);
    assert.equal(ready, 'interactive', `${name} is still loading`);
    if (name === 'boundary') {
      assert.ok(after.pageRange > 0 && after.panelRange > 0);
      assert.equal(after.panel, after.panelRange);
      assert.equal(after.page, 0, 'Reaching the end of the panel must not transfer the gesture to the page');
      report.checks.push('A nested scroll stops at its boundary');
    } else if (name === 'moving') {
      assert.ok(before.page > 0 && before.panelRange === 0 && after.panelRange > 0);
      assert.ok(after.page > before.page + 100, 'The document continues scrolling after the panel grows');
      assert.equal(after.panel, 0, 'A new scrollable panel must not steal a moving gesture');
      report.checks.push('Document scrolling keeps its target when a panel grows');
    } else {
      assert.equal(before.pageRange, 0);
      assert.equal(before.panelRange, 0);
      const target = name === 'root' ? 'page' : 'panel';
      assert.ok(after[target + 'Range'] > 0);
      if (name === 'outside') {
        assert.equal(after.panel, 0, 'A panel outside the gesture must stay still');
        report.checks.push('Only a panel under the original pointer can receive the gesture');
      } else {
        assert.ok(after[target] > 100, `The same gesture must scroll the newly scrollable ${target}`);
        if (name === 'nested') {
          assert.ok(after.panel < 1000, 'The panel must not replay the initial 220 pixels of input');
        }
        report.checks.push(`The ${target} starts scrolling as content arrives`);
      }
    }
  }
  await browser.close();
  browser = null;
  report.passed = true;
  console.log(`${report.checks.length} scroll checks passed`);
} catch (error) {
  report.error = error.stack || String(error);
  report.preservedProfile = profile;
  throw error;
} finally {
  if (browser) await browser.close().catch(error => { report.shutdownError = String(error); });
  server.closeAllConnections();
  await new Promise(resolve => server.close(resolve));
  fs.writeFileSync(path.join(reports, 'report.json'), JSON.stringify(report, null, 2) + '\n');
  if (report.passed) fs.rmSync(profile, {recursive: true, force: true});
  console.log('Reports:', reports);
}
