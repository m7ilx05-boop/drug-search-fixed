/* dx-headache.js — مقابلة الصداع (#/dx): سؤال بسؤال لحد نتيجة مبدئية. نسخة تجريبية.
   بتكلّم دالة clinical-dx بتوكن تسجيل الدخول. الدالة بتسمح للمختبرين بس (جدول clinical_dx_testers).
   الأسئلة والمسار والنتيجة كلها من قاعدة البيانات؛ الملف ده بيعرض بس.
   بيعتمد على: core.js (BASE, ANON, el, $). بيتحمّل قبل pages.js. */
(function () {
  const URL_DX = BASE + "/clinical-dx";
  const ERRS = {
    login_required: "لازم تسجّل دخولك الأول.",
    not_allowed: "الميزة دي تجريبية ومتاحة لحسابات محددة بس دلوقتي.",
    network: "مفيش اتصال. جرّب تاني.",
    session_expired: "الجلسة انتهت. ابدأ من الأول.",
    invalid_age: "اكتب سن صحيح بالسنين (من 0 لـ 120).",
  };
  // ترجمة علامات الخطر (مسودة محتاجة مراجعة). النص الإنجليزي الأصلي بيتعرض تحتها.
  const FLAG_AR = {
    rf1a: "طفل أقل من 12 سنة عنده تيبّس في الرقبة أو سخونية عالية أو طفح جلدي",
    rf2a: "صداع بعد خبطة أو إصابة خلال آخر 3 شهور",
    rf3a: "غثيان أو قيء من غير أعراض الصداع النصفي",
    rf3b: "أعراض عصبية، خصوصًا تغيّر في الوعي",
    rf3c: "صداع بدأ فجأة جدًا أو بشدة",
    rf3d: "صداع جديد أو شديد فوق سن 50",
    rf3e: "صداع بيزيد سوء مع الوقت",
    rf4a: "صداع ما استجابش للمسكنات",
  };
  const URGENCY = { 0: "تحويل فوري للطبيب أو الطوارئ", 1: "تحويل في نفس اليوم", 2: "تحويل عاجل للطبيب", 3: "راجع الطبيب في أقرب وقت" };
  const OPTS = [["نعم", "أيوه", "otc-yes"], ["لا", "لأ", "otc-no"], ["مش عارف", "مش عارف", "otc-no"]];
  const S = { built: false, q: null, res: null, hist: [], age: "", err: "", code: "", loading: false };

  function token() {
    try {
      for (let i = 0; i < localStorage.length; i++) {
        const k = localStorage.key(i);
        if (!/^sb-.+-auth-token$/.test(k)) continue;
        const o = JSON.parse(localStorage.getItem(k) || "null");
        const t = o && (o.access_token || (o.currentSession && o.currentSession.access_token));
        if (t) return t;
      }
    } catch (e) { /* مفيش جلسة */ }
    return "";
  }
  const oops = (code) => Object.assign(new Error(code), { code });

  async function api(body) {
    const t = token();
    if (!t) throw oops("login_required");
    let r;
    try {
      r = await fetch(URL_DX, { method: "POST", headers: { "Content-Type": "application/json", Authorization: "Bearer " + t, apikey: ANON }, body: JSON.stringify(body) });
    } catch (e) { throw oops("network"); }
    const d = await r.json().catch(() => ({}));
    if (r.status === 401) throw oops("login_required");
    if (!r.ok || d.error) throw oops(d.error || "request_failed");
    return d;
  }
  const send = (q, a) => api({ action: "answer", session_id: q.session_id, q_key: q.q_key, answer: a });

  function take(d) {
    if (d.status === "done") { S.res = d.result; S.q = null; }
    else { S.q = d; S.res = null; }
  }
  async function run(fn) {
    if (S.loading) return;
    S.loading = true; S.err = ""; S.code = ""; render();
    try { await fn(); }
    catch (e) { S.code = e.code; S.err = ERRS[e.code] || "حصلت مشكلة. جرّب تاني."; if (e.code === "session_expired") { S.q = null; S.hist = []; } }
    S.loading = false; render();
  }

  function start() {
    const a = String(S.age).trim();
    if (!/^\d{1,3}$/.test(a) || Number(a) > 120) { S.err = ERRS.invalid_age; S.code = ""; render(); return; }
    run(async () => {
      const first = await api({ action: "start" });
      const d = await send(first, a);
      S.hist = []; take(d);
    });
  }
  function answer(value, label) {
    const q = S.q;
    run(async () => {
      const d = await send(q, value);
      S.hist.push({ k: q.q_key, a: value, label, text: q.question_ar });
      take(d);
    });
  }
  // الإجابات على الأسئلة السابقة (من غير "مش عارف" الأولى على السؤال الحالي)
  const before = () => (S.q ? S.hist.filter((h) => h.k !== S.q.q_key) : S.hist);
  // الرجوع: جلسة جديدة بنفس الإجابات ما عدا آخر سؤال
  function undo() {
    const prev = before();
    if (!prev.length) { reset(); return; }
    const last = prev[prev.length - 1].k;
    const keep = prev.filter((h) => h.k !== last);
    run(async () => {
      let d = await send(await api({ action: "start" }), String(S.age).trim());
      for (const h of keep) d = await send(d, h.a);
      S.hist = keep; take(d);
    });
  }
  function reset() { S.q = null; S.res = null; S.hist = []; S.err = ""; S.code = ""; render(); }

  const btn = (text, cls, fn) => { const b = el("button", cls, text); b.type = "button"; b.disabled = S.loading; b.addEventListener("click", fn); return b; };

  function frame() {
    const w = el("div", "otc-wrap");
    const b = el("div", "otc-banner");
    b.append(el("b", null, "نسخة تجريبية"), el("span", null, " الأسئلة والنتايج مسودة ولسه ماتراجعتش من صيدلي أو دكتور. ما تدخلش بيانات مرضى حقيقيين."));
    w.append(b);
    if (S.err) {
      const e = el("div", "otc-err", S.err); e.setAttribute("role", "alert");
      if (S.code === "login_required") { const a = el("a", null, " سجّل دخولك"); a.href = "/login?e=1"; e.append(a); }
      w.append(e);
    }
    return w;
  }

  function startView() {
    const w = frame();
    w.append(el("h3", "otc-h", "مقابلة الصداع"));
    const f = el("label", "otc-f"); f.append(el("span", null, "سن المريض بالسنين"));
    const i = el("input"); i.type = "number"; i.inputMode = "numeric"; i.min = "0"; i.max = "120"; i.step = "1"; i.value = S.age;
    i.addEventListener("input", () => { S.age = i.value; });
    i.addEventListener("keydown", (e) => { if (e.key === "Enter") start(); });
    f.append(i);
    w.append(f, btn(S.loading ? "ثانية..." : "ابدأ الأسئلة", "otc-btn", start));
    return w;
  }

  function askView() {
    const w = frame(), q = S.q;
    const card = el("div", "otc-q");
    const n = new Set(S.hist.map((h) => h.k).filter((k) => k !== q.q_key)).size + 1;
    card.append(el("div", "otc-qn", "سؤال " + n.toLocaleString("ar-EG")));
    const t = el("p", "otc-qt", q.question_ar); t.setAttribute("aria-live", "polite"); card.append(t);
    if (q.help_ar) card.append(el("p", "otc-hint", q.help_ar));
    const g = el("div", "otc-yn");
    OPTS.forEach(([v, label, cls]) => g.append(btn(label, "otc-btn " + cls, () => answer(v, label))));
    card.append(g);
    const nav = el("div", "otc-nav");
    nav.append(btn(before().length ? "← السؤال اللي فات" : "← تغيير السن", "otc-link", undo), btn("ابدأ من الأول", "otc-link", reset));
    w.append(card, nav);
    return w;
  }

  function resultView() {
    const w = frame(), r = S.res;
    const tone = r.disposition === "refer" ? (r.kind === "red_flag" ? "bad" : "warn") : r.disposition === "treat" ? "ok" : "warn";
    const flags = r.flags || [];
    const head = el("div", "otc-out " + tone);
    head.append(el("b", null, r.title_ar));
    if (flags.length) head.append(el("p", null, URGENCY[Math.min(...flags.map((f) => f.urgency_rank))] || "راجع الطبيب"));
    if (r.note_ar) head.append(el("p", null, r.note_ar));
    w.append(head);

    if (flags.length) {
      const box = el("div", "otc-flags"); box.append(el("h4", null, "علامات الخطر"));
      const ul = el("ul");
      flags.forEach((f) => {
        const li = el("li"); li.append(el("b", null, FLAG_AR[f.flag_key] || f.reason));
        if (f.answer === "unsure") li.append(el("span", null, " (إجابتك: مش متأكد)"));
        const en = el("div", "otc-disc", f.reason + " | " + f.timeframe + (f.timeframe_assumed ? " (التوقيت مفترض من الصف اللي فوقه)" : "")); en.dir = "auto";
        li.append(en); ul.append(li);
      });
      box.append(ul); w.append(box);
    }
    if (r.tree_result) w.append(el("div", "otc-note", "نتيجة مسار الأسئلة قبل علامة الخطر: " + r.tree_result.title_ar));

    if (S.hist.length) {
      const s = el("section", "otc-sec"); s.append(el("h3", "otc-h", "إجاباتك"));
      const ul = el("ul"); ul.append(el("li", null, "السن: " + String(S.age).trim()));
      S.hist.forEach((h) => ul.append(el("li", null, h.text + " — " + h.label)));
      s.append(ul); w.append(s);
    }
    const p = [r.disclaimer_ar, r.source_page ? "المصدر: صفحة " + r.source_page + " من الكتاب" : ""].filter(Boolean).join(" · ");
    w.append(el("p", "otc-disc", p));
    const nav = el("div", "otc-nav");
    nav.append(btn("← السؤال اللي فات", "otc-link", undo), btn("حالة جديدة", "otc-btn", () => { S.age = ""; reset(); }));
    w.append(nav);
    return w;
  }

  function render() {
    const pg = $("dxpage"); if (!pg) return;
    pg.replaceChildren(S.res ? resultView() : S.q ? askView() : startView());
  }

  // بيتنادى من pages.js أول ما #/dx تفتح
  window.dxPage = function () { if (!S.built) { S.built = true; render(); } };
})();
