// Which elements of a d2 drawing the parts named by d2.lua are: d2 writes
// the id of each shape and connection into the SVG. It touches no page, so
// node tests it.
//
// A part is a shape, { path }, or a connection, { from, to }, as lists of
// names from the top of the board down. An id is such a path joined by dots,
// "house.kitchen", or for a connection "house.(kitchen -> hall)[0]", what
// both ends share standing before the brackets.

// s cut at each match of the sticky pattern sep, quoted strings left whole.
const split = (s, sep) => {
  const parts = [''];
  const token = /"(?:\\.|[^"\\])*"|'[^']*'|[^]/y;
  for (let i = 0; i < s.length;) {
    sep.lastIndex = token.lastIndex = i;
    const cut = sep.exec(s)?.[0];
    const next = cut ?? token.exec(s)[0];
    if (cut) parts.push('');
    else parts[parts.length - 1] += next;
    i += next.length;
  }
  return parts;
};
const names = path => path === '' ? [] : split(path, /\./y).map(n => n.trim().replace(/^(["'])(.*)\1$/s, '$2'));
const partOf = id => {
  const edge = id.match(/^(.*?)\.?\((.+)\)\[\d+\]$/s);
  if (!edge) return { path: names(id) };
  const [from, to] = split(edge[2], / (?:<->|->|<-|--) /y).map(end => [...names(edge[1]), ...names(end)]);
  return { from, to: to ?? [] };
};
// d2 ignores case in names.
const same = (a, b) => a.length === b.length && a.every((n, i) => n.toLowerCase() === b[i].toLowerCase());
const startsWith = (path, start) => same(path.slice(0, start.length), start);

// The indexes of the ids that parts name. A path that no shape has stands
// for the nearest shape above it, as "a.style.fill" does for "a", and the
// end of a connection for the shape it is drawn to, as a table's column does
// for the table. d2 names a message in a group of a sequence diagram without
// the group. Several connections between the same two shapes all count.
export const findParts = (ids, parts) => {
  const drawn = ids.map(partOf);
  const where = test => drawn.flatMap((d, i) => test(d) ? [i] : []);
  const find = part => {
    if (part.path) {
      for (let n = part.path.length; n > 0; n--) {
        const found = where(d => d.path && same(d.path, part.path.slice(0, n)));
        if (found.length) return found;
      }
      return [];
    }
    const exact = where(d => d.from && same(d.from, part.from) && same(d.to, part.to));
    const found = exact.length ? exact
      : where(d => d.from && startsWith(part.from, d.from) && startsWith(part.to, d.to));
    const { from: [group, ...from], to: [other, ...to] } = part;
    return found.length || !from.length || !to.length || group !== other ? found : find({ from, to });
  };
  return parts.flatMap(find);
};
