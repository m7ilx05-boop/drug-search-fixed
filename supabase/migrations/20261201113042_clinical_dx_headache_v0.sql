-- clinical_dx v0: interactive interview prototype (headache, Fig 6.2)
-- Applied to Supabase 2026-12-01 as migration clinical_dx_headache_v0. Adds objects only; source tree tables are not modified.
-- Arabic wording and rows marked 'prototype_safety_rule' need clinical review.

create table public.clinical_dx_questions (
  tree_key     text not null references public.clinical_decision_trees(tree_key),
  q_key        text not null,
  stage        text not null check (stage in ('age','flag','node')),
  ref_key      text,                 -- flag_key or node_key
  fact_key     text not null,        -- questions sharing a fact are asked once
  text_ar      text not null,
  help_ar      text,                 -- shown after the first "don't know"
  min_age      int,
  max_age      int,
  deferred     boolean not null default false, -- flag judged at the end, not on its own
  sort_order   int not null default 0,
  review_status text not null default 'draft_unreviewed'
    check (review_status in ('draft_unreviewed','reviewed','rejected')),
  primary key (tree_key, q_key)
);

create table public.clinical_dx_outcomes (
  tree_key    text not null,
  node_key    text not null,
  title_ar    text not null,
  disposition text not null check (disposition in ('refer','treat','unspecified')),
  note_ar     text,
  rule_source text not null check (rule_source in ('figure','prototype_safety_rule')),
  primary key (tree_key, node_key),
  foreign key (tree_key, node_key) references public.clinical_decision_tree_nodes(tree_key, node_key)
);

create table public.clinical_dx_sessions (
  id           uuid primary key default gen_random_uuid(),
  tree_key     text not null references public.clinical_decision_trees(tree_key),
  status       text not null default 'active' check (status in ('active','done')),
  age_years    int,
  facts        jsonb not null default '{}',   -- fact_key -> yes | no | unsure
  current_q    text,
  unknown_once boolean not null default false,
  result       jsonb,
  created_at   timestamptz not null default now(),
  expires_at   timestamptz not null default now() + interval '1 hour'
);

create table public.clinical_dx_answers (
  session_id uuid not null references public.clinical_dx_sessions(id) on delete cascade,
  seq        int generated always as identity,
  q_key      text not null,
  answer     text not null,
  created_at timestamptz not null default now(),
  primary key (session_id, seq)
);

-- Decide the next step from the stored facts. Order: age -> red flags -> tree.
create function public.clinical_dx_advance_v0(p_id uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  s public.clinical_dx_sessions; q public.clinical_dx_questions;
  res jsonb; flags jsonb; cur text; nkind text; ans text; nxt text; o public.clinical_dx_outcomes;
  path jsonb := '[]'; hops int := 0;
begin
  select * into s from public.clinical_dx_sessions where id = p_id;

  if s.age_years is null then
    select * into q from public.clinical_dx_questions where tree_key = s.tree_key and stage = 'age';
    if not found then raise exception 'no age question for tree %', s.tree_key; end if;
  else
    -- stop at once on a positive or unsure immediate (rank 0) flag
    if not exists (
      select 1 from public.clinical_dx_questions d
      join public.clinical_decision_red_flags f on f.tree_key = d.tree_key and f.flag_key = d.ref_key
      where d.tree_key = s.tree_key and d.stage = 'flag' and f.urgency_rank = 0
        and s.facts ->> d.fact_key in ('yes','unsure')) then
      select d.* into q from public.clinical_dx_questions d
      join public.clinical_decision_red_flags f on f.tree_key = d.tree_key and f.flag_key = d.ref_key
      where d.tree_key = s.tree_key and d.stage = 'flag'
        and s.age_years >= coalesce(d.min_age, 0) and s.age_years <= coalesce(d.max_age, 200)
        and not s.facts ? d.fact_key
      order by f.urgency_rank, d.sort_order limit 1;
    end if;

    if q.q_key is null then
      select jsonb_agg(jsonb_build_object('flag_key', f.flag_key, 'reason', f.reason, 'timeframe', f.timeframe,
               'timeframe_assumed', f.timeframe_assumed, 'urgency_rank', f.urgency_rank,
               'answer', s.facts ->> d.fact_key) order by f.urgency_rank, d.sort_order)
        into flags
      from public.clinical_dx_questions d
      join public.clinical_decision_red_flags f on f.tree_key = d.tree_key and f.flag_key = d.ref_key
      where d.tree_key = s.tree_key and d.stage = 'flag'
        and s.age_years >= coalesce(d.min_age, 0) and s.age_years <= coalesce(d.max_age, 200)
        and (s.facts ->> d.fact_key = 'unsure' or (s.facts ->> d.fact_key = 'yes' and not d.deferred));

      if flags is not null then
        res := jsonb_build_object('kind','red_flag','disposition','refer',
                 'title_ar','لازم تحويل للطبيب (علامة خطر)','flags', flags);
      else
        select start_node_key into cur from public.clinical_decision_trees where tree_key = s.tree_key;
        loop
          hops := hops + 1;
          if hops > 50 then raise exception 'tree loop'; end if;
          select kind into nkind from public.clinical_decision_tree_nodes where tree_key = s.tree_key and node_key = cur;
          exit when nkind = 'outcome';
          if cur = (select start_node_key from public.clinical_decision_trees where tree_key = s.tree_key) then
            -- headache start node is the age split; the figure leaves exactly 12 and 50 uncovered
            if s.age_years in (12, 50) then
              res := jsonb_build_object('kind','safety_rule','disposition','refer','rule','age_gap_in_figure',
                       'title_ar','تحويل للطبيب: الشكل لا يغطي هذا العمر بالضبط');
              exit;
            end if;
            ans := case when s.age_years < 12 then '<12 years' when s.age_years > 50 then '>50 years'
                        else '>12 years but <50 years' end;
          else
            select * into q from public.clinical_dx_questions
              where tree_key = s.tree_key and stage = 'node' and ref_key = cur;
            if not found then raise exception 'no question for node %', cur; end if;
            if not s.facts ? q.fact_key then exit; end if;   -- ask it
            if s.facts ->> q.fact_key = 'unsure' then
              res := jsonb_build_object('kind','safety_rule','disposition','refer','rule','unsure_answer',
                       'title_ar','تحويل للطبيب: إجابة غير مؤكدة');
              q := null; exit;
            end if;
            ans := case s.facts ->> q.fact_key when 'yes' then 'Yes' else 'No' end;
            q := null;
          end if;
          path := path || jsonb_build_object('node', cur, 'answer', ans);
          nxt := null;
          select to_node into nxt from public.clinical_decision_tree_edges
            where tree_key = s.tree_key and from_node = cur and label = ans;
          if nxt is null then
            res := jsonb_build_object('kind','safety_rule','disposition','refer','rule','no_branch_in_figure',
                     'title_ar','تحويل للطبيب: الشكل لا يحدد مسارًا لهذه الإجابة');
            exit;
          end if;
          cur := nxt;
        end loop;

        if res is null and q.q_key is null then
          select * into o from public.clinical_dx_outcomes where tree_key = s.tree_key and node_key = cur;
          if not found then raise exception 'no outcome mapping for node %', cur; end if;
          res := jsonb_build_object('kind','tree_outcome','node', cur, 'disposition', o.disposition,
                   'title_ar', o.title_ar, 'note_ar', o.note_ar, 'rule_source', o.rule_source);
        end if;

        -- deferred flag: nausea/vomiting without a migraine result
        if res is not null and res ->> 'node' is distinct from 'o_migraine' then
          select jsonb_agg(jsonb_build_object('flag_key', f.flag_key, 'reason', f.reason, 'timeframe', f.timeframe,
                   'timeframe_assumed', f.timeframe_assumed, 'urgency_rank', f.urgency_rank, 'answer','yes'))
            into flags
          from public.clinical_dx_questions d
          join public.clinical_decision_red_flags f on f.tree_key = d.tree_key and f.flag_key = d.ref_key
          where d.tree_key = s.tree_key and d.deferred and s.facts ->> d.fact_key = 'yes';
          if flags is not null then
            res := jsonb_build_object('kind','red_flag','disposition','refer',
                     'title_ar','لازم تحويل للطبيب (علامة خطر)','flags', flags, 'tree_result', res);
          end if;
        end if;
        if res is not null then res := res || jsonb_build_object('path', path); end if;
      end if;
    end if;
  end if;

  if res is not null then
    res := res || jsonb_build_object('source_page',
             (select source_pdf_page from public.clinical_decision_trees where tree_key = s.tree_key),
             'disclaimer_ar','نتيجة مبدئية من مسودة غير مراجعة، وليست تشخيصًا نهائيًا');
    update public.clinical_dx_sessions set status = 'done', result = res, current_q = null, unknown_once = false where id = p_id;
    return jsonb_build_object('session_id', p_id, 'status','done', 'result', res);
  end if;

  update public.clinical_dx_sessions set current_q = q.q_key, unknown_once = false where id = p_id;
  return jsonb_build_object('session_id', p_id, 'status','active', 'q_key', q.q_key, 'question_ar', q.text_ar,
           'input', case when q.stage = 'age' then 'number' else 'yes_no_unknown' end);
end $$;

create function public.clinical_dx_start_v0(p_tree_key text, p_allow_unreviewed boolean default false) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare v_id uuid; v_status text;
begin
  select review_status into v_status from public.clinical_decision_trees where tree_key = p_tree_key;
  if v_status is null or v_status = 'rejected' then
    return jsonb_build_object('error','tree_unavailable');
  end if;
  if not coalesce(p_allow_unreviewed, false) and (v_status <> 'reviewed' or exists (
       select 1 from public.clinical_dx_questions where tree_key = p_tree_key and review_status <> 'reviewed')) then
    return jsonb_build_object('error','not_reviewed');
  end if;
  if not exists (select 1 from public.clinical_dx_questions where tree_key = p_tree_key) then
    return jsonb_build_object('error','tree_not_configured');
  end if;
  insert into public.clinical_dx_sessions(tree_key) values (p_tree_key) returning id into v_id;
  return public.clinical_dx_advance_v0(v_id);
end $$;

create function public.clinical_dx_answer_v0(p_session uuid, p_q_key text, p_answer text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare s public.clinical_dx_sessions; q public.clinical_dx_questions; a text; t text;
begin
  select * into s from public.clinical_dx_sessions where id = p_session for update;
  if not found then return jsonb_build_object('error','session_not_found'); end if;
  if s.status <> 'active' then return jsonb_build_object('error','session_done','result', s.result); end if;
  if s.expires_at < now() then return jsonb_build_object('error','session_expired'); end if;
  if s.current_q is distinct from p_q_key then
    return jsonb_build_object('error','stale_question','current_q', s.current_q);
  end if;
  select * into q from public.clinical_dx_questions where tree_key = s.tree_key and q_key = s.current_q;
  t := lower(btrim(translate(coalesce(p_answer,''), '٠١٢٣٤٥٦٧٨٩', '0123456789')));

  if q.stage = 'age' then
    if t !~ '^[0-9]{1,3}$' or t::int > 120 then
      return jsonb_build_object('error','invalid_age','q_key', q.q_key,'question_ar', q.text_ar);
    end if;
    insert into public.clinical_dx_answers(session_id, q_key, answer) values (p_session, p_q_key, t);
    update public.clinical_dx_sessions set age_years = t::int where id = p_session;
    return public.clinical_dx_advance_v0(p_session);
  end if;

  a := case when t in ('yes','y','نعم','ايوه','أيوه','اه','آه') then 'yes'
            when t in ('no','n','لا','لأ') then 'no'
            when t in ('unknown','مش عارف','مش عارفة','لا اعرف','لا أعرف') then 'unknown' end;
  if a is null then
    return jsonb_build_object('error','invalid_answer','q_key', q.q_key,'question_ar', q.text_ar);
  end if;
  insert into public.clinical_dx_answers(session_id, q_key, answer) values (p_session, p_q_key, a);

  if a = 'unknown' and not s.unknown_once then
    update public.clinical_dx_sessions set unknown_once = true where id = p_session;
    return jsonb_build_object('session_id', p_session,'status','active','q_key', q.q_key,
             'question_ar', q.text_ar,'help_ar', coalesce(q.help_ar,'حاول تجاوب بنعم أو لا'),'input','yes_no_unknown');
  end if;
  update public.clinical_dx_sessions
     set facts = facts || jsonb_build_object(q.fact_key, case a when 'unknown' then 'unsure' else a end)
   where id = p_session;
  return public.clinical_dx_advance_v0(p_session);
end $$;

-- service_role only, same as the existing clinical functions
alter table public.clinical_dx_questions enable row level security;
alter table public.clinical_dx_outcomes  enable row level security;
alter table public.clinical_dx_sessions  enable row level security;
alter table public.clinical_dx_answers   enable row level security;
revoke all on public.clinical_dx_questions, public.clinical_dx_outcomes,
              public.clinical_dx_sessions, public.clinical_dx_answers from public, anon, authenticated;
revoke all on function public.clinical_dx_advance_v0(uuid) from public, anon, authenticated;
revoke all on function public.clinical_dx_start_v0(text, boolean) from public, anon, authenticated;
revoke all on function public.clinical_dx_answer_v0(uuid, text, text) from public, anon, authenticated;
grant execute on function public.clinical_dx_start_v0(text, boolean) to service_role;
grant execute on function public.clinical_dx_answer_v0(uuid, text, text) to service_role;

insert into public.clinical_dx_questions
 (tree_key, q_key, stage, ref_key, fact_key, text_ar, help_ar, min_age, max_age, deferred, sort_order)
select 'headache_fig_6_2', v.* from (values
 ('age','age','age','age','عمر المريض كام سنة؟ (اكتب رقم)',null,null::int,null::int,false,0),
 ('f_child','flag','rf1a','child_danger','هل فيه تيبّس في الرقبة، أو سخونية عالية، أو طفح جلدي؟',null,null,11,false,1),
 ('f_trauma','flag','rf2a','trauma','هل حصلت خبطة أو إصابة خلال آخر 3 شهور والصداع جه بعدها؟',null,null,null,false,2),
 ('f_nausea','flag','rf3a','nausea','هل فيه غثيان أو قيء؟','غثيان يعني إحساس إنك عايز ترجّع',null,null,true,3),
 ('f_neuro','flag','rf3b','neuro','هل فيه أعراض عصبية، خصوصًا تغيّر في الوعي؟','مثلًا لخبطة أو نعاس غير طبيعي أو إغماء',null,null,false,4),
 ('f_sudden','flag','rf3c','sudden','هل الصداع بدأ فجأة جدًا أو بدأ بشدة؟',null,null,null,false,5),
 ('f_new50','flag','rf3d','new_severe','هل ده صداع جديد عليك أو شديد؟',null,51,null,false,6),
 ('f_worse','flag','rf3e','progressive','هل الصداع بيزيد سوء مع الوقت؟',null,null,null,false,7),
 ('f_analg','flag','rf4a','no_analgesic','هل أخدت مسكن والصداع ما استجابش؟','لو ما أخدتش أي مسكن جاوب: لا',null,null,false,8),
 ('n_inf','node','inf','infection','هل فيه علامات عدوى؟','مثلًا سخونية أو أعراض برد',null,null,false,20),
 ('n_newsev','node','newsev','new_severe','هل ده صداع جديد وشديد؟',null,null,null,false,21),
 ('n_unilat','node','unilat','unilateral','هل الألم في ناحية واحدة من الراس؟',null,null,null,false,22),
 ('n_dull','node','dull','dull_band','هل الألم تقيل وضاغط زي رباط حوالين الراس؟',null,null,null,false,23),
 ('n_naus_d','node','nausea_dull','nausea','هل فيه غثيان أو قيء؟',null,null,null,false,24),
 ('n_stress','node','stressed','stress','هل الألم بيزيد مع التوتر والضغط؟',null,null,null,false,25),
 ('n_throb','node','throb','throbbing','هل الألم نابض (بيدق)؟',null,null,null,false,26),
 ('n_naus_t','node','nausea_throb','nausea','هل فيه غثيان أو قيء؟',null,null,null,false,27),
 ('n_fam','node','famhx','family_migraine','هل حد في العيلة عنده صداع نصفي؟',null,null,null,false,28),
 ('n_morning','node','morning','morning_worse','هل الألم أسوأ الصبح؟',null,null,null,false,29),
 ('n_lasts','node','lasts','under_3_days','هل الألم بيستمر أقل من 3 أيام؟',null,null,null,false,30),
 ('n_orbital','node','orbital','orbital_tearing','هل فيه ألم حوالين العين ومعاه دموع؟',null,null,null,false,31),
 ('n_temples','node','temples','temples_tender','هل الصدغين بيوجعوا عند اللمس؟',null,null,null,false,32)
) as v(q_key, stage, ref_key, fact_key, text_ar, help_ar, min_age, max_age, deferred, sort_order);

insert into public.clinical_dx_outcomes (tree_key, node_key, title_ar, disposition, note_ar, rule_source)
select 'headache_fig_6_2', v.* from (values
 ('o_treat_child','علاج','treat',null,'figure'),
 ('o_refer_child','تحويل للطبيب','refer',null,'figure'),
 ('o_refer_sin_a','تحويل: اشتباه سبب خطير','refer',null,'figure'),
 ('o_refer_sin_b','تحويل: اشتباه سبب خطير','refer',null,'figure'),
 ('o_refer_sin_c','تحويل: اشتباه سبب خطير','refer',null,'figure'),
 ('o_refer_temples','تحويل للطبيب','refer',null,'figure'),
 ('o_migraine','احتمال صداع نصفي','unspecified','الشكل لا يحدد التصرف','figure'),
 ('o_tension','احتمال صداع توتري','unspecified','الشكل لا يحدد التصرف','figure'),
 ('o_cluster','احتمال صداع عنقودي: راجع الطبيب','refer','التحويل إضافة أمان في النموذج','prototype_safety_rule'),
 ('o_gca','اشتباه التهاب الشريان الصدغي: طبيب في نفس اليوم','refer','التحويل العاجل إضافة أمان في النموذج','prototype_safety_rule')
) as v(node_key, title_ar, disposition, note_ar, rule_source);

