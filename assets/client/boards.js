// The board tree of a d2 diagram: where a board stands among the others,
// where a move leads and what replaces a board that is gone. It touches no
// page, so node tests it.
//
// d2.lua lists the boards as { id, path, parent, kind, name }. The id is the
// names from the top board down, the same whatever file d2 writes the board
// to; parent is an id. The path is that file, needed only to fetch the SVG
// and to resolve links between boards.

// The top board's id. No name can make it, so no other board has it.
const ROOT = '/';

export const boardTree = boards => {
  const byId = new Map(boards.map(b => [b.id, b]));
  const childrenOf = id => boards.filter(b => b.parent === id && b.kind !== 'step');
  const stepsOf = id => boards.filter(b => b.parent === id && b.kind === 'step');
  // Where a board stands. chain leads from the top board to level, the board
  // the breadcrumb ends on: a step stands for the board it steps. steps are
  // level's steps, step the board's place among them, 0 for level itself.
  const at = id => {
    const board = byId.get(id);
    const level = board.kind === 'step' ? byId.get(board.parent) : board;
    const chain = [];
    for (let b = level; b; b = byId.get(b.parent)) chain.unshift(b);
    const steps = stepsOf(level.id);
    return { chain, level, steps, step: steps.indexOf(board) + 1 };
  };
  const neighbour = (list, board, delta) => list[list.indexOf(board) + delta]?.id ?? null;
  return {
    size: boards.length,
    get: id => byId.get(id),
    // The board in a file, for links between boards.
    idOf: path => boards.find(b => b.path === path)?.id,
    childrenOf,
    at,
    // The steps of the whole diagram, one list per board that has some.
    stepRuns: () => boards.map(b => stepsOf(b.id)).filter(steps => steps.length),
    // The board itself, or its nearest ancestor still there, or the top
    // board. A source that only declares layers has no top board.
    nearest: id => {
      const names = (id ?? '').split('/');
      for (; names.length; names.pop()) {
        if (byId.has(names.join('/'))) return names.join('/');
      }
      return ROOT;
    },
    // Whether board `shown` also shows what the source draws on board `id`:
    // scenarios and steps build on the board they belong to.
    shows: (shown, id) => {
      let b = byId.get(shown);
      while (b && b.id !== id && (b.kind === 'scenario' || b.kind === 'step')) b = byId.get(b.parent);
      return b?.id === id;
    },
    // Notes in seen, per board, the child last shown under it: a move down
    // goes back to it.
    remember: (seen, id) => {
      for (const b of at(id).chain) {
        if (b.parent != null) seen.set(b.parent, b.id);
      }
    },
    // The board a move leads to, null when there is none.
    move: (id, move, seen) => {
      const { level, steps, step } = at(id);
      const kids = childrenOf(level.id);
      switch (move) {
        case 'up': return level.parent ?? null;
        case 'down': return (kids.find(k => k.id === seen?.get(level.id)) ?? kids[0])?.id ?? null;
        case 'next':
        case 'prev': return level.parent == null ? null
          : neighbour(childrenOf(level.parent), level, move === 'next' ? 1 : -1);
        case 'stepNext':
        case 'stepPrev': return neighbour([level, ...steps], [level, ...steps][step], move === 'stepNext' ? 1 : -1);
      }
      return null;
    },
  };
};
// Scenarios are children like layers; a mark tells them apart.
export const boardLabel = b => b.parent == null ? '⌂' : (b.kind === 'scenario' ? '◇ ' : '') + b.name;
export const startLabel = n => 'Start · ' + n + (n === 1 ? ' step' : ' steps');
export const stepLabel = (s, i, n) => s.name + ' · ' + (i + 1) + '/' + n;
