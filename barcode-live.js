/* barcode-live.js — مسح ضوئي: لو الباركود مش في الداتا بيز، يبحث في مصدر البيانات على الإنترنت (drug-barcode-live).
   لو لقاه، المنتج بيتسجل ويتعرض كنتيجة عادية.
   ⚠ لازم يتحمّل آخر ملف: بيستبدل window.call و window.card بنسخ بتلفّ الأصلية (من core.js و render.js).
   بيعتمد على: scanner.js (#scanPanel), core.js, render.js. */
(() => {
"use strict";
const baseCall = window.call, baseCard = window.card;
const AR_MISS = { strength: "التركيز", dosage_form: "الشكل الدوائي", pack: "العبوة", name: "الاسم" };
const inScan = () => { const p = document.getElementById("scanPanel"); return !!p && !p.hidden; };
const https = (u) => { try { const x = new URL(u); return x.protocol === "https:" ? x.href : null; } catch { return null; } };
const LIVE_ERR = {
  providers_unavailable: "مصدر البيانات مش بيرد دلوقتي. جرّب بعد شوية.",
  rate_limited: "عدد محاولات البحث على الإنترنت كبير. انتظر دقيقة وجرّب تاني.",
};
const warn = (m) => setTimeout(() => { const pn = document.getElementById("scanPanel"), ob = document.getElementById("scanOut"); if (ob) ob.append(el("div", "scan-msg bad", m)); }, 0);

// البحث بالاسم المقترح: لازم يتطابق الاسم والتركيز وعدد الأقراص/الكبسولات (نفس التركيز بييجي بأعداد مختلفة)
const digits = (s) => String(s || "").replace(/[٠-٩]/g, (d) => "٠١٢٣٤٥٦٧٨٩".indexOf(d));
const STRENGTH = /(\d+(?:[.\/]\d+)*)\s*(mg|mcg|gm|g|iu|%)(?![a-z])/i;
const COUNT = /(\d+)\s*(?:f\.?\s?c\.?\s*|s\.?\s?r\.?\s*|chewable\s+)?(tablets?|tabs?|capsules?|caps?|قرص|أقراص|اقراص|كبسولة|كبسوله|كبسولات|كبسول)(?![a-z])/gi;
const strengthOf = (s) => { const m = STRENGTH.exec(digits(s)); return m ? m[1] + m[2].toLowerCase() : null; };
const packsOf = (s) => [...digits(s).matchAll(COUNT)].map((m) => ({ n: Number(m[1]), kind: /^(c|كبس)/i.test(m[2]) ? "cap" : "tab" }));
function parseName(full) {
  const latin = (digits(full).match(/[A-Za-z][A-Za-z0-9 .\/%+\-]*/g) || []).find((x) => STRENGTH.test(x));
  if (!latin) return null;
  const brand = latin.split(/\d/)[0].trim();
  const packs = packsOf(full);
  return brand.length < 3 ? null : { brand, strength: strengthOf(latin), counts: [...new Set(packs.map((x) => x.n))], kinds: [...new Set(packs.map((x) => x.kind))] };
}
function matches(p, q) {
  const name = String(p.product_name || ""), low = name.toLowerCase();
  if (!low.startsWith(q.brand.toLowerCase() + " ") || strengthOf(name) !== q.strength) return false;
  if (!q.counts.length) return true;
  const own = packsOf(name)[0];
  if (own && q.kinds.length && !q.kinds.includes(own.kind)) return false;
  return q.counts.includes(own ? own.n : Number(p.minor_unit_qty));
}
// لو المصادر كاتبة أعداد مختلفة: كل موقع بيصوّت بالأعداد اللي في الاسم ورابط المنتج، والأغلبية الصريحة بس هي اللي تكسب
const slugOf = (u) => { try { return decodeURIComponent(new URL(u).pathname).replace(/[-_\/+]+/g, " "); } catch { return ""; } };
function countVote(c) {
  const per = new Map();
  const add = (u, text) => { let h = u; try { h = new URL(u).hostname.replace(/^www\./, ""); } catch {} const set = per.get(h) || new Set(); packsOf(text).forEach((x) => set.add(x.n)); per.set(h, set); };
  add(c.source_url || "", c.name + " | " + slugOf(c.source_url));
  (c.sources || []).forEach((u) => add(u, slugOf(u)));
  const votes = new Map();
  per.forEach((set) => set.forEach((n) => votes.set(n, (votes.get(n) || 0) + 1)));
  const r = [...votes].sort((a, b) => b[1] - a[1]);
  return r.length && (r.length === 1 || r[0][1] > r[1][1]) ? r[0][0] : null;
}
async function byName(c, box) {
  const q = parseName(c.name);
  const note = (t) => { if (box.isConnected) box.append(el("div", "meta", t)); };
  if (q && q.counts.length > 1) { const won = countVote(c); if (q.counts.includes(won)) q.counts = [won]; }
  if (!q) return note("معرفناش نستخرج الاسم والتركيز، فمدورناش تلقائي.");
  let list;
  try { const d = await baseCall("drug-search", { query: q.brand, search_type: "brand" }); list = (d.tiers && d.tiers.official) || d.results || []; }
  catch (err) { console.warn("barcode_name_search_failed", err && err.code); return note("البحث بالاسم فشل: " + ((err && (err.code || err.message)) || "خطأ غير معروف")); }
  if (!box.isConnected) return; // اتعمل سكان تاني
  const found = list.filter((p) => matches(p, q));
  if (!found.length) return note("مفيش منتج بنفس الاسم والتركيز والعدد.");
  if (!q.counts.length) note("العدد مش مكتوب في المصدر. اختار حسب العلبة.");
  if (q.counts.length > 1) note("المصدر كاتب عددين مختلفين (" + q.counts.join(" و ") + "). اختار اللي مطابق للعلبة.");
  note("منتجات مطابقة بالاسم. الباركود نفسه لسه مش مؤكد عليها ومتحفظش.");
  found.forEach((p) => box.parentNode.insertBefore(card(p, 1), box.nextSibling));
}

const suggest = (c) => setTimeout(() => {
  const ob = document.getElementById("scanOut"); if (!ob) return;
  const w = el("div", "scan-msg warn");
  w.style.cssText = "display:block;border-radius:12px;font-size:13px;width:auto";
  w.append(el("div", "", "اسم مقترح من الإنترنت — غير مؤكد، راجع العلبة (الاسم والتركيز والعدد)"));
  const n = el("div", "", c.name); n.dir = "auto"; w.append(n);
  const u = https(c.source_url);
  if (u) { const a = el("a", "", "افتح المصدر"); a.href = u; a.target = "_blank"; a.rel = "noopener noreferrer"; w.append(a); }
  ob.append(w);
  byName(c, w);
}, 0);

window.call = async function (name, body) {
  const d = await baseCall(name, body);
  if (name !== "drug-barcode" || !d || d.found !== 0 || !inScan() || !body || !Array.isArray(body.gtins) || !body.gtins.length) return d;
  let r;
  try { r = await baseCall("drug-barcode-live", { gtin: body.gtins[0] }); }
  catch (err) { console.warn("barcode_live_failed", err && err.code, err && err.data); warn("تعذّر البحث على الإنترنت. " + (LIVE_ERR[err && err.code] || "حصلت مشكلة في الاتصال، جرّب تاني.")); return d; }
  // المنتج اتلقى على الإنترنت واتسجل في القاعدة: نعيد قراءته من القاعدة ونعرضه كنتيجة عادية
  if (r && r.status === "db_hit") {
    try { const d2 = await baseCall("drug-barcode", body); if (d2 && d2.found > 0) return d2; } catch (err) { console.warn("barcode_reload_failed", err && err.code); }
  }
  // اسم مقترح من الويب من غير دوا مطابق في القاعدة: نعرضه كـ"غير مؤكد" ومعاه رابط المصدر (من غير حفظ)
  if (r && r.status === "candidate" && r.candidate && r.candidate.name && (r.candidate.via === "web" || !(r.matches && r.matches.length))) {
    suggest(r.candidate);
    return d;
  }
  if (!r || r.status === "db_hit" || !Array.isArray(r.matches) || !r.matches.length) {
    if (r && r.status === "conflicting") warn("نتايج الويب لهذا الباركود متعارضة، فمعرضناش اسم.");
    else if (r && r.status !== "db_hit") warn("الباركود ده مش موجود في مصدر البيانات.");
    return d;
  }
  const cand = r.candidate || null;
  const results = r.matches.map((m) => ({
    product_name: m.trade_name, arabic_name: m.arabic_name, manufacturer: m.manufacturer, dosage_form: m.dosage_form,
    scientific_name: m.scientific_name, pack_size: m.pack, current_price: m.current_price, old_price: m.old_price,
    price_updated_on: m.price_updated_on, barcode: m.barcode_on_page, source_url: m.source_url,
    _web: true, _label: r.label_ar, _verdict: m.verdict, _missing: m.missing || [], _cand: cand,
    _multi: r.matches.length > 1, _hidden: r.hidden_count || 0, _cached: !!r.cached,
  }));
  return { ...d, found: results.length, ambiguous: false, results, _web: true };
};

window.card = function (p, tier) {
  if (!p || !p._web) return baseCard(p, tier);
  const c = baseCard(p, 3);
  const w = el("div", "scan-msg warn", p._label || "من الويب — غير مؤكد، يحتاج مراجعة");
  const add = (t) => w.append(el("div", "meta", t));
  if (p._verdict === "complete") add("التركيز والشكل والعبوة متطابقين مع نتيجة الويب.");
  else add("نتيجة ناقصة. غير متحقق منه: " + (p._missing.map((k) => AR_MISS[k] || k).join("، ") || "بعض البيانات"));
  if (p._cand && p._cand.name) {
    const m = el("div", "meta", "الاسم المقترح من الويب: " + p._cand.name + " — ");
    w.append(m);
  }
  if (p._multi) add("فيه أكتر من منتج متطابق. مختارناش واحد منهم، قارن بالعبوة.");
  if (p._hidden) add("اتخفّى " + p._hidden + " منتج بتركيز أو شكل أو عبوة مختلفة.");
  c.prepend(w);
  return c;
};
})();
