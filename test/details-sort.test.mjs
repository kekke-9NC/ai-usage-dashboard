import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import test from 'node:test';

const html = readFileSync(new URL('../public/index.html', import.meta.url), 'utf8');
const start = html.indexOf('// BEGIN DETAILS TABLE SORT COMPARATOR');
const end = html.indexOf('// END DETAILS TABLE SORT COMPARATOR', start);
assert.ok(start >= 0 && end > start, 'details sort comparator block exists');
const context = {};
vm.runInNewContext(`${html.slice(start, end)}\nthis.sortDetailRows = sortDetailRows;`, context);
const tpsStart = html.indexOf('function hasMeasuredTps(row)');
const tpsEnd = html.indexOf('function displayWorkspace', tpsStart);
const tpsContext = {};
vm.runInNewContext(`${html.slice(tpsStart, tpsEnd)}\nthis.hasMeasuredTps = hasMeasuredTps;`, tpsContext);
const sortDetailRows = context.sortDetailRows;
const hasMeasuredTps = tpsContext.hasMeasuredTps;

test('sortable values keep missing data last in both directions and retain numeric zero', () => {
  const rows = [
    { value: 0, name: 'zero' },
    { value: null, name: 'null' },
    { value: '--', name: 'placeholder' },
    { value: 3, name: 'three' },
    { value: Number.NaN, name: 'nan' }
  ];
  assert.deepEqual(sortDetailRows(rows, { key: 'value', direction: 'asc' }).map(row => row.name),
    ['zero', 'three', 'null', 'placeholder', 'nan']);
  assert.deepEqual(sortDetailRows(rows, { key: 'value', direction: 'desc' }).map(row => row.name),
    ['three', 'zero', 'null', 'placeholder', 'nan']);
});

test('unmeasured speed remains last and model speed ties use peak in the active direction', () => {
  const rows = [
    { name: 'measured-zero', avg: 0, peak: 1, cost: 1 },
    { name: 'unmeasured', avg: null, peak: null, cost: 100 },
    { name: 'peak-two', avg: 8, peak: 2, cost: 1 },
    { name: 'peak-five', avg: 8, peak: 5, cost: 2 }
  ];
  const ties = [{ key: 'peak', direction: 'desc' }, { key: 'cost', direction: 'desc' }, { key: 'name', direction: 'asc', text: true }];
  assert.deepEqual(sortDetailRows(rows, { key: 'avg', direction: 'desc', ties }).map(row => row.name),
    ['peak-five', 'peak-two', 'measured-zero', 'unmeasured']);
  assert.deepEqual(sortDetailRows(rows, { key: 'avg', direction: 'asc', ties: [{ key: 'peak', direction: 'asc', speed: true }] }).map(row => row.name),
    ['measured-zero', 'peak-two', 'peak-five', 'unmeasured']);
});

test('text keys compare as text while numeric keys compare as numbers', () => {
  const rows = [{ value: '2' }, { value: '10' }];
  assert.deepEqual(sortDetailRows(rows, { key: 'value', direction: 'asc' }).map(row => row.value), ['2', '10']);
  assert.deepEqual(sortDetailRows(rows, { key: 'value', direction: 'asc', text: true }).map(row => row.value), ['10', '2']);
});

test('ties remain stable after explicit fixed tie breakers', () => {
  const rows = [
    { name: 'z', cost: 2, value: 5 },
    { name: 'b', cost: 2, value: 5 },
    { name: 'a', cost: 1, value: 5 }
  ];
  assert.deepEqual(sortDetailRows(rows, {
    key: 'value', direction: 'desc',
    ties: [{ key: 'cost', direction: 'desc' }, { key: 'name', direction: 'asc', text: true }]
  }).map(row => row.name), ['b', 'z', 'a']);
  assert.deepEqual(sortDetailRows(rows, { key: 'value', direction: 'desc' }).map(row => row.name), ['z', 'b', 'a']);
});


test('invalid numeric strings and infinities sort as missing; lexical text stays lexical', () => {
  const rows = [
    { value: 2, label: 'b' }, { value: 'not-a-number', label: 'A' },
    { value: Infinity, label: 'a' }, { value: '--', label: '10' }, { value: 10, label: '2' }
  ];
  assert.deepEqual(sortDetailRows(rows, { key: 'value', direction: 'asc' }).map(row => row.value), [2, 10, 'not-a-number', Infinity, '--']);
  assert.deepEqual(sortDetailRows(rows, { key: 'label', direction: 'asc', text: true }).map(row => row.label), ['10', '2', 'A', 'a', 'b']);
});

test('text comparison uses locale ordering with case-insensitive ties', () => {
  const rows = [{ label: 'z' }, { label: 'a' }, { label: 'A' }, { label: 'ä' }];
  assert.deepEqual(sortDetailRows(rows, { key: 'label', direction: 'asc', text: true }).map(row => row.label), ['a', 'A', 'ä', 'z']);
});

test('session timestamp tie breaker stays newest first under either primary direction', () => {
  const rows = [
    { title: 'same', time: Date.parse('2026-01-01'), identity: 'z' },
    { title: 'same', time: Date.parse('2026-01-03'), identity: 'a' },
    { title: 'same', time: Date.parse('2026-01-02'), identity: 'b' },
    { title: 'same', time: NaN, identity: 'm' }
  ];
  const ties = [{ key: 'time', direction: 'desc' }, { key: 'identity', direction: 'asc', text: true }];
  for (const direction of ['asc', 'desc']) {
    assert.deepEqual(sortDetailRows(rows, { key: 'title', direction, text: true, ties }).map(row => row.identity), ['a', 'b', 'z', 'm']);
  }
});

test('legacy average speed is measured when positive without timedTurns; zero requires measurement', () => {
  assert.equal(hasMeasuredTps({ avgTps: 1.2 }), true);
  assert.equal(hasMeasuredTps({ avgTps: 0 }), false);
  assert.equal(hasMeasuredTps({ avgTps: 0, timedTurns: 1 }), true);
  for (const avgTps of [null, undefined, NaN, '--']) assert.equal(hasMeasuredTps({ avgTps, timedTurns: 2 }), false);
  assert.equal(hasMeasuredTps({ avgTps: -1, timedTurns: 2 }), false);
});

test('tier sorting keeps fixed cost, displayed model name, and stable key tie breakers', () => {
  assert.match(html, /table === 'tier'[\s\S]*?\{ key: '__cost', direction: 'desc' \}, \{ key: '__name', direction: 'asc', text: true \}, \{ key: '__stable', direction: 'asc', text: true \}/);
});


test('dynamic tier sort waits for an explicit dataset before restoring the saved key', () => {
  const start = html.indexOf('    function currentSort(table, dataset) {');
  const end = html.indexOf('    function compareSortRows', start);
  assert.ok(start >= 0 && end > start, 'currentSort function exists');
  const context = {
    detailSorts: { tier: { key: 'tier:dynamic-model', direction: 'asc' } },
    SORT_DEFAULTS: { tier: ['totalCost', 'desc'] },
    getFilteredTierDataset() { throw new Error('startup must not read tier module state'); }
  };
  vm.runInNewContext(`${html.slice(start, end)}\nthis.currentSort = currentSort;`, context);

  const readSort = (...args) => JSON.parse(JSON.stringify(context.currentSort(...args)));
  assert.deepEqual(readSort('tier'), { key: 'totalCost', direction: 'desc' });
  assert.deepEqual(readSort('tier', { availableTiers: [] }), { key: 'totalCost', direction: 'desc' });
  assert.deepEqual(readSort('tier', { availableTiers: [{ key: 'dynamic-model' }] }),
    { key: 'tier:dynamic-model', direction: 'asc' });
  assert.deepEqual(JSON.parse(JSON.stringify(context.detailSorts.tier)), { key: 'tier:dynamic-model', direction: 'asc' });
});
