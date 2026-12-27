// Plays the silent recordings of the app while they are on screen. The browser loads none of them before that.
// Drawing a recording keeps the processor busy, so none plays while the window is without the focus, and each one rests
// after a few rounds.
// Someone who asks the system for less motion, or for less data, gets the still picture and the player's own controls,
// and so does a browser without this script.
const calm = matchMedia("(prefers-reduced-motion: reduce)").matches || navigator.connection?.saveData;
const ROUNDS = 3;
// How much of a recording has to be on screen for it to play.
const SHOWN = 0.25;

const players = new Map();
let awake = document.hasFocus() && !document.hidden;

function update() {
  for (const player of players.values()) {
    player.run(awake && player.shown && !player.stopped && !player.rested);
  }
}

function wake(to) {
  awake = to;
  update();
}

class Player {
  constructor(video) {
    this.video = video;
    this.frame = video.parentElement;
    this.playing = false;
    this.shown = false; // Enough of it is on screen.
    this.stopped = false; // Someone stopped it with the button.
    this.rested = false; // It has played all its rounds.
    this.rounds = 0;
    this.still = new Image();
    this.still.className = "screen still";
    this.still.alt = "";
    this.still.src = video.poster;
    // A button of its own stops and starts the recording, with the keyboard too.
    this.button = document.createElement("button");
    this.button.className = "play";
    this.button.addEventListener("click", () => this.press());
    video.controls = false;
    video.loop = false;
    video.addEventListener("ended", () => this.ended());
    this.label();
  }

  // Lays the still picture over the recording until the browser has drawn a frame of it. A browser takes the poster away
  // a moment earlier, and the page behind it would show through.
  cover() {
    const { video, frame } = this;
    frame.classList.remove("running");
    const uncover = () => frame.classList.add("running");
    if (video.requestVideoFrameCallback) video.requestVideoFrameCallback(uncover);
    else video.addEventListener("timeupdate", uncover, { once: true });
  }

  // Starts or stops the recording. One that was out of sight starts over.
  run(playing) {
    if (playing === this.playing) return;
    this.playing = playing;
    this.label();
    if (!playing) {
      this.video.pause();
      return;
    }
    if (!this.frame.classList.contains("running")) this.video.currentTime = 0;
    this.video.play().catch((error) => {
      // A browser may refuse to start a recording by itself. The button starts it then.
      if (error.name !== "NotAllowedError") return;
      this.stopped = true;
      update();
    });
  }

  ended() {
    this.rounds += 1;
    if (this.rounds >= ROUNDS) {
      this.rested = true;
      update();
    } else if (this.playing) {
      this.video.play().catch(() => {});
    }
  }

  press() {
    this.stopped = this.playing;
    if (!this.stopped) {
      this.rested = false;
      this.rounds = 0;
      awake = true;
    }
    update();
  }

  label() {
    this.button.textContent = this.playing ? "❚❚" : "▶";
    this.button.setAttribute("aria-label", this.playing ? "Pause the recording" : "Play the recording");
  }
}

if (!calm && "IntersectionObserver" in window) {
  const seen = new IntersectionObserver((entries) => {
    for (const { target, isIntersecting, intersectionRatio } of entries) {
      const player = players.get(target);
      player.shown = intersectionRatio >= SHOWN;
      if (!isIntersecting) {
        player.cover();
        player.rested = false;
        player.rounds = 0;
      }
    }
    update();
  }, { threshold: [0, SHOWN] });
  for (const video of document.querySelectorAll("video.screen")) {
    const player = new Player(video);
    players.set(video, player);
    // The poster stays in view until the still picture is ready to take its place.
    player.still.decode().catch(() => {}).then(() => {
      video.after(player.still, player.button);
      player.cover();
      seen.observe(video);
    });
  }
  addEventListener("focus", () => wake(true));
  addEventListener("blur", () => wake(false));
  document.addEventListener("visibilitychange", () => wake(!document.hidden && document.hasFocus()));
  // Someone who scrolls a window without the focus looks at it.
  addEventListener("wheel", () => awake || wake(true), { passive: true });
  addEventListener("touchstart", () => awake || wake(true), { passive: true });
}
