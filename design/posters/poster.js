const kinds = {
  share: { size: .137, at: [.05, .09], lens: [.555, .47, .4], lines: 3 },
  x: { size: .137, at: [.05, .09], lens: [.595, .485, .4], lines: 3 },
  linkedin: { size: .148, at: [.065, .06], lens: [.52, .425, .315], lines: 4 },
};
const k = kinds[location.search.slice(1)] ?? kinds.x, W = innerWidth, H = innerHeight, unit = k.lines === 4 ? W : H;
const wrong = k.lines === 4 ? ["Tap [controll]", "[twise]. [You're]", "text [fix]", "[it self]."] : ["Tap [controll]", "[twise]. [You're]", "text [fix] [it self]."];
const right = k.lines === 4 ? ["Tap [Control]", "[twice]. [Your]", "text [fixes]", "[itself]."] : ["Tap [Control]", "[twice]. [Your]", "text [fixes] [itself]."];
const el = (tag, cls, parent = document.body) => { const e = parent.appendChild(document.createElement(tag)); e.className = cls; return e; };
const size = k.lines === 4 ? W * k.size : H * k.size * 1.36;
function words(layer, lines, float) {
  const p = el("p", "words", layer); let i = 0;
  p.style.cssText = `left:${W * k.at[0]}px;top:${H * k.at[1]}px;font-size:${size}px`;
  for (const line of lines) {
    const row = el("span", "", p);
    for (const text of line.split(/(\[.+?\])/).filter(Boolean)) {
      const word = text[0] === "[" ? el("em", "", row) : row;
      for (const letter of text.replace(/[\[\]]/g, "")) {
        if (!float) { word.append(letter); continue; }
        const l = el("i", "", word), a = i++ * .39; l.textContent = letter;
        l.style.transform = `translateY(${Math.sin(a) * .06}em) rotate(${Math.cos(a) * 4.5}deg)`;
      }
    }
  }
  return p;
}
const water = el("div", "layer water"), paper = el("div", "layer paper");
const waves = [0, 1, 2].map(n => {
  const top = 40 + n * 80, swing = 34 - n * 6, half = W / (3 + n * 1.5); let d = `M0 ${top}`;
  for (let at = 0, up = n % 2; at < W + half; at += half, up = !up) d += `q${half / 2} ${up ? -swing : swing} ${half} 0`;
  return `<path d="${d}V300H0Z" fill="${["#12abbf", "#0d85b4", "#0a4fa8"][n]}"/>`;
}).join("");
water.innerHTML = `<svg class="sea" viewBox="0 0 ${W} 300" preserveAspectRatio="none">${waves}</svg>`;
el("i", "calm", paper);
words(water, wrong, true);
const good = words(paper, right, false), r = unit * k.lens[2], x = W * k.lens[0], y = H * k.lens[1];
good.style.transformOrigin = `${x - W * k.at[0]}px ${y - H * k.at[1]}px`; good.style.transform = "scale(1.06)";
paper.style.clipPath = `circle(${r}px at ${x}px ${y}px)`;
el("div", "ring").style.cssText = `left:${x - r}px;top:${y - r}px;width:${2 * r}px;height:${2 * r}px`;
const foot = el("div", "foot"), f = unit * (k.lines === 4 ? .05 : .062), m = W * k.at[0];
foot.style.cssText = `left:${m}px;right:${m}px;bottom:${unit * .055}px;font-size:${f}px`;
foot.innerHTML = `<img src="/logo.svg" width="${f * 1.5}" height="${f * 1.5}" style="margin-right:${f * .4}px">M8 Write<small style="font-size:${f * .62}px">Free, open-source Mac app</small>`;
if (k.lines === 4) {
  const keys = el("div", "keys"); keys.style.cssText = `left:${m}px;bottom:${unit * .19}px;font-size:${unit * .13}px`;
  keys.innerHTML = "<span class=key><b>⌃</b><u>control</u></span>".repeat(2);
}
