const $ = (selector) => document.querySelector(selector);
const board = $("#keyboard"),
  volume = $("input"),
  selector = $("select");
const keys = new Map(),
  held = new Map();
const letters = (row) => [...row].map((l) => ["Key" + l, l]);
const rows = [
  [
    ["Escape", "esc"],
    ...[..."1234567890"].map((n) => ["Digit" + n, n]),
    ["Minus", "-"],
    ["Equal", "="],
    ["Backspace", "⌫", 2],
    ["Volume", ""],
  ],
  [
    ["Tab", "tab", 1.5],
    ...letters("QWERTYUIOP"),
    ["BracketLeft", "["],
    ["BracketRight", "]"],
    ["Backslash", "\\", 1.5],
    ["Delete", "del"],
  ],
  [
    ["CapsLock", "caps lock", 1.75],
    ...letters("ASDFGHJKL"),
    ["Semicolon", ";"],
    ["Quote", "'"],
    ["Enter", "return ↵", 2.25],
    ["PageUp", "pg up"],
  ],
  [
    ["ShiftLeft", "shift", 2.25],
    ...letters("ZXCVBNM"),
    ["Comma", ","],
    ["Period", "."],
    ["Slash", "/"],
    ["ShiftRight", "shift", 1.75],
    ["ArrowUp", "↑"],
    ["PageDown", "pg dn"],
  ],
  [
    ["ControlLeft", "ctrl", 1.25],
    ["AltLeft", "⌥", 1.25],
    ["MetaLeft", "⌘", 1.25],
    ["Space", "", 6.25],
    ["MetaRight", "⌘"],
    ["AltRight", "⌥"],
    ["Fn", "fn"],
    ["ArrowLeft", "←"],
    ["ArrowDown", "↓"],
    ["ArrowRight", "→"],
  ],
];
for (const row of rows) {
  const line = document.createElement("div");
  board.append(line);
  for (const [code, label, width = 1] of row) {
    const key = document.createElement("button");
    key.id = code;
    key.style.flex = width;
    key.className =
      code === "Enter" || code === "Escape"
        ? "orange"
        : label.length > 1 || /Arrow|Alt|Meta|Backspace/.test(code)
          ? "gray"
          : "";
    if (label.length > 1) key.classList.add("small");
    key.setAttribute(
      "aria-label",
      code === "Volume" ? "Toggle sound" : code.replace(/^(Key|Digit)/, ""),
    );
    key.tabIndex = -1;
    const face = document.createElement("span");
    face.textContent = label;
    key.append(face);
    line.append(key);
    if (code === "Volume") {
      key.title = "Mute or unmute · Scroll to change volume";
      key.onclick = toggleMute;
      key.onwheel = (event) => {
        event.preventDefault();
        volume.value = +volume.value - Math.sign(event.deltaY) * 5;
        updateVolume();
      };
      continue;
    }
    keys.set(code, key);
    key.onpointerdown = (e) => {
      key.setPointerCapture(e.pointerId);
      press(code);
    };
    key.onlostpointercapture = () => release(code);
    key.onclick = (e) => {
      if (!e.detail) preview(code);
    };
  }
}

let context,
  gain,
  lastVolume = 70;
const cache = new Map();
function load(id) {
  if (!cache.has(id))
    cache.set(
      id,
      fetch("audio/" + id + ".wav")
        .then((response) => response.arrayBuffer())
        .then((data) => context.decodeAudioData(data))
        .catch((error) => {
          cache.delete(id);
          throw error;
        }),
    );
  return cache.get(id);
}
function updateVolume() {
  const v = +volume.value;
  if (v) lastVolume = v;
  if (gain) gain.gain.value = v / 100;
  volume.style.setProperty("--v", v + "%");
  $("#Volume").style.setProperty("--angle", (v - 50) * 2.7 + "deg");
  $("#sound").setAttribute(
    "d",
    v ? "M16 9q3 3 0 6m3-9q6 6 0 12" : "M16 10l5 5m0-5-5 5",
  );
  $("#mute").setAttribute("aria-label", v ? "Mute" : "Unmute");
}
function toggleMute() {
  volume.value = +volume.value ? 0 : lastVolume;
  updateVolume();
}
volume.oninput = updateVolume;
$("#mute").onclick = toggleMute;
updateVolume();

const wave = $(".wave");
for (let i = 0; i < 49; i++) {
  const bar = document.createElement("i");
  bar.style.height =
    4 + Math.abs(Math.sin(i * 1.76) * Math.sin(i * 0.26)) * 28 + "px";
  wave.append(bar);
}
async function play(code, action, id) {
  try {
    if (!context) {
      context = new AudioContext();
      gain = context.createGain();
      gain.connect(context.destination);
      updateVolume();
    }
    if (context.state === "suspended") await context.resume();
    const buffer = await load(id);
    const clips = profiles[id].clips;
    const category = /Shift|Control|Alt|Meta|Tab|Fn/.test(code)
      ? "modifier"
      : code.toLowerCase();
    const choices = clips[category + "_" + action] || clips["alpha_" + action];
    const [start, length] = choices[Math.floor(Math.random() * choices.length)];
    const source = context.createBufferSource();
    source.buffer = buffer;
    source.connect(gain);
    source.start(0, start / 48000, length / 48000);
    $("[role=status]").textContent = "";
  } catch {
    $("[role=status]").textContent =
      "Audio unavailable. Check your connection and try again.";
  }
}
function press(code) {
  if (!keys.has(code) || held.has(code)) return;
  held.set(code, selector.value);
  keys.get(code).classList.add("pressed");
  play(code, "down", selector.value);
  if (+volume.value && !matchMedia("(prefers-reduced-motion: reduce)").matches)
    for (const bar of wave.children)
      bar.animate(
        [
          { transform: "scaleY(" + (0.3 + Math.random() * 1.6) + ")" },
          { transform: "scaleY(1)" },
        ],
        240,
      );
}
function release(code) {
  if (!held.has(code)) return;
  keys.get(code).classList.remove("pressed");
  play(code, "up", held.get(code));
  held.delete(code);
}
function preview(code) {
  press(code);
  setTimeout(() => release(code), 120);
}
for (const [id, p] of Object.entries(profiles))
  selector.add(new Option(p.name + " — " + p.subtitle, id));
function profile() {
  const p = profiles[selector.value];
  $(".switch strong").textContent = p.name;
  $(".switch").style.setProperty("--color", p.color);
}
profile();
let pointerSelection = false;
selector.onpointerdown = () => {
  pointerSelection = true;
};
selector.onblur = () => {
  pointerSelection = false;
};
selector.onchange = () => {
  profile();
  preview("KeyK");
  if (pointerSelection) selector.blur();
};
volume.onpointerup = () => volume.blur();
$("#mute").addEventListener("click", (e) => {
  if (e.detail) e.target.closest("button").blur();
});
window.addEventListener("keydown", (e) => {
  if (
    e.repeat ||
    ((e.metaKey || e.ctrlKey || e.altKey) &&
      !/Meta|Control|Alt/.test(e.code)) ||
    e.target.matches("summary,a,#mute,input,select,video,#watch")
  )
    return;
  const rect = board.getBoundingClientRect();
  if (rect.bottom < 0 || rect.top > innerHeight) return;
  if (e.code === "Space" || (e.code === "Enter" && board.contains(e.target)))
    e.preventDefault();
  press(e.code);
});
window.addEventListener("keyup", (e) => release(e.code));
window.addEventListener("blur", () => held.forEach((_, code) => release(code)));

const film = $("video"),
  watch = $("#watch");
watch.onclick = () => {
  if (!film.paused) return film.pause();
  film.play().catch(() => {
    watch.textContent = "Use the video controls";
  });
};
film.onplay = () => {
  watch.textContent = "Ⅱ  Pause demo";
};
film.onpause = () => {
  watch.textContent = "▶  Watch demo · 0:24";
};
