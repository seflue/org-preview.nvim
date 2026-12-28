import test from 'node:test';
import assert from 'node:assert/strict';
import {
  boardLabel, moveTarget, nearestBoard, rememberBoard, stepTarget, stepsOf,
} from '../../assets/client/boards.js';

// Root with two layers and a scenario; the layer "one" has two steps and a
// child of its own.
const boards = [
  { path: 'index', name: null, parent: null },
  { path: 'one/index', name: 'one', parent: 'index', kind: 'layer' },
  { path: 'one/s1', name: 's1', parent: 'one/index', kind: 'step' },
  { path: 'one/s2', name: 's2', parent: 'one/index', kind: 'step' },
  { path: 'one/deep', name: 'deep', parent: 'one/index', kind: 'layer' },
  { path: 'two', name: 'two', parent: 'index', kind: 'layer' },
  { path: 'night', name: 'night', parent: 'index', kind: 'scenario' },
];
const move = (path, to, seen) => moveTarget(boards, path, to, seen);

test('a board gone from the source falls back to its nearest ancestor', () => {
  assert.equal(nearestBoard(boards, 'one/deep'), 'one/deep');
  assert.equal(nearestBoard(boards, 'one/gone'), 'one/index');
  assert.equal(nearestBoard(boards, 'gone/deeper'), 'index');
  assert.equal(nearestBoard(boards, undefined), 'index');
});

test('steps count from their parent and do not wrap', () => {
  assert.equal(stepsOf(boards, 'one/index').at, 0);
  assert.equal(stepsOf(boards, 'one/s2').at, 2);
  assert.equal(stepTarget(boards, 'one/index', 1), 'one/s1');
  assert.equal(stepTarget(boards, 'one/s1', -1), 'one/index');
  assert.equal(stepTarget(boards, 'one/s2', 1), null);
  assert.equal(stepTarget(boards, 'two', 1), null);
});

test('up and down change the level, from a step like from its board', () => {
  assert.equal(move('two', 'up'), 'index');
  assert.equal(move('one/s1', 'up'), 'index');
  assert.equal(move('one/s1', 'down'), 'one/deep');
  assert.equal(move('index', 'up'), null);
  assert.equal(move('two', 'down'), null);
});

test('next and previous walk the siblings and stop at the ends', () => {
  assert.equal(move('one/index', 'next'), 'two');
  assert.equal(move('two', 'next'), 'night');
  assert.equal(move('night', 'next'), null);
  assert.equal(move('one/index', 'prev'), null);
  assert.equal(move('index', 'next'), null);
});

test('stepNext and stepPrev walk the steps', () => {
  assert.equal(move('one/index', 'stepNext'), 'one/s1');
  assert.equal(move('one/s1', 'stepPrev'), 'one/index');
});

test('down goes back to the child shown last', () => {
  const seen = new Map();
  assert.equal(move('index', 'down', seen), 'one/index');
  rememberBoard(seen, boards, 'two');
  assert.equal(move('index', 'down', seen), 'two');
  // A step stands for its board.
  rememberBoard(seen, boards, 'one/s2');
  assert.equal(move('index', 'down', seen), 'one/index');
});

test('a scenario carries a mark, the top level a sign', () => {
  assert.deepEqual(boards.map(boardLabel), ['⌂', 'one', 's1', 's2', 'deep', 'two', '◇ night']);
});
