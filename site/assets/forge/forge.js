// ForgeDeck site motion. Every effect checks reduced motion and only runs while it can be seen.
(() => {
  const still = matchMedia('(prefers-reduced-motion: reduce)').matches;
  const root = document.documentElement;
  if (!still) root.classList.add('js-motion');
  const $ = (s, el = document) => el.querySelector(s);
  const $$ = (s, el = document) => [...el.querySelectorAll(s)];
  const sleep = ms => new Promise(r => setTimeout(r, ms));

  // Runs `start` while an element is on screen and `stop` when it leaves.
  const whileSeen = (el, start, stop = () => {}, margin = '0px') => {
    if (!el) return;
    new IntersectionObserver(([e]) => (e.isIntersecting ? start() : stop()), { rootMargin: margin }).observe(el);
  };

  // reveal once
  const seen = new IntersectionObserver(entries => {
    for (const e of entries) if (e.isIntersecting) { e.target.classList.add('is-in'); seen.unobserve(e.target); }
  }, { rootMargin: '0px 0px -12% 0px' });
  $$('[data-reveal], [data-in]').forEach(el => seen.observe(el));

  // nav: background once scrolled, progress bar, the section you are in
  const nav = $('.nav');
  const links = $$('.nav__links a[href^="#"]');
  const targets = links.map(a => $(a.getAttribute('href'))).filter(Boolean);
  const hero = $('.hero__window');
  let ticking = false;
  const onScroll = () => {
    ticking = false;
    const y = scrollY, h = root.scrollHeight - innerHeight;
    nav.classList.toggle('is-stuck', y > 12);
    nav.style.setProperty('--progress', h > 0 ? (y / h).toFixed(4) : 0);
    if (hero && !still) {
      const r = hero.getBoundingClientRect();
      const p = Math.min(1, Math.max(0, 1 - (r.top - innerHeight * 0.18) / (innerHeight * 0.55)));
      hero.style.setProperty('--p', p.toFixed(3));
    }
    let here = null;
    for (const t of targets) { const r = t.getBoundingClientRect(); if (r.top < innerHeight * 0.4 && r.bottom > innerHeight * 0.4) here = t; }
    links.forEach(a => a.classList.toggle('is-here', here && a.getAttribute('href') === '#' + here.id));
  };
  addEventListener('scroll', () => { if (!ticking) { ticking = true; requestAnimationFrame(onScroll); } }, { passive: true });
  onScroll();
  if (still && hero) hero.style.setProperty('--p', 1);

  $('.nav__toggle')?.addEventListener('click', e => {
    const open = nav.classList.toggle('is-open');
    e.currentTarget.setAttribute('aria-expanded', open);
  });
  links.forEach(a => a.addEventListener('click', () => nav.classList.remove('is-open')));

  // headline word rotates
  const rot = $('.rotator');
  if (rot && !still) {
    const words = $$('span', rot); let i = 0;
    const fit = el => { rot.style.width = el.getBoundingClientRect().width + 'px'; };
    document.fonts?.ready.then(() => fit(words[0])); addEventListener('resize', () => fit(words[i]));
    setInterval(() => {
      if (document.hidden) return;
      const cur = words[i]; i = (i + 1) % words.length; const next = words[i];
      cur.classList.remove('is-on'); cur.classList.add('is-off');
      next.classList.remove('is-off'); next.classList.add('is-on');
      fit(next);
      setTimeout(() => cur.classList.remove('is-off'), 700);
    }, 2600);
  }

  // embers rise from the forge under the hero window
  const canvas = $('.embers');
  if (canvas && !still) {
    const ctx = canvas.getContext('2d');
    let w, h, dpr, parts = [], raf = 0, running = false;
    const size = () => {
      dpr = Math.min(2, devicePixelRatio || 1);
      w = canvas.clientWidth; h = canvas.clientHeight;
      canvas.width = w * dpr; canvas.height = h * dpr; ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    };
    const spawn = (anywhere) => ({
      x: w * (0.15 + Math.random() * 0.7), y: anywhere ? Math.random() * h : h * (0.7 + Math.random() * 0.3),
      r: 0.6 + Math.random() * 1.8, vy: 0.25 + Math.random() * 0.9, vx: (Math.random() - 0.5) * 0.3,
      life: 0, max: 220 + Math.random() * 320, sway: Math.random() * Math.PI * 2, hue: 18 + Math.random() * 26,
    });
    const frame = () => {
      ctx.clearRect(0, 0, w, h);
      ctx.globalCompositeOperation = 'lighter';
      for (const p of parts) {
        p.life++; p.sway += 0.02; p.y -= p.vy; p.x += p.vx + Math.sin(p.sway) * 0.25;
        const t = p.life / p.max, a = Math.sin(Math.PI * Math.min(1, t)) * 0.9;
        const g = ctx.createRadialGradient(p.x, p.y, 0, p.x, p.y, p.r * 5);
        g.addColorStop(0, `hsla(${p.hue + 20}, 100%, 75%, ${a})`);
        g.addColorStop(0.35, `hsla(${p.hue}, 100%, 55%, ${a * 0.45})`);
        g.addColorStop(1, 'hsla(20, 100%, 50%, 0)');
        ctx.fillStyle = g; ctx.beginPath(); ctx.arc(p.x, p.y, p.r * 5, 0, Math.PI * 2); ctx.fill();
        if (p.life > p.max || p.y < -20) Object.assign(p, spawn(false));
      }
      raf = requestAnimationFrame(frame);
    };
    const start = () => { if (running) return; running = true; size(); if (!parts.length) parts = Array.from({ length: Math.round(Math.min(90, w / 14)) }, () => spawn(true)); frame(); };
    const stop = () => { running = false; cancelAnimationFrame(raf); };
    addEventListener('resize', () => running && size());
    whileSeen(canvas, start, stop);
  }

  // counters roll up once
  $$('[data-count]').forEach(el => {
    const end = +el.dataset.count;
    if (still) { el.textContent = end; return; }
    el.textContent = '0';
    const io = new IntersectionObserver(([e]) => {
      if (!e.isIntersecting) return; io.disconnect();
      const t0 = performance.now(), dur = 1400 + end * 20;
      const step = now => {
        const k = Math.min(1, (now - t0) / dur), eased = 1 - Math.pow(1 - k, 4);
        el.textContent = Math.round(end * eased);
        if (k < 1) requestAnimationFrame(step);
      };
      requestAnimationFrame(step);
    }, { threshold: 0.6 });
    io.observe(el);
  });

  // cursor light on tiles and kits
  $$('.tile, .kit').forEach(el => el.addEventListener('pointermove', e => {
    const r = el.getBoundingClientRect();
    el.style.setProperty('--mx', `${e.clientX - r.left}px`);
    el.style.setProperty('--my', `${e.clientY - r.top}px`);
  }));

  // hot buttons lean toward the pointer a little
  if (!still && matchMedia('(pointer: fine)').matches) {
    $$('.btn--hot').forEach(b => {
      b.addEventListener('pointermove', e => {
        const r = b.getBoundingClientRect();
        b.style.setProperty('--bx', `${(e.clientX - r.left - r.width / 2) * 0.12}px`);
        b.style.setProperty('--by', `${(e.clientY - r.top - r.height / 2) * 0.2}px`);
      });
      b.addEventListener('pointerleave', () => { b.style.setProperty('--bx', '0px'); b.style.setProperty('--by', '0px'); });
    });
  }

  // terminals type their script while on screen, then start again
  $$('[data-term]').forEach(term => {
    const body = $('.term__body', term);
    const script = JSON.parse($('script[type="application/json"]', term).textContent);
    const finalHTML = script.map(l => `<span class="term__line">${l.html}</span>`).join('');
    if (still) { body.innerHTML = finalHTML; return; }
    let run = 0, active = false;
    const play = async (id) => {
      while (active && id === run) {
        body.innerHTML = '';
        for (const line of script) {
          if (!active || id !== run) return;
          const el = document.createElement('span'); el.className = 'term__line'; body.append(el);
          if (line.type) {
            // typed command: prompt, then letters one by one
            const tmp = document.createElement('span'); tmp.innerHTML = line.html;
            const prompt = tmp.querySelector('.p')?.outerHTML ?? '';
            const text = line.type;
            for (let i = 0; i <= text.length; i++) {
              if (!active || id !== run) return;
              el.innerHTML = `${prompt}${text.slice(0, i).replace(/&/g, '&amp;').replace(/</g, '&lt;')}<span class="caret"></span>`;
              await sleep(28 + Math.random() * 40);
            }
            await sleep(380);
            el.innerHTML = line.html;
          } else {
            el.innerHTML = line.html;
            await sleep(line.wait ?? 160);
          }
        }
        const c = document.createElement('span'); c.className = 'caret'; body.append(c);
        await sleep(4200);
      }
    };
    whileSeen(term, () => { if (!active) { active = true; play(++run); } }, () => { active = false; run++; });
  });

  // the plan card works through its steps, hands one task to another agent, and starts over
  $$('[data-plan]').forEach(plan => {
    const steps = $$('.step', plan);
    const bar = $('.plan__bar', plan), count = $('.plan__count', plan), agent = $('.agent', plan), agentName = $('.agent b', plan);
    const states = { wait: 'Not started', now: 'Working', check: 'Checking', done: 'Done' };
    const set = (el, s) => {
      el.classList.toggle('is-now', s === 'now' || s === 'check');
      el.classList.toggle('is-done', s === 'done');
      $('.step__state', el).textContent = states[s];
    };
    const show = done => { bar.style.setProperty('--k', done / steps.length); count.textContent = `${done} of ${steps.length} done`; };
    if (still) { steps.forEach((s, i) => set(s, i < 3 ? 'done' : i === 3 ? 'now' : 'wait')); show(3); return; }
    let run = 0, active = false;
    const play = async id => {
      while (active && id === run) {
        steps.forEach(s => set(s, 'wait')); show(0);
        agentName.textContent = 'Claude Code'; agent.classList.remove('is-swap');
        await sleep(700);
        for (let i = 0; i < steps.length; i++) {
          if (!active || id !== run) return;
          set(steps[i], 'now'); await sleep(1500);
          if (i === 2) {
            agent.classList.add('is-swap'); agentName.textContent = 'Out of usage, handing to Codex';
            await sleep(1700); agent.classList.remove('is-swap'); agentName.textContent = 'Codex'; await sleep(900);
          }
          set(steps[i], 'check'); await sleep(800);
          set(steps[i], 'done'); show(i + 1); await sleep(450);
        }
        await sleep(3200);
      }
    };
    whileSeen(plan, () => { if (!active) { active = true; play(++run); } }, () => { active = false; run++; });
  });

  // the five-step flow lights up in order when it comes into view
  $$('[data-flow]').forEach(flow => {
    const items = $$('.flow__step', flow);
    if (still) { items.forEach(i => i.classList.add('is-lit')); return; }
    const io = new IntersectionObserver(([e]) => {
      if (!e.isIntersecting) return; io.disconnect();
      items.forEach((it, i) => setTimeout(() => it.classList.add('is-lit'), 300 + i * 380));
    }, { threshold: 0.5 });
    io.observe(flow);
  });

  // "Your code stays on your Mac" burns in as it scrolls past
  const burn = $('.giant');
  if (burn) {
    const spans = $$('.burn', burn);
    const upd = () => {
      const r = burn.getBoundingClientRect();
      const k = still ? 1 : Math.min(1, Math.max(0, (innerHeight * 0.85 - r.top) / (r.height + innerHeight * 0.35)));
      spans.forEach((s, i) => {
        const local = Math.min(1, Math.max(0, k * spans.length - i));
        s.style.setProperty('--burn', `${(local * 100).toFixed(1)}%`);
      });
    };
    addEventListener('scroll', () => requestAnimationFrame(upd), { passive: true }); upd();
  }

  // kit filters
  const filters = $$('.filter');
  const kits = $$('.kit');
  filters.forEach(f => f.addEventListener('click', () => {
    const cat = f.dataset.cat;
    filters.forEach(x => x.setAttribute('aria-pressed', x === f));
    let n = 0;
    kits.forEach(k => {
      const show = cat === 'all' || k.dataset.cat === cat;
      k.classList.toggle('is-hidden', !show);
      k.classList.remove('is-pop');
      if (show && !still) { void k.offsetWidth; k.style.setProperty('--n', n++); k.classList.add('is-pop'); }
    });
  }));

  // FAQ answers open smoothly
  if (!still) $$('.faq details').forEach(d => {
    const s = $('summary', d), a = $('.a', d);
    s.addEventListener('click', e => {
      e.preventDefault();
      if (d.open) {
        a.animate([{ height: a.scrollHeight + 'px', opacity: 1 }, { height: '0px', opacity: 0 }], { duration: 320, easing: 'cubic-bezier(.22,1,.36,1)' }).onfinish = () => (d.open = false);
      } else {
        d.open = true;
        a.animate([{ height: '0px', opacity: 0 }, { height: a.scrollHeight + 'px', opacity: 1 }], { duration: 420, easing: 'cubic-bezier(.22,1,.36,1)' });
      }
    });
  });
})();
