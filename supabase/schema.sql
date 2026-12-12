-- 회복루틴 데이터베이스 구조 (Supabase / PostgreSQL)
-- 표 3개, 접근 권한(RLS), 개인 코드로만 기록을 읽고 쓰는 함수 3개

create table public.users (
  id uuid primary key default gen_random_uuid(),
  access_code text not null unique check (char_length(access_code) >= 8),
  name text not null,
  level int not null default 1 check (level between 1 and 2),
  created_at timestamptz not null default now()
);

create table public.exercises (
  id int primary key,
  time_slot text not null check (time_slot in ('morning','lunch','evening')),
  title text not null,
  description text not null,
  image_url text,
  video_url text,
  level int not null default 1 check (level between 1 and 2),
  sort_order int not null default 1
);

create table public.exercise_logs (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.users(id) on delete cascade,
  log_date date not null,
  time_slot text not null check (time_slot in ('morning','lunch','evening')),
  pain text check (pain in ('괜찮아요','조금 아파요','많이 아파요')),
  created_at timestamptz not null default now(),
  unique (user_id, log_date, time_slot)
);
create index exercise_logs_user_date_idx on public.exercise_logs (user_id, log_date);

-- 접근 권한: 어르신 정보와 기록 표는 직접 열 수 없고, 운동 안내만 읽기 가능
alter table public.users enable row level security;
alter table public.exercises enable row level security;
alter table public.exercise_logs enable row level security;

revoke all on public.users, public.exercise_logs from anon, authenticated;
revoke all on public.exercises from anon, authenticated;
grant select on public.exercises to anon, authenticated;
create policy "exercises are readable by everyone" on public.exercises
  for select to anon, authenticated using (true);

-- 개인 코드가 맞을 때만 이번 주 기록을 돌려줌
create or replace function public.rr_status(p_code text)
returns json language plpgsql stable security definer set search_path = '' as $$
declare
  v_user public.users;
  v_today date := (now() at time zone 'Asia/Seoul')::date;
  v_monday date := v_today - (extract(isodow from v_today)::int - 1);
begin
  select * into v_user from public.users where access_code = p_code;
  if not found then return null; end if;
  return json_build_object(
    'name', v_user.name,
    'level', v_user.level,
    'today', v_today,
    'week_start', v_monday,
    'logs', coalesce((
      select json_agg(json_build_object('log_date', l.log_date, 'time_slot', l.time_slot, 'pain', l.pain) order by l.log_date, l.time_slot)
      from public.exercise_logs l
      where l.user_id = v_user.id and l.log_date between v_monday and v_monday + 6
    ), '[]'::json)
  );
end $$;

-- '했어요' 기록 (날짜는 서버가 한국 시간으로 정함)
create or replace function public.rr_log_exercise(p_code text, p_slot text)
returns json language plpgsql volatile security definer set search_path = '' as $$
declare
  v_id uuid;
begin
  if p_slot not in ('morning','lunch','evening') then raise exception 'invalid slot'; end if;
  select id into v_id from public.users where access_code = p_code;
  if v_id is null then return null; end if;
  insert into public.exercise_logs (user_id, log_date, time_slot)
  values (v_id, (now() at time zone 'Asia/Seoul')::date, p_slot)
  on conflict (user_id, log_date, time_slot) do nothing;
  return public.rr_status(p_code);
end $$;

-- 운동 후 몸 상태 기록
create or replace function public.rr_set_pain(p_code text, p_slot text, p_pain text)
returns json language plpgsql volatile security definer set search_path = '' as $$
declare
  v_id uuid;
begin
  if p_slot not in ('morning','lunch','evening') then raise exception 'invalid slot'; end if;
  if p_pain is not null and p_pain not in ('괜찮아요','조금 아파요','많이 아파요') then raise exception 'invalid pain'; end if;
  select id into v_id from public.users where access_code = p_code;
  if v_id is null then return null; end if;
  update public.exercise_logs set pain = p_pain
  where user_id = v_id and log_date = (now() at time zone 'Asia/Seoul')::date and time_slot = p_slot;
  return public.rr_status(p_code);
end $$;

revoke execute on function public.rr_status(text), public.rr_log_exercise(text, text), public.rr_set_pain(text, text, text) from public;
grant execute on function public.rr_status(text), public.rr_log_exercise(text, text), public.rr_set_pain(text, text, text) to anon, authenticated;
