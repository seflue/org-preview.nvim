// Text rules shared with Neovim: what a word is and how headings compare. It
// touches no page, so node tests it.

// What a word is: a run of ASCII letters and digits and of anything beyond
// ASCII outside these blocks, which hold punctuation, symbols and emoji.
// sync.lua splits by the same rule; tests/fixtures/words.json checks both.
const SYMBOLS = '\\u{80}-\\u{bf}\\u{d7}\\u{f7}\\u{2000}-\\u{2bff}\\u{2e00}-\\u{2e7f}\\u{3000}-\\u{303f}\\u{e000}-\\u{f8ff}\\u{fe00}-\\u{fe6f}\\u{ff00}-\\u{ff0f}\\u{ff1a}-\\u{ff20}\\u{1f000}-\\u{1faff}';
const WORD = new RegExp('[^\\0-/:-@[-`{-\\x7f' + SYMBOLS + ']+', 'gu');
// The words of a text, in order, with their place in it.
export const wordsIn = text => [...text.matchAll(WORD)].map(m => ({ word: m[0], at: m.index }));
const fold = s => s.replace(/[A-Z]/g, c => c.toLowerCase());
// The longest leading run of `want` that occurs in words: every index it
// starts at, none when not even the first word occurs.
export const longestRun = (words, want) => {
  const goal = want.map(fold);
  for (let k = goal.length; k > 0; k--) {
    const starts = [];
    for (let j = 0; j + k <= words.length; j++) {
      let i = 0;
      while (i < k && fold(words[j + i].word) === goal[i]) i++;
      if (i === k) starts.push(j);
    }
    if (starts.length) return starts;
  }
  return [];
};
// A heading's text without emphasis markers, for comparing.
export const headingText = s => s.replace(/[*\/_=~+]/g, '').replace(/\s+/g, ' ').trim();
