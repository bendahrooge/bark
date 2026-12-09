#!/usr/bin/env node
// Exercise the native tab detach command used by sidebar drag-out and its menu action.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import {Browser, uiDriver} from './test_chromium_browser.mjs';

const root = path.resolve('test-results/chromium-tab-detach');
fs.mkdirSync(root, {recursive: true});
const reports = fs.mkdtempSync(path.join(root, 'run-'));
const profiles = fs.mkdtempSync(path.join(os.tmpdir(), 'bark-tab-detach-'));
let profile, driver;
const report = {passed: false, checks: []};
let browser;
const visible = state => state.windows.find(window => window.visible && !window.incognito);
const ui = uiDriver({directory: () => driver, browser: () => browser});
const {command, waitFor} = ui;
function launch(name, profileName = 'regular', initialURL = base + '/anchor') {
  profile = path.join(profiles, profileName);
  driver = path.join(profile, '.bark-ui-driver');
  fs.mkdirSync(driver, {recursive: true});
  for (const file of ['request.json', 'response.json']) fs.rmSync(path.join(driver, file), {force: true});
  return new Browser(profile, path.join(reports, name + '.log'), {
    nativeWindow: true, nativeUI: true, loadFixture: false, testDirectory: driver, profileDirectory: null,
    initialURL,
  });
}
async function close() { await browser.close(); browser = null; }
const requests = new Map();
const server = http.createServer((request, response) => {
  requests.set(request.url, (requests.get(request.url) || 0) + 1);
  response.writeHead(200, {'Content-Type': 'text/html', 'Cache-Control': 'no-store'});
  response.end('<title>Detach test</title><link rel="icon" href="data:,"><input id="draft"><body>Detach test</body>');
});
let base;
const windowById = (state, id) => state.windows.find(window => window.windowId === id);
const tabIn = (window, name) => window?.allTabs.find(tab => tab.url === base + '/' + name);
const owner = (state, name) => state.windows.find(window => tabIn(window, name));
// Pins open in another window are listed there, dimmed, but never copied.
const emptyPins = window => window.allTabs.every(tab => !tab.pinned) && window.favorites.every(tab => tab.elsewhere);
async function attachToPage(name) {
  const {targetInfos} = await browser.send('Target.getTargets');
  const target = targetInfos.find(target => target.type === 'page' && target.url === base + '/' + name);
  assert.ok(target, 'Expected a page target for ' + name);
  const {sessionId} = await browser.send('Target.attachToTarget', {targetId: target.targetId, flatten: true});
  return sessionId;
}
async function evaluate(sessionId, expression) {
  const result = await browser.send('Runtime.evaluate', {expression, returnByValue: true}, sessionId);
  assert.ok(!result.exceptionDetails, JSON.stringify(result.exceptionDetails));
  return result.result.value;
}
async function checkDetachDuringSessionRebuild() {
  browser = launch('rebuild-detach', 'rebuild', base + '/partner');
  let state = await waitFor(state => !!owner(state, 'partner')?.activeSpaceId, 'source for session rebuild');
  const source = owner(state, 'partner');
  await browser.send('Target.createTarget', {url: base + '/history'});
  await waitFor(state => windowById(state, source.windowId)?.tabs.some(tab =>
    tab.url === base + '/history' && tab.title === 'Detach test' && !tab.loading), 'load history');
  await evaluate(await attachToPage('history'), "history.pushState({}, '', '/moved')");
  state = await waitFor(state => !!tabIn(windowById(state, source.windowId), 'moved'), 'record navigation');
  const movedId = tabIn(windowById(state, source.windowId), 'moved').id;
  await command('select', {windowId: source.windowId, id: tabIn(source, 'partner').id});
  await command('splitTab', {windowId: source.windowId, id: movedId, text: 'bottom'});
  await waitFor(state => tabIn(windowById(state, source.windowId), 'moved')?.splitLayout === 'stacked', 'source split');

  // Compact the session between creating the empty window and inserting the moved tab.
  await command('testDetachDuringSessionRebuild', {windowId: source.windowId, id: movedId});
  state = await waitFor(state => owner(state, 'moved')?.visible && owner(state, 'moved').windowId !== source.windowId,
    'detach during session rebuild');
  const destination = owner(state, 'moved');
  assert.notEqual(destination.windowGroup, source.windowGroup);
  assert.equal(destination.allTabs.length, 1);
  assert.equal(destination.allTabs[0].sessionWindow, destination.windowId);
  await close();

  browser = launch('rebuild-restore', 'rebuild');
  state = await waitFor(state => owner(state, 'partner')?.visible && owner(state, 'moved')?.visible, 'restore both panes');
  const restored = owner(state, 'moved');
  assert.equal(restored.windowGroup, destination.windowGroup,
    'A session rebuild during detach must preserve the destination window after restart');
  assert.equal(owner(state, 'partner').windowGroup, source.windowGroup);
  assert.notEqual(restored.windowId, owner(state, 'partner').windowId);
  for (const name of ['moved', 'partner']) {
    const matches = state.windows.flatMap(window => window.allTabs).filter(tab => tab.url === base + '/' + name);
    assert.equal(matches.length, 1, name + ' must restore exactly once');
    assert.ok(!matches[0].splitLayout, name + ' must remain unsplit after restart');
  }
  await command('select', {windowId: restored.windowId, id: tabIn(restored, 'moved').id});
  await waitFor(state => windowById(state, restored.windowId)?.tabs.some(tab =>
    tab.active && tab.url === base + '/moved' && !tab.loading), 'activate detached page after restore');
  const history = await browser.send('Page.getNavigationHistory', {}, await attachToPage('moved'));
  assert.deepEqual(history.entries.map(entry => entry.url), [base + '/history', base + '/moved']);
  assert.equal(history.currentIndex, 1);
  await close();
  report.checks.push('A session rebuild during detach preserves the independent window and navigation history on restart');
}
try {
  assert.equal(process.platform, 'darwin');
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  base = `http://127.0.0.1:${server.address().port}`;
  await checkDetachDuringSessionRebuild();
  browser = launch('detach');
  let state = await waitFor(state => !!owner(state, 'anchor')?.activeSpaceId, 'initial window');
  const source = owner(state, 'anchor').windowId;
  const originalGroup = owner(state, 'anchor').windowGroup;
  for (const name of ['keep-pin', 'move-pin', 'last-pin', 'keep-favorite', 'move-favorite', 'move', 'split-a', 'split-b']) {
    await browser.send('Target.createTarget', {url: base + '/' + name});
    await waitFor(state => windowById(state, source)?.tabs.some(tab => tab.url === base + '/' + name && tab.title === 'Detach test' && !tab.loading), 'load ' + name);
  }
  state = await command();
  const id = name => tabIn(windowById(state, source), name).id;
  for (const name of ['keep-pin', 'move-pin', 'last-pin']) await command('pin', {windowId: source, id: id(name)});
  for (const name of ['keep-favorite', 'move-favorite']) {
    await command('moveTab', {windowId: source, id: id(name), metadata: {zone: 'favorites', before: ''}});
  }
  const movingId = id('move');
  const sessionId = await attachToPage('move');
  await browser.send('Page.enable', {}, sessionId);
  await evaluate(sessionId, "window.moveMarker = 'live page'; document.querySelector('#draft').value = 'unsaved text'; history.pushState({marker: 42}, '', '/live-state')");
  const historyBefore = await browser.send('Page.getNavigationHistory', {}, sessionId);
  const loadsBefore = requests.get('/move');
  await command('select', {windowId: source, id: movingId});
  await command('detachTab', {windowId: source, id: movingId, metadata: {screenX: '400', screenY: '500'}});
  state = await waitFor(state => owner(state, 'live-state')?.windowId !== source &&
    owner(state, 'live-state')?.visible, 'detached live tab');
  const detached = owner(state, 'live-state');
  assert.equal(detached.allTabs.length, 1);
  assert.equal(detached.allTabs[0].id, movingId);
  assert.equal(detached.allTabs[0].sessionWindow, detached.windowId);
  assert.ok(emptyPins(detached));
  assert.equal(detached.profile, windowById(state, source).profile);
  assert.equal(detached.activeSpaceId, windowById(state, source).activeSpaceId);
  assert.notEqual(detached.windowGroup, originalGroup);
  assert.ok(!windowById(state, source).allTabs.some(tab => tab.id === movingId));
  assert.deepEqual(await evaluate(sessionId, '[window.moveMarker, document.querySelector("#draft").value, history.state.marker]'),
    ['live page', 'unsaved text', 42]);
  const historyAfter = await browser.send('Page.getNavigationHistory', {}, sessionId);
  assert.deepEqual(historyAfter, historyBefore);
  assert.equal(requests.get('/move'), loadsBefore, 'Moving the live tab must not reload it');
  assert.equal(requests.get('/live-state') || 0, 0);
  report.checks.push('Drag-out moves the same live tab, draft, JS state and history into an independent unpinned window');
  assert.ok(tabIn(windowById(state, source), 'keep-pin').pinned);
  assert.ok(windowById(state, source).favorites.some(tab => tab.url === base + '/keep-favorite'));
  report.checks.push('The source retains its other pinned tabs and Favorites');

  await command('detachTab', {windowId: source, id: id('move-pin')});
  state = await waitFor(state => !!owner(state, 'move-pin') && owner(state, 'move-pin').windowId !== source, 'detached pin');
  const pinnedDestination = owner(state, 'move-pin');
  assert.equal(pinnedDestination.allTabs.length, 1);
  assert.ok(emptyPins(pinnedDestination));
  assert.ok(tabIn(windowById(state, source), 'keep-pin').pinned);
  report.checks.push('Dragging a pinned tab out converts only that tab to an ordinary tab');

  // A dragged-out window is blank: it lists none of the profile's pins or
  // Favorites, only the tab dragged into it.
  const listed = (window, name, list = 'tabs') => window[list].find(tab => tab.url === base + '/' + name);
  const blank = window => window.blankWindow === true && window.tabs.every(tab => !tab.pinned && !tab.elsewhere) &&
    window.favorites.length === 0;
  state = await waitFor(state => blank(windowById(state, pinnedDestination.windowId)) &&
    windowById(state, pinnedDestination.windowId).tabs.length === 1, 'blank dragged-out window');
  assert.ok(blank(windowById(state, detached.windowId)), 'The first dragged-out window is blank too');
  assert.equal(windowById(state, source).blankWindow, false);
  report.checks.push('Dragging a tab out opens a blank window that shares the profile but lists no pins or Favorites');

  // File > New Blank Window opens the same kind of window on a new tab.
  const before = new Set(state.windows.map(window => window.windowId));
  await command('newBlankWindow', {windowId: source});
  state = await waitFor(state => state.windows.some(window => !before.has(window.windowId) && window.visible &&
    window.allTabs.length === 1 && blank(window)), 'new blank window');
  const fresh = state.windows.find(window => !before.has(window.windowId));
  assert.equal(fresh.profile, windowById(state, source).profile);
  assert.equal(fresh.activeSpaceId, windowById(state, source).activeSpaceId);
  await command('testCloseWindow', {windowId: fresh.windowId});
  await waitFor(state => !windowById(state, fresh.windowId), 'close new blank window');
  report.checks.push('New Blank Window opens a window of the same profile and space with no pins or Favorites');

  await command('testNewSharedWindow', {windowId: source});
  state = await waitFor(state => state.windows.some(window => !before.has(window.windowId) &&
    window.visible && window.blankWindow === false), 'ordinary second window');
  const shared = state.windows.find(window => !before.has(window.windowId) && window.blankWindow === false);

  // An ordinary second window lists the space's pins and Favorites that live
  // in the source; choosing one moves the same live tab across.
  state = await waitFor(state => listed(windowById(state, shared.windowId), 'keep-pin')?.elsewhere === source &&
    listed(windowById(state, shared.windowId), 'keep-favorite', 'favorites')?.elsewhere === source, 'pins listed in new window');
  assert.equal(listed(windowById(state, shared.windowId), 'keep-pin').pinned, true);
  const keepPin = id('keep-pin');
  // Every window lists the pins in one order, whichever window holds each.
  const pinOrder = window => window.tabs.filter(tab => tab.pinned).map(tab => tab.url.slice(base.length + 1));
  const sameOrder = state => [source, shared.windowId].every(window =>
    pinOrder(windowById(state, window)).join() === 'keep-pin,last-pin');
  assert.ok(sameOrder(state), 'A new window lists the pins in the source order');
  const pinLoads = requests.get('/keep-pin');
  await command('claimTab', {windowId: shared.windowId, id: keepPin, metadata: {window: String(source)}});
  state = await waitFor(state => owner(state, 'keep-pin')?.windowId === shared.windowId &&
    listed(windowById(state, source), 'keep-pin')?.elsewhere === shared.windowId, 'claimed pin');
  assert.equal(tabIn(windowById(state, shared.windowId), 'keep-pin').id, keepPin, 'The same live tab moves');
  assert.ok(tabIn(windowById(state, shared.windowId), 'keep-pin').pinned);
  assert.ok(listed(windowById(state, shared.windowId), 'keep-pin').active);
  assert.equal(requests.get('/keep-pin'), pinLoads, 'Moving the pin must not reload it');
  assert.ok(sameOrder(state), 'Moving a pin to another window keeps the pin order in both');
  // Only a page the other window is showing is dimmed.
  assert.equal(listed(windowById(state, source), 'keep-pin').elsewhereViewed, true,
    'The pin the other window shows is dimmed');
  assert.equal(listed(windowById(state, shared.windowId), 'keep-favorite', 'favorites').elsewhereViewed,
    !!tabIn(windowById(state, source), 'keep-favorite')?.active, 'A Favorite is dimmed only while its window shows it');
  report.checks.push('Pins and Favorites in another window are dimmed only while that window shows them');
  await command('claimTab', {windowId: source, id: keepPin, metadata: {window: String(shared.windowId)}});
  state = await waitFor(state => owner(state, 'keep-pin')?.windowId === source &&
    !listed(windowById(state, source), 'keep-pin')?.elsewhere, 'pin returned to source');
  await waitFor(sameOrder, 'pin order after the pin returns');
  assert.deepEqual(windowById(ui.latest, source).allTabs.filter(tab => tab.pinned && tab.url.endsWith('-pin'))
    .map(tab => tab.url.slice(base.length + 1)), ['keep-pin', 'last-pin'], 'A returning pin takes its place in the tab strip');
  // Dropping a pin before one that is open in another window reorders both.
  await command('claimTab', {windowId: shared.windowId, id: keepPin, metadata: {window: String(source)}});
  await waitFor(state => owner(state, 'keep-pin')?.windowId === shared.windowId && sameOrder(state), 'claim before reorder');
  const reordered = state => [source, shared.windowId].every(window =>
    pinOrder(windowById(state, window)).join() === 'last-pin,keep-pin');
  await command('moveTab', {windowId: source, id: id('last-pin'), metadata: {zone: 'pinned', before: String(keepPin)}});
  await waitFor(reordered, 'reorder across windows');
  await command('claimTab', {windowId: source, id: keepPin, metadata: {window: String(shared.windowId)}});
  await waitFor(state => owner(state, 'keep-pin')?.windowId === source && reordered(state), 'order kept after reorder and return');
  report.checks.push('Windows of a profile list its pins in one shared order, kept when a pin moves between them');
  report.checks.push('Another window lists the space’s pins and Favorites dimmed; choosing one moves that live tab there without reloading');

  await command('detachTab', {windowId: source, id: id('move-favorite')});
  state = await waitFor(state => !!owner(state, 'move-favorite') && owner(state, 'move-favorite').windowId !== source, 'detached Favorite');
  assert.equal(owner(state, 'move-favorite').tabs.filter(tab => !tab.elsewhere).length, 1);
  assert.ok(emptyPins(owner(state, 'move-favorite')));
  assert.ok(windowById(state, source).favorites.some(tab => tab.url === base + '/keep-favorite'));
  report.checks.push('Dragging a Favorite out makes it an ordinary tab without copying other Favorites');

  await command('select', {windowId: source, id: id('split-a')});
  await command('splitTab', {windowId: source, id: id('split-b'), text: 'bottom'});
  await waitFor(state => tabIn(windowById(state, source), 'split-b')?.splitLayout === 'stacked', 'source split');
  await command('detachTab', {windowId: source, id: id('split-b')});
  state = await waitFor(state => !!owner(state, 'split-b') && owner(state, 'split-b').windowId !== source, 'detached split half');
  assert.equal(owner(state, 'split-b').allTabs.length, 1);
  assert.ok(!tabIn(windowById(state, source), 'split-a').splitLayout);
  assert.ok(!tabIn(owner(state, 'split-b'), 'split-b').splitLayout);
  assert.ok(emptyPins(owner(state, 'split-b')));
  report.checks.push('Dragging one split pane moves only that tab and leaves its partner in the source');

  await command('detachTab', {windowId: detached.windowId, id: movingId});
  state = await waitFor(state => !!owner(state, 'live-state') && owner(state, 'live-state').windowId !== detached.windowId, 'last tab detached');
  const kept = windowById(state, detached.windowId);
  assert.ok(kept.visible && kept.allTabs.length === 1 && kept.allTabs[0].url === 'about:blank');
  assert.ok(emptyPins(kept) && emptyPins(owner(state, 'live-state')));
  const movedGroup = owner(state, 'live-state').windowGroup;
  report.checks.push('Dragging the last open tab leaves a blank source workspace and does not copy pins');

  // Pins and Favorites living in a window that closes move to one that stays.
  const keepFavorite = id('keep-favorite');
  await command('claimTab', {windowId: shared.windowId, id: keepPin, metadata: {window: String(source)}});
  await command('claimTab', {windowId: shared.windowId, id: keepFavorite, metadata: {window: String(source)}});
  await waitFor(state => owner(state, 'keep-pin')?.windowId === shared.windowId &&
    owner(state, 'keep-favorite')?.windowId === shared.windowId, 'pin and Favorite in the window to close');
  const handoverLoads = [requests.get('/keep-pin'), requests.get('/keep-favorite')];
  await command('testCloseWindow', {windowId: shared.windowId});
  await waitFor(state => !windowById(state, shared.windowId), 'close detached window');
  state = await waitFor(state => owner(state, 'keep-pin')?.windowId === source &&
    owner(state, 'keep-favorite')?.windowId === source, 'pin and Favorite handed to the open window');
  assert.ok(windowById(state, source)?.visible);
  assert.equal(tabIn(windowById(state, source), 'keep-pin').id, keepPin, 'The same live pin moves');
  assert.equal(tabIn(windowById(state, source), 'keep-favorite').id, keepFavorite, 'The same live Favorite moves');
  assert.ok(tabIn(windowById(state, source), 'keep-pin').pinned);
  assert.ok(windowById(state, source).favorites.some(tab => tab.url === base + '/keep-favorite' && !tab.elsewhere));
  assert.deepEqual([requests.get('/keep-pin'), requests.get('/keep-favorite')], handoverLoads, 'Handing over must not reload');
  await waitFor(state => pinOrder(windowById(state, source)).join() === 'last-pin,keep-pin', 'pin order after the handover');
  report.checks.push('Closing a window hands its pins and Favorites to the open window instead of closing them');

  const independentGroups = Object.fromEntries(['live-state', 'move-favorite', 'split-b']
    .map(name => [name, owner(ui.latest, name).windowGroup]));
  assert.equal(new Set([originalGroup, detached.windowGroup, ...Object.values(independentGroups)]).size, 5);
  report.beforeRestart = ui.latest.windows.map(window => ({windowId: window.windowId,
    group: window.windowGroup, urls: window.allTabs.map(tab => tab.url)}));
  await close();
  browser = launch('restore');
  state = await waitFor(state => owner(state, 'keep-pin')?.visible &&
    Object.keys(independentGroups).every(name => owner(state, name)?.visible), 'restore independent windows');
  for (const [name, group] of Object.entries(independentGroups)) {
    assert.equal(owner(state, name).windowGroup, group, name + ' must keep its independent window group');
    assert.ok(emptyPins(owner(state, name)));
    assert.ok(blank(owner(state, name)), name + ' must restore as a blank window');
  }
  assert.equal(owner(state, 'live-state').windowGroup, movedGroup);
  assert.equal(owner(state, 'keep-pin').windowGroup, originalGroup);
  assert.equal(owner(state, 'keep-pin').blankWindow, false);
  assert.notEqual(owner(state, 'live-state').windowId, owner(state, 'keep-pin').windowId);
  assert.ok(emptyPins(owner(state, 'live-state')));
  assert.ok(tabIn(owner(state, 'keep-pin'), 'keep-pin').pinned);
  report.checks.push('Independent windows and their separate pinned-tab lists survive restart');
  await close();
  report.passed = true;
  console.log(`${report.checks.length} focused tab-detach checks passed`);
} catch (error) {
  report.error = error.stack || String(error);
  report.lastState = ui.latest;
  report.preservedProfile = profile;
  console.error(error);
  process.exitCode = 1;
} finally {
  if (browser) await browser.close().catch(error => { report.shutdownError = String(error); });
  server.closeAllConnections();
  await new Promise(resolve => server.close(resolve));
  fs.writeFileSync(path.join(reports, 'report.json'), JSON.stringify(report, null, 2) + '\n');
  if (report.passed) fs.rmSync(profiles, {recursive: true, force: true});
  console.log('Reports:', reports);
}
