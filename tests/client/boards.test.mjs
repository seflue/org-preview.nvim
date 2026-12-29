import test from 'node:test';
import assert from 'node:assert/strict';
import { boardLabel, boardTree } from '../../assets/client/boards.js';

// Root with two layers and a scenario; the layer "one" has two steps and a
// child of its own. The paths are the files d2 writes for it.
const list = [
  { id: '/', path: 'index' },
  { id: 'one', path: 'layers/one/index', name: 'one', parent: '/', kind: 'layer' },
  { id: 'one/s1', path: 'layers/one/steps/s1', name: 's1', parent: 'one', kind: 'step' },
  { id: 'one/s2', path: 'layers/one/steps/s2', name: 's2', parent: 'one', kind: 'step' },
  { id: 'one/deep', path: 'layers/one/layers/deep', name: 'deep', parent: 'one', kind: 'layer' },
  { id: 'two', path: 'layers/two', name: 'two', parent: '/', kind: 'layer' },
  { id: 'night', path: 'scenarios/night', name: 'night', parent: '/', kind: 'scenario' },
];
const tree = boardTree(list);
const ids = boards => boards.map(b => b.id);

test('a board is found by the file a link points to', () => {
  assert.equal(tree.idOf('layers/one/index'), 'one');
  assert.equal(tree.idOf('index'), '/');
  assert.equal(tree.idOf('one'), undefined);
});

test('a step or scenario also shows the board it builds on, a layer does not', () => {
  assert.equal(tree.shows('one/s2', 'one'), true);
  assert.equal(tree.shows('night', '/'), true);
  assert.equal(tree.shows('one', '/'), false);
  assert.equal(tree.shows('/', 'night'), false);
});

test('a board gone from the source falls back to its nearest ancestor', () => {
  assert.equal(tree.nearest('one/deep'), 'one/deep');
  assert.equal(tree.nearest('one/gone'), 'one');
  assert.equal(tree.nearest('gone/deeper'), '/');
  assert.equal(tree.nearest(undefined), '/');
});

test('a source that only declares layers has no top board', () => {
  const rootless = boardTree([]);
  assert.equal(rootless.get(rootless.nearest(undefined)), undefined);
});

test('the place of a board: the way down to it and its steps', () => {
  const { chain, level, steps, step } = tree.at('one/deep');
  assert.deepEqual(ids(chain), ['/', 'one', 'one/deep']);
  assert.equal(level.id, 'one/deep');
  assert.deepEqual([steps, step], [[], 0]);
});

test('a step stands for the board it steps', () => {
  const { chain, level, steps, step } = tree.at('one/s2');
  assert.deepEqual(ids(chain), ['/', 'one']);
  assert.equal(level.id, 'one');
  assert.deepEqual(ids(steps), ['one/s1', 'one/s2']);
  assert.equal(step, 2);
  assert.equal(tree.at('one').step, 0);
});

test('children are layers and scenarios, not steps', () => {
  assert.deepEqual(ids(tree.childrenOf('/')), ['one', 'two', 'night']);
  assert.deepEqual(ids(tree.childrenOf('one')), ['one/deep']);
});

test('up and down change the level, from a step like from its board', () => {
  assert.equal(tree.move('two', 'up'), '/');
  assert.equal(tree.move('one/s1', 'up'), '/');
  assert.equal(tree.move('one/s1', 'down'), 'one/deep');
  assert.equal(tree.move('/', 'up'), null);
  assert.equal(tree.move('two', 'down'), null);
});

test('next and previous walk the siblings and stop at the ends', () => {
  assert.equal(tree.move('one', 'next'), 'two');
  assert.equal(tree.move('two', 'next'), 'night');
  assert.equal(tree.move('night', 'next'), null);
  assert.equal(tree.move('one', 'prev'), null);
  assert.equal(tree.move('/', 'next'), null);
});

test('stepNext and stepPrev walk from the start through the steps', () => {
  assert.equal(tree.move('one', 'stepNext'), 'one/s1');
  assert.equal(tree.move('one/s1', 'stepNext'), 'one/s2');
  assert.equal(tree.move('one/s1', 'stepPrev'), 'one');
  assert.equal(tree.move('one', 'stepPrev'), null);
  assert.equal(tree.move('one/s2', 'stepNext'), null);
  assert.equal(tree.move('two', 'stepNext'), null);
});

test('down goes back to the child shown last', () => {
  const seen = new Map();
  assert.equal(tree.move('/', 'down', seen), 'one');
  tree.remember(seen, 'two');
  assert.equal(tree.move('/', 'down', seen), 'two');
  tree.remember(seen, 'one/s2');
  assert.equal(tree.move('/', 'down', seen), 'one');
  // The child shown last is gone.
  seen.set('/', 'gone');
  assert.equal(tree.move('/', 'down', seen), 'one');
});

test('the steps of the whole diagram, one list per start', () => {
  assert.deepEqual(tree.stepRuns().map(ids), [['one/s1', 'one/s2']]);
});

test('a scenario carries a mark, the top level a sign', () => {
  assert.deepEqual(list.map(boardLabel), ['⌂', 'one', 's1', 's2', 'deep', 'two', '◇ night']);
});
