import { createClient } from "npm:@supabase/supabase-js@2";

// clinical-dx: interactive headache interview (prototype, unreviewed content).
// Auth: the caller's Supabase login token; the user must be listed in public.clinical_dx_testers.
// POST { action: "start" } | { action: "answer", session_id, q_key, answer }
// -> the jsonb returned by clinical_dx_start_v0 / clinical_dx_answer_v0

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const db = createClient(SUPABASE_URL, SERVICE_KEY, { auth: { persistSession: false, autoRefreshToken: false } });

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { ...CORS, "Content-Type": "application/json" } });
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const TREE = "headache_fig_6_2";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const { data: auth, error: authError } = await db.auth.getUser(token);
  if (authError || !auth?.user) return json({ error: "login_required" }, 401);
  const tester = await db.from("clinical_dx_testers").select("user_id").eq("user_id", auth.user.id).maybeSingle();
  if (tester.error) { console.error("tester_lookup", tester.error.message); return json({ error: "server_error" }, 500); }
  if (!tester.data) return json({ error: "not_allowed" }, 403);

  const body = await req.json().catch(() => null);
  let call;
  if (body?.action === "start") {
    // true = allow unreviewed content; only reachable by listed testers
    call = db.rpc("clinical_dx_start_v0", { p_tree_key: TREE, p_allow_unreviewed: true });
  } else if (body?.action === "answer") {
    const { session_id, q_key, answer } = body;
    if (typeof session_id !== "string" || !UUID.test(session_id) || typeof q_key !== "string" || q_key.length > 40 ||
        typeof answer !== "string" || answer.length > 20) return json({ error: "invalid_input" }, 400);
    call = db.rpc("clinical_dx_answer_v0", { p_session: session_id, p_q_key: q_key, p_answer: answer });
  } else {
    return json({ error: "invalid_input" }, 400);
  }
  const { data, error } = await call;
  if (error) { console.error("rpc", error.message); return json({ error: "server_error" }, 500); }
  return json(data);
});
