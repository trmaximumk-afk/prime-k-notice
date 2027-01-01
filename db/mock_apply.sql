-- 일요일 미니모의고사 신청(2027-01-01 원장 지시). 온빛 Supabase, primek_ 접두 독립 표.
-- 바깥(anon)은 표에 직접 못 들어가고 아래 함수로만 신청·조회·수정한다. 원장 키 확인은 겨울특강 primek_winter_check를 같이 쓴다.
create table if not exists public.primek_mock_applications (
  id bigserial primary key,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  exam_date date not null,
  student_name text not null check (char_length(student_name) between 1 and 20),
  school text not null check (char_length(school) between 1 and 40),
  phone text not null check (phone ~ '^01[0-9]{8,9}$'),
  math_level text not null check (math_level in ('상','하')),
  question text check (question is null or char_length(question) <= 300),
  status text not null default '신청' check (status in ('신청','취소')),
  consent_at timestamptz not null,
  unique (exam_date, phone, student_name)
);
alter table public.primek_mock_applications enable row level security;
revoke all on public.primek_mock_applications from anon, authenticated;
revoke all on sequence public.primek_mock_applications_id_seq from anon, authenticated;

create or replace function public.primek_mock_apply(p jsonb)
returns json language plpgsql security definer set search_path = public as $$
declare v_ph text; v_d date; v_upd boolean; v_recent int;
begin
  if p is null or jsonb_typeof(p) <> 'object' then return json_build_object('ok', false, 'error', 'invalid'); end if;
  if coalesce((p->>'consent')::boolean, false) is not true then return json_build_object('ok', false, 'error', 'consent'); end if;
  v_d := (p->>'exam_date')::date;
  -- 시험 날 입실 시각(10:00)에 저절로 마감. 신청은 시험 21일 전부터, 일요일만.
  if v_d is null or extract(dow from v_d) <> 0 or v_d > (now() at time zone 'Asia/Seoul')::date + 21 then return json_build_object('ok', false, 'error', 'date'); end if;
  if (now() at time zone 'Asia/Seoul') >= v_d + time '10:00' then return json_build_object('ok', false, 'error', 'closed'); end if;
  v_ph := regexp_replace(coalesce(p->>'phone', ''), '[^0-9]', '', 'g');
  if v_ph !~ '^01[0-9]{8,9}$' then return json_build_object('ok', false, 'error', 'phone'); end if;
  select count(*) into v_recent from primek_mock_applications where updated_at > now() - interval '1 hour';
  if v_recent >= 60 then return json_build_object('ok', false, 'error', 'busy'); end if;
  insert into primek_mock_applications as a (exam_date, student_name, school, phone, math_level, question, consent_at)
  values (v_d, btrim(coalesce(p->>'student_name','')), btrim(coalesce(p->>'school','')), v_ph, p->>'math_level',
          nullif(btrim(coalesce(p->>'question','')),''), now())
  on conflict (exam_date, phone, student_name) do update set
    school = excluded.school, math_level = excluded.math_level, question = excluded.question,
    status = '신청', consent_at = now(), updated_at = now()
  returning (xmax <> 0) into v_upd;
  return json_build_object('ok', true, 'updated', v_upd);
exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
  return json_build_object('ok', false, 'error', 'invalid');
end $$;

create or replace function public.primek_mock_admin_list(p_key text, p_date date)
returns json language plpgsql security definer set search_path = public as $$
declare v text := primek_winter_check(p_key);
begin
  if v <> 'ok' then return json_build_object('ok', false, 'error', v); end if;
  return json_build_object('ok', true, 'rows', (select coalesce(json_agg(t order by t.created_at), '[]'::json) from (
    select id, created_at, updated_at, exam_date, student_name, school, phone, math_level, question, status
    from primek_mock_applications where exam_date = p_date) t));
end $$;

create or replace function public.primek_mock_admin_update(p_key text, p_id bigint, p_status text)
returns json language plpgsql security definer set search_path = public as $$
declare v text := primek_winter_check(p_key);
begin
  if v <> 'ok' then return json_build_object('ok', false, 'error', v); end if;
  update primek_mock_applications set status = p_status, updated_at = now() where id = p_id;
  return json_build_object('ok', found);
exception when check_violation or not_null_violation then return json_build_object('ok', false, 'error', 'invalid');
end $$;

revoke all on function public.primek_mock_apply(jsonb) from public;
revoke all on function public.primek_mock_admin_list(text,date) from public;
revoke all on function public.primek_mock_admin_update(text,bigint,text) from public;
grant execute on function public.primek_mock_apply(jsonb) to anon, authenticated;
grant execute on function public.primek_mock_admin_list(text,date) to anon, authenticated;
grant execute on function public.primek_mock_admin_update(text,bigint,text) to anon, authenticated;

-- 신청서에 적은 보관 기한(시험 뒤 28일 = 1회는 1/31)이 지나면 저절로 지운다. 매일 15:10 UTC(0:10 KST).
select cron.schedule('primek_mock_cleanup','10 15 * * *',$$delete from public.primek_mock_applications where exam_date < (now() at time zone 'Asia/Seoul')::date - 28$$);
