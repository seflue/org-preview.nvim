// The board tree of a d2 diagram: where a board stands among the others and
// where a move leads. It touches no page, so node tests it. A board is
// { path, name, parent, kind } as d2.lua lists it.

// A board gone from the source falls back to its nearest ancestor still
// there, else Root. Board paths are file paths: a board with children is
// <name>/index, one without is <name>.
export const nearestBoard = (boards, path) => {
  const have = new Set(boards.map(b => b.path));
  const segs = (path || '').split('/').filter(s => s && s !== 'index');
  for (let n = segs.length; n > 0; n--) {
    const p = segs.slice(0, n).join('/');
    if (have.has(p + '/index')) return p + '/index';
    if (have.has(p)) return p;
  }
  return 'index';
};
// The steps a board walks with: its own, or its siblings when it is a
// step. at is its place among them, 0 for their parent (before step 1).
export const stepsOf = (boards, path) => {
  const cur = boards.find(b => b.path === path);
  const owner = cur?.kind === 'step' ? cur.parent : path;
  const steps = boards.filter(b => b.parent === owner && b.kind === 'step');
  return { owner, steps, at: steps.findIndex(b => b.path === path) + 1 };
};
export const stepTarget = (boards, path, delta) => {
  const { owner, steps, at } = stepsOf(boards, path);
  const to = at + delta;
  if (!steps.length || to < 0 || to > steps.length) return null;
  return to === 0 ? owner : steps[to - 1].path;
};
// Scenarios are children like layers; a mark tells them apart.
export const boardLabel = b => b.parent == null ? '⌂' : (b.kind === 'scenario' ? '◇ ' : '') + (b.name ?? b.path);
export const boardTitle = (byPath, b) => {
  if (b.kind !== 'scenario') return null;
  const parent = byPath.get(b.parent);
  return 'Scenario: builds on ' + (parent?.parent == null ? 'the top level' : boardLabel(parent));
};
export const byPathOf = boards => new Map(boards.map(b => [b.path, b]));
export const childrenOf = (boards, path) => boards.filter(b => b.parent === path && b.kind !== 'step');
export const siblingsOf = (boards, b) => (b?.parent == null ? [] : childrenOf(boards, b.parent));
// The board the breadcrumb ends on: a step stands for the board it steps.
export const levelOf = (byPath, path) => {
  const b = byPath.get(path);
  return b?.kind === 'step' ? byPath.get(b.parent) : b;
};
export const startLabel = n => 'Start · ' + n + (n === 1 ? ' step' : ' steps');
export const stepLabel = (s, i, n) => s.name + ' · ' + (i + 1) + '/' + n;
// Notes in seen, per board, the child last shown under it: a move down goes
// back to it. Keys are full board paths, so a mark from another subtree
// never applies.
export const rememberBoard = (seen, boards, path) => {
  const byPath = byPathOf(boards);
  for (let b = byPath.get(path); b?.parent != null; b = byPath.get(b.parent)) {
    if (b.kind !== 'step') seen.set(b.parent, b.path);
  }
};
// The board a move from board leads to, null when there is none. seen comes
// from rememberBoard.
export const moveTarget = (boards, board, move, seen) => {
  const level = levelOf(byPathOf(boards), board);
  if (move === 'up') return level?.parent ?? null;
  if (move === 'down') {
    const kids = childrenOf(boards, level.path);
    const last = seen?.get(level.path);
    return (kids.find(k => k.path === last) ?? kids[0])?.path ?? null;
  }
  if (move === 'next' || move === 'prev') {
    const sibs = siblingsOf(boards, level);
    return sibs[sibs.indexOf(level) + (move === 'next' ? 1 : -1)]?.path ?? null;
  }
  return stepTarget(boards, board, move === 'stepNext' ? 1 : -1);
};
