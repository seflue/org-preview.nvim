import test from 'node:test';
import assert from 'node:assert/strict';
import { headingText, longestRun, wordsIn } from '../../assets/client/words.js';

const runs = (text, want) => longestRun(wordsIn(text), want);

test('words are runs of letters and digits, with their place in the text', () => {
  assert.deepEqual(wordsIn('Über foo_bar, 3x'), [
    { word: 'Über', at: 0 }, { word: 'foo', at: 5 }, { word: 'bar', at: 9 }, { word: '3x', at: 14 },
  ]);
});

test('a run is found whatever the ASCII case', () => {
  assert.deepEqual(runs('one Two three', ['two', 'THREE']), [1]);
  // Only ASCII folds, as on the Lua side.
  assert.deepEqual(runs('Über', ['über']), []);
});

test('every place of the longest leading run counts', () => {
  assert.deepEqual(runs('a b x a b y', ['a', 'b', 'c']), [0, 3]);
  assert.deepEqual(runs('a b x a b c', ['a', 'b', 'c']), [3]);
  assert.deepEqual(runs('x y', ['a', 'y']), []);
});

test('heading text leaves out emphasis markers and folds white space', () => {
  assert.equal(headingText('  A *bold*  =code= \n heading '), 'A bold code heading');
});
