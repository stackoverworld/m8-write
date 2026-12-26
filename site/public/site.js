// Brackets mark the words that change. A bar is where a phone breaks the line.
const samples = [
  { lang: "en", next: "One more, in German",
    wrong: ["Tap [controll]", "[twise]. [You're]", "text [fix] |[it self]."],
    right: ["Tap [Control]", "[twice]. [Your]", "text [fixes] |[itself]."] },
  { lang: "de", next: "One more, in Spanish",
    wrong: ["Ich freue [mir]", "auf [dass] |Treffen", "am [freitag]."],
    right: ["Ich freue [mich]", "auf [das] |Treffen", "am [Freitag]."] },
  { lang: "es", next: "One more, in French",
    wrong: ["[Haber] si nos", "vemos [manana]", "en la |[ofisina]."],
    right: ["[A ver] si nos", "vemos [mañana]", "en la |[oficina]."] },
  { lang: "fr", next: "Back to the start",
    wrong: ["Je t'[envoi] le", "[fichié] dès que", "je [peut]."],
    right: ["Je t'[envoie] le", "[fichier] dès que", "je [peux]."] },
];
const $ = id => document.getElementById(id);
const hero = $("hero"), paper = $("paper"), ring = $("ring"), pill = $("pill"), keys = $("keys"), say = $("say"), wrong = $("wrong"), right = $("right");
const caps = [...keys.querySelectorAll(".key")];
const calm = matchMedia("(prefers-reduced-motion: reduce)").matches;
const pause = ms => new Promise(done => setTimeout(done, calm ? ms / 3 : ms));

let current = 0, fixed = calm, busy = false, touched = false;
let width = 0, height = 0, lens = 0, full = 0, reach = 0;
let x = 0, y = 0, r = 0, pointer = null, hiding, growth = calm ? 1 : 0, shownFor = 0, visible = true;

function write(target, lines, byLetter) {
  let i = 0;
  const letters = text => byLetter ? [...text].map(letter => {
    const part = document.createElement("i");
    part.textContent = letter;
    part.style.setProperty("--i", i);
    part.style.setProperty("--t", i++ % 3);
    return part;
  }) : [text];
  target.replaceChildren(...lines.map(line => {
    const row = document.createElement("span");
    for (const piece of line.split("|")) {
      const part = row.appendChild(document.createElement("u"));
      for (const text of piece.split(/(\[.+?\])/).filter(Boolean)) {
        if (text[0] !== "[") { part.append(...letters(text)); continue; }
        const word = part.appendChild(document.createElement("em"));
        word.append(...letters(text.slice(1, -1)));
      }
    }
    return row;
  }));
}

function fill(index) {
  const sample = samples[index];
  write(wrong, sample.wrong, true);
  write(right, sample.right, false);
  right.lang = wrong.lang = sample.lang;
  right.setAttribute("aria-label", sample.right.join(" ").replace(/[[\]|]/g, ""));
}

function measure() {
  width = hero.clientWidth; height = hero.clientHeight;
  lens = Math.min(Math.max(width * .125, 74), height * .2, 190);
  full = Math.hypot(width, height);
  reach = Math.max(...[...wrong.querySelectorAll("em")].map(word => word.offsetLeft + word.offsetWidth));
  document.querySelectorAll(".sea path").forEach((path, n) => {
    // Repeats every 1440 units, so the drift has no seam.
    const top = 60 + n * 78, swing = 26 - n * 4, half = 360 / (n + 1) / 2;
    let d = `M0 ${top}`;
    for (let at = 0, up = true; at < 2880; at += half, up = !up) d += `q${half / 2} ${up ? -swing : swing} ${half} 0`;
    path.setAttribute("d", d + "V300H0Z");
  });
}

function place(time) {
  shownFor = time;
  const box = wrong.getBoundingClientRect(), top = hero.getBoundingClientRect().top;
  const idle = [wrong.offsetLeft + (reach - wrong.offsetLeft) * (.5 + .4 * Math.sin(time / 2600 + 4.4)), box.top - top + box.height * (.5 + .34 * Math.sin(time / 1700 + 1))];
  const [toX, toY] = (!calm && pointer) || idle;
  if (!r || calm) { x = toX; y = toY; }
  x += (toX - x) * .12; y += (toY - y) * .12;
  const wide = growth * growth * (3 - 2 * growth);
  r = lens + (full - lens) * wide;
  paper.style.clipPath = growth >= 1 ? "none" : `circle(${r}px at ${x}px ${y}px)`;
  const zoom = 1 + .07 * (1 - wide);
  right.style.transform = growth >= 1 ? "none" : `translate(${(x - right.offsetLeft) * (1 - zoom)}px, ${(y - right.offsetTop) * (1 - zoom)}px) scale(${zoom})`;
  ring.style.width = ring.style.height = `${r * 2}px`;
  ring.style.transform = `translate(${x - r}px, ${y - r}px)`;
  ring.style.opacity = growth >= 1 ? 0 : 1;
}

function frame(time) {
  if (visible && (growth < 1 || busy)) place(time);
  requestAnimationFrame(frame);
}

function grow(to) {
  if (calm) { growth = to; place(shownFor); return Promise.resolve(); }
  const from = growth, start = performance.now(), length = to ? 1150 : 800;
  return new Promise(done => {
    const step = now => {
      const part = Math.min(1, (now - start) / length);
      growth = from + (to - from) * part;
      if (part < 1) return requestAnimationFrame(step);
      place(now);
      done();
    };
    requestAnimationFrame(step);
  });
}

async function press() {
  for (const cap of caps) {
    cap.classList.add("down");
    await pause(110);
    cap.classList.remove("down");
    await pause(80);
  }
}

function tell(text, done = false) {
  pill.lastElementChild.textContent = text;
  pill.classList.toggle("done", done);
  pill.classList.add("on");
}

async function act() {
  if (busy) return;
  busy = true;
  clearTimeout(hiding);
  if (fixed) {
    current = (current + 1) % samples.length;
    fill(current);
    measure();
    fixed = false;
    pill.classList.remove("on");
    pointer = null;
    say.textContent = "Tap Control twice";
    await grow(0);
  } else {
    tell("Fixing…");
    await pause(1000);
    setTimeout(() => tell("Done", true), calm ? 0 : 750);
    await grow(1);
    fixed = true;
    say.textContent = samples[current].next;
    hiding = setTimeout(() => { if (fixed) pill.classList.remove("on"); }, 1500);
  }
  busy = false;
}

fill(0);
measure();
document.documentElement.classList.add("live");
say.textContent = calm ? samples[0].next : say.textContent;
place(0);
document.fonts?.ready.then(measure);
addEventListener("resize", () => { measure(); place(shownFor); });
new IntersectionObserver(([entry]) => { visible = entry.isIntersecting; hero.classList.toggle("away", !visible); }).observe(hero);
if (!calm) requestAnimationFrame(frame);

hero.addEventListener("pointermove", event => {
  const box = hero.getBoundingClientRect();
  pointer = event.target.closest(".dock") ? null : [event.clientX - box.left, event.clientY - box.top];
});
hero.addEventListener("pointerleave", () => pointer = null);
keys.addEventListener("click", async () => { touched = true; if (!busy) { press(); act(); } });

// The same rule as in the app: two short taps of Control alone.
let last = null, pressed = null;
addEventListener("keydown", event => {
  if (event.key !== "Control" || event.shiftKey || event.altKey || event.metaKey) { last = pressed = null; return; }
  if (event.repeat) return;
  pressed = performance.now();
  caps[last !== null && pressed - last < 400 ? 1 : 0].classList.add("down");
});
addEventListener("keyup", event => {
  if (event.key !== "Control") return;
  caps.forEach(cap => cap.classList.remove("down"));
  const now = performance.now(), isShort = pressed !== null && now - pressed < 350, isSecond = last !== null && pressed - last < 400;
  pressed = null;
  if (isShort && isSecond) { last = null; touched = true; if (visible) act(); } else last = isShort ? now : null;
});
addEventListener("blur", () => { last = pressed = null; caps.forEach(cap => cap.classList.remove("down")); });

if (!calm) setTimeout(() => { if (!touched && visible && !document.hidden) { press(); act(); } }, 5200);
