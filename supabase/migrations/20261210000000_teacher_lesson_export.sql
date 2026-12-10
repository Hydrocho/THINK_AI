begin;

create index think_chat_turns_lesson_student_class_idx
  on public.think_chat_turns (lesson_id, student_id, class_id, created_at, id);

create function public.teacher_lesson_export(p_lesson uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  actor uuid := auth.uid();
  topic public.lesson_plans%rowtype;
  result jsonb;
begin
  if not exists (select 1 from public.profiles where id = actor and role = 'teacher' and approval_status = 'approved') then
    raise exception '승인된 교사만 다운로드할 수 있습니다.' using errcode = '42501';
  end if;

  select l.* into topic from public.lesson_plans l
  where l.id = p_lesson and exists (
    select 1 from public.class_projects cp join public.classes c on c.id = cp.class_id
    where cp.source_version_id = l.project_version_id and c.teacher_id = actor
  );
  if not found then
    raise exception '담당 학급에 연결된 주제가 아닙니다.' using errcode = '42501';
  end if;

  with linked as (
    select c.*, c.grade_number::text || lpad(c.class_number::text, 2, '0') as prefix
    from public.classes c where exists (
      select 1 from public.class_projects cp
      where cp.class_id = c.id and cp.source_version_id = topic.project_version_id
    )
  ), roster as (
    select s.student_number, s.student_name, s.auth_user_id, c.grade_number, c.class_number,
      array_agg(c.id order by c.id) as class_ids,
      -- Older responses carry only the lesson and student number.
      not exists (select 1 from linked other where other.prefix = c.prefix and other.teacher_id <> actor) as legacy_allowed
    from linked c join public.student_accounts s on left(s.student_number, 3) = c.prefix
    where c.teacher_id = actor
    group by s.student_number, s.student_name, s.auth_user_id, c.prefix, c.grade_number, c.class_number
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'className', format('%s학년 %s반', s.grade_number, s.class_number),
    'studentNumber', s.student_number, 'studentName', s.student_name,
    'answers', answers.by_stage, 'questions', chat.questions
  ) order by s.grade_number, s.class_number, s.student_number), '[]'::jsonb)
  into result from roster s
  cross join lateral (
    select jsonb_object_agg(stage, case when current_work.saved then current_work.body else old.content end) as by_stage
    from unnest(array['T','H','I','N','K']) stages(stage)
    left join lateral (
      select bool_or(r.revision > 0 or r.content <> '' or r.submitted_at is not null or feedback.body is not null) as saved,
        string_agg(nullif(concat_ws(E'\n', nullif(r.content, ''), feedback.body), ''), E'\n\n' order by r.class_id) as body
      from public.think_records r
      left join lateral (
        select string_agg(nullif(concat_ws(' · ',
          case when (entry->'reactions') ? 'similar' or entry->>'reaction' = 'similar' then '내 생각과 비슷해요' end,
          case when (entry->'reactions') ? 'newView' or entry->>'reaction' = 'newView' then '새로운 관점이에요' end,
          case when (entry->'reactions') ? 'curious' or entry->>'reaction' = 'curious' then '더 궁금해요' end,
          case when entry->>'recommended' = 'true' then '추천' end,
          nullif(entry->>'comment', '')), ''), E'\n' order by key) as body
        from jsonb_each(case when r.stage = 'H' and jsonb_typeof(r.metadata->'feedback') = 'object'
          then r.metadata->'feedback' else '{}'::jsonb end) as f(key, entry)
      ) feedback on true
      where r.lesson_id = p_lesson and r.class_id = any(s.class_ids)
        and r.student_id = s.auth_user_id and r.stage = stages.stage
    ) current_work on true
    left join public.think_stage_responses old on s.legacy_allowed and old.lesson_plan_id = p_lesson
      and old.student_number = s.student_number and old.stage_code = stages.stage
  ) answers
  cross join lateral (
    select string_agg(t.question, E'\n' order by t.created_at, t.id) as questions
    from public.think_chat_turns t where t.lesson_id = p_lesson and t.class_id = any(s.class_ids)
      and t.student_id = s.auth_user_id
  ) chat;
  return jsonb_build_object('title', topic.title, 'students', result);
end;
$$;
revoke all on function public.teacher_lesson_export(uuid) from public, anon;
grant execute on function public.teacher_lesson_export(uuid) to authenticated;
commit;
