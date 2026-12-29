import test from 'node:test';
import assert from 'node:assert/strict';
import { findParts } from '../../assets/client/shapes.js';

// Ids as d2 0.9 writes them.
const ids = ['house', 'house.kitchen', 'house."odd.name"', 'guest', 'q r', '',
  'house.(kitchen -> stove)[0]', '(guest -> house.kitchen)[0]', '(guest -> house.kitchen)[1]', '(q r <- table)[0]'];
const found = (...parts) => findParts(ids, parts).map(i => ids[i]);

test('a path finds its shape, whatever the case or the quotes', () => {
  assert.deepEqual(found({ path: ['House', 'kitchen'] }), ['house.kitchen']);
  assert.deepEqual(found({ path: ['house', 'odd.name'] }), ['house."odd.name"']);
});

test('a property stands for the shape that has it', () => {
  assert.deepEqual(found({ path: ['house', 'kitchen', 'style', 'fill'] }), ['house.kitchen']);
  assert.deepEqual(found({ path: ['direction'] }), []);
});

test('a connection is found by its ends, with all between the same two', () => {
  assert.deepEqual(found({ from: ['house', 'kitchen'], to: ['house', 'stove'] }), ['house.(kitchen -> stove)[0]']);
  assert.deepEqual(found({ from: ['guest'], to: ['house', 'kitchen'] }),
    ['(guest -> house.kitchen)[0]', '(guest -> house.kitchen)[1]']);
  assert.deepEqual(found({ from: ['house', 'kitchen'], to: ['guest'] }), []);
});

test('a message in a group of a sequence diagram has no group in its id', () => {
  assert.deepEqual(found({ from: ['group', 'sub', 'q r'], to: ['group', 'sub', 'table'] }), ['(q r <- table)[0]']);
  assert.deepEqual(found({ from: ['one', 'q r'], to: ['two', 'table'] }), []);
});

test('a connection to a table column is drawn to the table', () => {
  assert.deepEqual(found({ from: ['q r'], to: ['table', 'id'] }), ['(q r <- table)[0]']);
});
