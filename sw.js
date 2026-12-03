// خدمة بسيطة: بتخلي الموقع قابل للتثبيت، وبتحفظ نسخة من ملفات الواجهة (HTML/CSS/JS/الصور) عشان تفتح حتى لو النت قطع.
// مبتحفظش أي بيانات أدوية ولا طلبات السيرفر (Supabase): البحث لازم نت. الشبكة أولًا دايمًا، والنسخة المحفوظة بس لو الشبكة وقعت.
const CACHE = "ph-shell-v1";
const OFFLINE_HTML = '<!DOCTYPE html><html lang="ar" dir="rtl"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>The Pharmacist</title><body style="font:16px/1.8 Tahoma,sans-serif;text-align:center;padding:48px 20px"><h2>مفيش اتصال بالنت</h2><p>اتأكد من الشبكة وافتح الموقع تاني.</p></body></html>';

self.addEventListener("install", () => self.skipWaiting());
self.addEventListener("activate", (e) => e.waitUntil(
  caches.keys().then((ks) => Promise.all(ks.filter((k) => k !== CACHE).map((k) => caches.delete(k)))).then(() => self.clients.claim())
));

self.addEventListener("fetch", (e) => {
  const req = e.request, url = new URL(req.url);
  if (req.method !== "GET" || url.origin !== self.location.origin) return;   // السيرفر والخطوط: من الشبكة مباشرة
  if (url.pathname === "/login" || url.pathname === "/login.html" || url.pathname === "/status.html") return;
  e.respondWith((async () => {
    try {
      const res = await fetch(req);
      // نحفظ بس الرد السليم المباشر (مش تحويل لصفحة الدخول ولا 401)
      if (res.ok && !res.redirected && res.type === "basic") {
        const copy = res.clone();
        caches.open(CACHE).then((c) => c.put(req, copy)).catch(() => {});
      }
      return res;
    } catch (err) {
      const hit = await caches.match(req, { ignoreSearch: req.mode === "navigate" });
      if (hit) return hit;
      if (req.mode === "navigate") return (await caches.match("./index.html")) || (await caches.match("./")) || new Response(OFFLINE_HTML, { headers: { "Content-Type": "text/html; charset=utf-8" } });
      return Response.error();
    }
  })());
});
