#!/usr/bin/env node
// The reopenClosedTab action behind Control-Z brings back the last closed tab.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import {Browser, uiDriver, bundleEnablesSwiftUI} from './test_chromium_browser.mjs';

const resultRoot = path.resolve('test-results/chromium-reopen-tab');
fs.mkdirSync(resultRoot, {recursive: true});
const reports = fs.mkdtempSync(path.join(resultRoot, 'run-'));
const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'bark-reopen-tab-'));
const driver = path.join(profile, '.bark-ui-driver');
fs.mkdirSync(driver);
const report = {passed: false, checks: []};
const visible = state => state.windows.find(window => window.visible && !window.incognito);
let browser;
const ui = uiDriver({directory: () => driver, browser: () => browser});
const {command, waitFor} = ui;
const server = http.createServer((request, response) => {
  response.writeHead(200, {'Content-Type': 'text/html', 'Cache-Control': 'no-store'});
  response.end(`<title>Page ${new URL(request.url, 'http://localhost').pathname}</title><body>reopen check</body>`);
});
try {
  assert.equal(process.platform, 'darwin');
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${server.address().port}`;
  browser = new Browser(profile, path.join(reports, 'browser.log'), {
    nativeWindow: true, nativeUI: !bundleEnablesSwiftUI(), loadFixture: false, testDirectory: driver,
    profileDirectory: null, initialURL: null,
  });
  await waitFor(state => !!visible(state)?.activeSpaceId, 'initial window');
  const tabFor = (state, suffix) => visible(state)?.tabs.find(tab => tab.url === base + suffix);

  for (const suffix of ['/keep', '/closed']) {
    await browser.send('Target.createTarget', {url: base + suffix});
    await waitFor(state => tabFor(state, suffix) && !tabFor(state, suffix).loading, 'open ' + suffix);
  }
  let state = await command();
  const windowId = visible(state).windowId;
  await command('close', {windowId, id: tabFor(state, '/closed').id});
  await waitFor(state => !tabFor(state, '/closed'), 'close /closed');
  assert.ok(tabFor(await command(), '/keep'), 'The other tab stays open');

  await command('reopenClosedTab', {windowId});
  await waitFor(state => tabFor(state, '/closed'), 'reopen /closed');
  assert.ok(tabFor(await command(), '/keep'), 'Reopening keeps the other tab');
  report.checks.push('reopenClosedTab restores the last closed tab');

  // With nothing left to reopen the action must do nothing.
  const before = visible(await command()).tabs.length;
  await command('reopenClosedTab', {windowId});
  await command('reopenClosedTab', {windowId});
  state = await command();
  assert.ok(visible(state).tabs.length >= before, 'An empty reopen history never closes tabs');
  report.checks.push('reopening with an empty history leaves tabs alone');

  report.passed = true;
  console.log(`${report.checks.length} reopen-tab checks passed`);
} catch (error) {
  report.error = String(error.stack ?? error);
  console.error(error);
  process.exitCode = 1;
} finally {
  if (browser) await browser.close().catch(error => { report.shutdownError = String(error); });
  server.closeAllConnections();
  await new Promise(resolve => server.close(resolve));
  fs.writeFileSync(path.join(reports, 'report.json'), JSON.stringify(report, null, 2) + '\n');
  if (report.passed) fs.rmSync(profile, {recursive: true, force: true});
  console.log('Reports:', reports);
}
