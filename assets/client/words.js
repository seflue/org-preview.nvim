// Text rules shared with Neovim: what a word is and how headings compare. It
// touches no page, so node tests it.

// The words of a text, in order, with their place in it. Words split as
// sync.lua splits them.
export const wordsIn = text =>
  [...text.matchAll(/[\p{L}\p{N}]+/gu)].map(m => ({ word: m[0], at: m.index }));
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
