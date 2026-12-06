/* The forge hero: turns the hero into a scroll-craft pinned act and runs its embers and hammer strike.
   Under reduced motion, or without JS, none of this runs and the hero is the ordinary still hero. */
(function () {
  'use strict';
  var act = document.querySelector('.forge-act');
  if (!act || !window.ScrollCraft || window.ScrollCraft.reduce) return;

  var phone = matchMedia('(max-width: 639px)').matches;
  act.setAttribute('data-sc-act', 'pin');
  act.setAttribute('data-sc-span', phone ? '1.6' : '1.9');
  var sc = window.ScrollCraft.mount(document.querySelector('main'));
  var A = sc.acts.filter(function (a) { return a.el === act; })[0];
  if (!A) return;

  var stage = A.stage;
  var anvil = act.querySelector('.anvil');
  var canvas = act.querySelector('.forge-embers');
  var flash = act.querySelector('.forge-flash');
  var ctx = canvas.getContext('2d');
  var root = document.documentElement;
  var dpr = Math.min(window.devicePixelRatio || 1, 2);
  var W = 0, H = 0;

  function size() {
    var r = stage.getBoundingClientRect();
    W = r.width; H = r.height;
    canvas.width = Math.round(W * dpr); canvas.height = Math.round(H * dpr);
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  }
  addEventListener('resize', size, { passive: true });
  size();

  // The anvil's face in stage pixels, from the SVG's viewBox (face: x 190..792, y 404).
  function face() {
    var vb = anvil.viewBox.baseVal, r = anvil.getBoundingClientRect(), s = stage.getBoundingClientRect();
    var k = Math.min(r.width / vb.width, r.height / vb.height);
    var ox = r.left - s.left + (r.width - vb.width * k) / 2, oy = r.top - s.top + (r.height - vb.height * k) / 2;
    return { x0: ox + (190 - vb.x) * k, x1: ox + (792 - vb.x) * k, y: oy + (404 - vb.y) * k, k: k };
  }

  var sparks = [];
  var MAX = phone ? 90 : 180;
  function ember(burst, f) {
    f = f || face();
    var x = burst ? f.x0 + (f.x1 - f.x0) * (0.35 + Math.random() * 0.5) : Math.random() * W;
    var y = burst ? f.y : H + 10;
    var a = burst ? (-Math.PI / 2) + (Math.random() - 0.5) * 2.4 : -Math.PI / 2 + (Math.random() - 0.5) * 0.5;
    var v = burst ? 4 + Math.random() * 9 : 0.4 + Math.random() * 1.1;
    sparks.push({ x: x, y: y, vx: Math.cos(a) * v, vy: Math.sin(a) * v, life: 1,
      decay: burst ? 0.012 + Math.random() * 0.02 : 0.003 + Math.random() * 0.004,
      r: burst ? 1 + Math.random() * 2.2 : 0.6 + Math.random() * 1.6, g: burst ? 0.22 : -0.004, burst: burst });
  }

  function strike() {
    var f = face();
    for (var i = 0; i < (phone ? 50 : 110); i++) ember(true, f);
    var w = (f.x1 - f.x0) * 1.1;
    flash.style.left = (f.x0 + (f.x1 - f.x0) * 0.58 - w / 2) + 'px';
    flash.style.top = (f.y - w * 0.35) + 'px';
    flash.style.width = w + 'px'; flash.style.height = (w * 0.7) + 'px';
    act.classList.remove('is-struck'); void act.offsetWidth; act.classList.add('is-struck');
  }

  var lastY = scrollY, lastP = 0, struck = false, visible = true, raf = 0;
  new IntersectionObserver(function (e) {
    visible = e[0].isIntersecting;
    if (visible && !raf) raf = requestAnimationFrame(frame);
  }).observe(act);

  function frame() {
    raf = 0;
    if (!visible) { ctx.clearRect(0, 0, W, H); return; }
    var p = A.p;
    var speed = Math.min(Math.abs(scrollY - lastY), 80);
    lastY = scrollY;

    root.style.setProperty('--forge-p', Math.min(p * 1.4, 1).toFixed(3));
    act.classList.toggle('is-forging', p > 0.25);

    // the hammer falls once on the way down, and again each time the reader comes back up past it
    if (!struck && lastP < 0.5 && p >= 0.5) { strike(); struck = true; }
    if (p < 0.35) struck = false;
    lastP = p;

    // embers rise from the coals; more of them, and faster, the harder the reader scrolls
    var want = 0.25 + p * 1.2 + speed * 0.08;
    for (var n = want; n > 0 && sparks.length < MAX; n--) if (Math.random() < n) ember(false);

    ctx.clearRect(0, 0, W, H);
    ctx.globalCompositeOperation = 'lighter';
    for (var i = sparks.length - 1; i >= 0; i--) {
      var s = sparks[i];
      s.vy += s.g; s.vx *= 0.99;
      s.x += s.vx + (s.burst ? 0 : Math.sin((s.y + i) * 0.02) * 0.3);
      s.y += s.vy - (s.burst ? 0 : speed * 0.05);
      s.life -= s.decay;
      if (s.life <= 0 || s.y > H + 20 || s.y < -20) { sparks.splice(i, 1); continue; }
      var hot = s.life;
      ctx.fillStyle = 'rgba(255,' + Math.round(120 + hot * 110) + ',' + Math.round(40 + hot * 80) + ',' + hot.toFixed(3) + ')';
      if (s.burst) {
        ctx.strokeStyle = ctx.fillStyle; ctx.lineWidth = s.r; ctx.lineCap = 'round';
        ctx.beginPath(); ctx.moveTo(s.x, s.y); ctx.lineTo(s.x - s.vx * 2.2, s.y - s.vy * 2.2); ctx.stroke();
      } else {
        ctx.beginPath(); ctx.arc(s.x, s.y, s.r, 0, 6.2832); ctx.fill();
      }
    }
    ctx.globalCompositeOperation = 'source-over';
    raf = requestAnimationFrame(frame);
  }
  raf = requestAnimationFrame(frame);
})();
