const game = document.querySelector('[data-roll]');
if (game) {
  const [pools, pattern] = JSON.parse(game.dataset.roll);
  const output = game.querySelector('output');
  const dice = location.pathname === '/story-dice';
  let last = pools.map(() => 0);
  function draw() {
    const rolls = pools.map(pool => Math.floor(Math.random() * pool.length));
    if (rolls.every((v, i) => v === last[i])) rolls[0] = (rolls[0] + 1) % pools[0].length;
    last = rolls;
    const parts = pools.map((pool, i) => pool[rolls[i]]);
    const sentence = pattern.replace(/\{(\d)\}/g, (_, i) => parts[i]);
    output.textContent = sentence[0].toUpperCase() + sentence.slice(1);
    if (dice) {
      output.replaceChildren(...parts.map((part, i) => {
        const card = document.createElement('span');
        card.textContent = '⚀⚁⚂⚃⚄⚅'[rolls[i]] + ' ' + part;
        return card;
      }));
    }
  }
  game.querySelector('button').addEventListener('click', draw);
  draw();
} else {
  window.addEventListener('beforeprint', () => {
    for (const box of document.querySelectorAll('textarea')) box.nextElementSibling.textContent = box.value;
  });
  document.querySelector('#print').addEventListener('click', () => window.print());
}
