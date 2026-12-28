// The connection to Neovim's server: its messages arrive as events on es,
// the reader's actions go back as POST requests.
export const es = new EventSource('/events');
export const post = (type, msg) => fetch('/' + type, {
  method: 'POST',
  headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify(msg),
});
