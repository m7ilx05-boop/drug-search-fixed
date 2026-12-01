-- clinical_dx: question order now follows the figure.
-- Before: age -> ALL red-flag questions -> tree. Now: age -> immediate (rank 0) flag -> tree questions in figure order
-- -> remaining safety (red-flag) questions only once the tree reaches a normal outcome -> result.
-- Flags still override the tree outcome (tree_result is kept in the result). Tree data and outcomes are unchanged.
create or replace function public.clinical_dx_advance_v0(p_id uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  s public.clinical_dx_sessions; q public.clinical_dx_questions; o public.clinical_dx_outcomes;
  res jsonb; tres jsonb; flags jsonb; cur text; start_key text; nkind text; ans text; nxt text;
  path jsonb := '[]'; hops int := 0; stopped boolean := false;
begin
  select * into s from public.clinical_dx_sessions where id = p_id;
  select start_node_key into start_key from public.clinical_decision_trees where tree_key = s.tree_key;

  if s.age_years is null then
    select * into q from public.clinical_dx_questions where tree_key = s.tree_key and stage = 'age';
    if not found then raise exception 'no age question for tree %', s.tree_key; end if;
  else
    -- 1) immediate (rank 0) flag: stop at once if positive or unsure, else ask it right after age
    if exists (
      select 1 from public.clinical_dx_questions d
      join public.clinical_decision_red_flags f on f.tree_key = d.tree_key and f.flag_key = d.ref_key
      where d.tree_key = s.tree_key and d.stage = 'flag' and f.urgency_rank = 0
        and s.facts ->> d.fact_key in ('yes','unsure')) then
      stopped := true;
    else
      select d.* into q from public.clinical_dx_questions d
      join public.clinical_decision_red_flags f on f.tree_key = d.tree_key and f.flag_key = d.ref_key
      where d.tree_key = s.tree_key and d.stage = 'flag' and f.urgency_rank = 0
        and s.age_years >= coalesce(d.min_age, 0) and s.age_years <= coalesce(d.max_age, 200)
        and not s.facts ? d.fact_key
      order by d.sort_order limit 1;
    end if;

    -- 2) walk the figure, asking each node question in order
    if not stopped and q.q_key is null then
      cur := start_key;
      loop
        hops := hops + 1;
        if hops > 50 then raise exception 'tree loop'; end if;
        select kind into nkind from public.clinical_decision_tree_nodes where tree_key = s.tree_key and node_key = cur;
        exit when nkind = 'outcome';
        if cur = start_key then
          -- headache start node is the age split; the figure leaves exactly 12 and 50 uncovered
          if s.age_years in (12, 50) then
            tres := jsonb_build_object('kind','safety_rule','disposition','refer','rule','age_gap_in_figure',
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
            tres := jsonb_build_object('kind','safety_rule','disposition','refer','rule','unsure_answer',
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
          tres := jsonb_build_object('kind','safety_rule','disposition','refer','rule','no_branch_in_figure',
                   'title_ar','تحويل للطبيب: الشكل لا يحدد مسارًا لهذه الإجابة');
          exit;
        end if;
        cur := nxt;
      end loop;

      if tres is null and q.q_key is null then
        select * into o from public.clinical_dx_outcomes where tree_key = s.tree_key and node_key = cur;
        if not found then raise exception 'no outcome mapping for node %', cur; end if;
        tres := jsonb_build_object('kind','tree_outcome','node', cur, 'disposition', o.disposition,
                 'title_ar', o.title_ar, 'note_ar', o.note_ar, 'rule_source', o.rule_source);
        -- 3) tree reached a normal outcome: ask the remaining red-flag questions before the result
        select d.* into q from public.clinical_dx_questions d
        join public.clinical_decision_red_flags f on f.tree_key = d.tree_key and f.flag_key = d.ref_key
        where d.tree_key = s.tree_key and d.stage = 'flag'
          and s.age_years >= coalesce(d.min_age, 0) and s.age_years <= coalesce(d.max_age, 200)
          and not s.facts ? d.fact_key
        order by f.urgency_rank, d.sort_order limit 1;
      end if;
    end if;

    -- 4) nothing left to ask: red flags override the tree outcome (deferred nausea only without a migraine result)
    if q.q_key is null then
      select jsonb_agg(jsonb_build_object('flag_key', f.flag_key, 'reason', f.reason, 'timeframe', f.timeframe,
               'timeframe_assumed', f.timeframe_assumed, 'urgency_rank', f.urgency_rank,
               'answer', s.facts ->> d.fact_key) order by f.urgency_rank, d.sort_order)
        into flags
      from public.clinical_dx_questions d
      join public.clinical_decision_red_flags f on f.tree_key = d.tree_key and f.flag_key = d.ref_key
      where d.tree_key = s.tree_key and d.stage = 'flag'
        and s.age_years >= coalesce(d.min_age, 0) and s.age_years <= coalesce(d.max_age, 200)
        and (s.facts ->> d.fact_key = 'unsure'
             or (s.facts ->> d.fact_key = 'yes' and (not d.deferred or (tres ->> 'node') is distinct from 'o_migraine')));
      if flags is not null then
        res := jsonb_build_object('kind','red_flag','disposition','refer',
                 'title_ar','لازم تحويل للطبيب (علامة خطر)','flags', flags);
        if tres is not null then res := res || jsonb_build_object('tree_result', tres); end if;
      else
        res := tres;
      end if;
      if res is not null and jsonb_array_length(path) > 0 then res := res || jsonb_build_object('path', path); end if;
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
