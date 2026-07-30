--
-- PostgreSQL database dump
--


-- Dumped from database version 17.6
-- Dumped by pg_dump version 18.4

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: public; Type: SCHEMA; Schema: -; Owner: -
--



--
-- Name: SCHEMA public; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON SCHEMA public IS 'standard public schema';


--
-- Name: activity_leaderboard(text, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.activity_leaderboard(p_activity_slug text, p_limit integer DEFAULT 20) RETURNS TABLE(rank bigint, display_name text, grade integer, class_number integer, best_score integer, best_difficulty text, is_me boolean)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  with best as (
    select distinct on (s.student_id)
      s.student_id, s.display_name, s.grade, s.class_number, s.score, s.difficulty
    from public.activity_scores s
    where s.activity_slug = p_activity_slug
    order by s.student_id, s.score desc, s.created_at asc
  )
  select
    row_number() over (order by b.score desc, b.display_name asc) as rank,
    b.display_name,
    b.grade,
    b.class_number,
    b.score      as best_score,
    b.difficulty as best_difficulty,
    exists (
      select 1 from public.students me
      where me.id = b.student_id and me.profile_id = auth.uid()
    ) as is_me
  from best b
  order by b.score desc, b.display_name asc
  limit greatest(1, least(p_limit, 100));
$$;


--
-- Name: check_student_roster(integer, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_student_roster(p_school_year integer, p_student_code text, p_name text) RETURNS boolean
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  select exists (
    select 1
    from student_roster
    where school_year = p_school_year
      and student_code = p_student_code
      and name = btrim(p_name)
  );
$$;


--
-- Name: clear_must_change_password(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.clear_must_change_password() RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  update public.profiles
  set must_change_password = false
  where id = auth.uid();
$$;


--
-- Name: get_class_birthday_stats(integer, integer, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_class_birthday_stats(p_year integer, p_grade integer, p_class integer) RETURNS TABLE(birthday_month smallint, birthday_day smallint, cnt integer)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  v_role  text;
  v_ok    boolean := false;
begin
  -- 역할 확인
  select role into v_role from public.profiles where id = auth.uid() limit 1;

  if v_role = 'admin' then
    v_ok := true;
  elsif v_role = 'teacher' then
    v_ok := public.teacher_has_class(p_grade, p_class);
  elsif v_role = 'student' then
    v_ok := exists (
      select 1 from public.students
       where profile_id = auth.uid()
         and school_year = p_year
         and grade       = p_grade
         and class_number= p_class
    );
  end if;

  if not v_ok then
    return; -- 빈 결과
  end if;

  return query
    select cb.birthday_month,
           cb.birthday_day,
           count(*)::int as cnt
      from public.class_birthdays cb
     where cb.school_year  = p_year
       and cb.grade        = p_grade
       and cb.class_number = p_class
     group by cb.birthday_month, cb.birthday_day
     order by cb.birthday_month, cb.birthday_day;
end;
$$;


--
-- Name: handle_new_auth_user(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.handle_new_auth_user() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  meta_login_id     text := nullif(trim(new.raw_user_meta_data->>'login_id'), '');
  meta_name         text := coalesce(nullif(trim(new.raw_user_meta_data->>'name'), ''), '이름 미입력');
  meta_role         text := new.raw_user_meta_data->>'role';
  meta_school_year  integer := nullif(new.raw_user_meta_data->>'school_year', '')::integer;
  meta_student_code text := nullif(trim(new.raw_user_meta_data->>'student_code'), '');
  safe_role         text;
  r                 student_roster%rowtype;
begin
  -- 가입자가 스스로 admin 이 되는 것을 차단한다.
  safe_role := case
    when meta_role in ('teacher', 'student', 'general') then meta_role
    else 'general'
  end;

  if safe_role = 'student' then
    -- 명렬표 매칭(학번 + 이름). 일치해야 가입 허용 + 자동 승인.
    select * into r
    from student_roster sr
    where sr.school_year = meta_school_year
      and sr.student_code = meta_student_code
      and sr.name = meta_name
    limit 1;

    if not found then
      raise exception '명렬표에서 일치하는 학생을 찾을 수 없습니다.';
    end if;

    insert into profiles (id, login_id, name, role, status, email)
    values (
      new.id,
      coalesce(meta_login_id, r.school_year::text || r.student_code),
      r.name,                                  -- 이름은 명렬표 기준(권위)
      'student',
      'approved',                              -- 명렬표 일치 → 자동 승인
      new.email
    )
    on conflict (id) do nothing;

    insert into students (
      profile_id, school_year, student_code, student_login_id,
      grade, class_number, student_number
    )
    values (
      new.id, r.school_year, r.student_code, r.school_year::text || r.student_code,
      r.grade, r.class_number, r.student_number
    )
    on conflict (profile_id) do nothing;

  else
    -- 교사/일반: 항상 승인 대기로 시작.
    insert into profiles (id, login_id, name, role, status, email)
    values (
      new.id,
      coalesce(meta_login_id, new.email),
      meta_name,
      safe_role,
      'pending',
      new.email
    )
    on conflict (id) do nothing;
  end if;

  return new;
end;
$$;


--
-- Name: is_admin(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.is_admin() RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  select exists (
    select 1 from public.profiles
    where id = auth.uid()
      and role = 'admin'
      and status = 'approved'
  );
$$;


--
-- Name: is_group_member(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.is_group_member(p_group_id uuid) RETURNS boolean
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  select exists (
    select 1 from public.study_group_members
    where group_id = p_group_id
      and profile_id = auth.uid()
  );
$$;


--
-- Name: is_staff(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.is_staff() RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  select exists (
    select 1 from public.profiles
    where id = auth.uid()
      and status = 'approved'
      and role in ('teacher', 'admin')
  );
$$;


--
-- Name: notify_feedback_received(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.notify_feedback_received() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  admin_id uuid;
begin
  for admin_id in
    select id from public.profiles where role = 'admin' and status = 'approved'
  loop
    insert into public.notifications
      (recipient_profile_id, type, title, body, ref_table, ref_id)
    values
      (admin_id, 'feedback_received', '새 건의 사항', new.title,
       'feedback', new.id::text);
  end loop;
  return new;
end;
$$;


--
-- Name: notify_feedback_replied(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.notify_feedback_replied() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  msg text;
begin
  if new.status in ('resolved', 'rejected')
     and (old.status is distinct from new.status)
  then
    msg := coalesce(new.admin_reply, '(답변 없음)');
    insert into public.notifications
      (recipient_profile_id, type, title, body, ref_table, ref_id)
    values
      (new.profile_id, 'feedback_replied',
       case new.status when 'resolved' then '건의 처리 완료' else '건의 처리 결과' end,
       msg, 'feedback', new.id::text);
  end if;
  return new;
end;
$$;


--
-- Name: notify_response_locked(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.notify_response_locked() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  stu_profile_id uuid;
  title_text text;
begin
  if old.locked_at is null and new.locked_at is not null then
    select profile_id into stu_profile_id
      from public.students where id = new.student_id;
    if stu_profile_id is not null then
      title_text := coalesce(new.activity_slug, '활동') || ' 성찰 마감';
      insert into public.notifications
        (recipient_profile_id, type, title, body, ref_table, ref_id)
      values
        (stu_profile_id, 'response_locked', title_text,
         '담당 교사가 이 활동 성찰을 마감했습니다. 더 이상 수정할 수 없습니다.',
         'activity_responses', new.id::text);
    end if;
  end if;
  return new;
end;
$$;


--
-- Name: set_activity_overviews_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_activity_overviews_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin
  new.updated_at = now();
  return new;
end;
$$;


--
-- Name: set_bingo_rooms_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_bingo_rooms_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin
  new.updated_at = now();
  return new;
end;
$$;


--
-- Name: set_daily_schedule_meta_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_daily_schedule_meta_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin
  new.updated_at = now();
  return new;
end;
$$;


--
-- Name: set_progress_tracker_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_progress_tracker_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin
  new.updated_at = now();
  return new;
end;
$$;


--
-- Name: set_reflection_priority_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_reflection_priority_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin
  new.updated_at = now();
  return new;
end;
$$;


--
-- Name: set_sebteuk_drafts_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_sebteuk_drafts_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin
  new.updated_at = now();
  return new;
end;
$$;


--
-- Name: set_study_groups_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_study_groups_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin new.updated_at = now(); return new; end;
$$;


--
-- Name: set_survey_response_kind(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_survey_response_kind() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  if new.respondent_kind is null then
    select p.role into new.respondent_kind
    from public.profiles p
    where p.id = new.profile_id;
  end if;
  return new;
end;
$$;


--
-- Name: set_surveys_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_surveys_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin new.updated_at = now(); return new; end;
$$;


--
-- Name: set_teacher_student_notes_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_teacher_student_notes_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin
  new.updated_at = now();
  return new;
end;
$$;


--
-- Name: set_teacher_unit_overrides_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_teacher_unit_overrides_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin
  new.updated_at = now();
  return new;
end;
$$;


--
-- Name: set_user_settings_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_user_settings_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin
  new.updated_at = now();
  return new;
end;
$$;


--
-- Name: student_can_see_teacher_override(uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.student_can_see_teacher_override(p_teacher_profile_id uuid, p_subject text) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  select exists (
    select 1
      from public.students s
      join public.teachers t on t.profile_id = p_teacher_profile_id
      join public.teacher_permissions tp on tp.teacher_id = t.id
     where s.profile_id   = auth.uid()
       and tp.grade        = s.grade
       and tp.class_number = s.class_number
       and tp.subject      = p_subject
  );
$$;


--
-- Name: submit_activity_score(text, text, text, integer, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.submit_activity_score(p_activity_slug text, p_subject text, p_difficulty text, p_score integer, p_meta jsonb DEFAULT '{}'::jsonb) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  v_student public.students%rowtype;
  v_name    text;
  v_id      uuid;
begin
  if p_score is null or p_score < 0 then
    raise exception 'invalid score';
  end if;

  select s.* into v_student
  from public.students s
  where s.profile_id = auth.uid();

  if not found then
    raise exception 'not a student';   -- 학생만 랭킹에 기록
  end if;

  select pr.name into v_name from public.profiles pr where pr.id = auth.uid();

  insert into public.activity_scores (
    student_id, activity_slug, subject, difficulty, score,
    display_name, school_year, grade, class_number, student_number, meta
  ) values (
    v_student.id, p_activity_slug, p_subject, p_difficulty, p_score,
    coalesce(v_name, '학생'), v_student.school_year, v_student.grade,
    v_student.class_number, v_student.student_number, coalesce(p_meta, '{}'::jsonb)
  )
  returning id into v_id;

  return v_id;
end;
$$;


--
-- Name: submit_class_birthday(integer, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.submit_class_birthday(p_month integer, p_day integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  v_student record;
begin
  if p_month is null or p_month < 1 or p_month > 12 then
    raise exception '월은 1~12 사이여야 합니다.' using errcode = '22023';
  end if;
  if p_day is null or p_day < 1 or p_day > 31 then
    raise exception '일은 1~31 사이여야 합니다.' using errcode = '22023';
  end if;

  -- 호출 학생 찾기 (학생이 아니면 NULL → 명시 에러)
  select id, school_year, grade, class_number
    into v_student
    from public.students
   where profile_id = auth.uid()
   limit 1;

  if v_student.id is null then
    raise exception '학생 계정으로만 등록할 수 있습니다.' using errcode = '42501';
  end if;

  insert into public.class_birthdays (
    student_id, birthday_month, birthday_day,
    school_year, grade, class_number, updated_at
  )
  values (
    v_student.id, p_month, p_day,
    v_student.school_year, v_student.grade, v_student.class_number, now()
  )
  on conflict (student_id) do update
    set birthday_month = excluded.birthday_month,
        birthday_day   = excluded.birthday_day,
        -- 학년이 바뀌었다면 새 학급 정보로 갱신
        school_year    = excluded.school_year,
        grade          = excluded.grade,
        class_number   = excluded.class_number,
        updated_at     = now();
end;
$$;


--
-- Name: teacher_can_see_profile(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.teacher_can_see_profile(p_profile_id uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  select exists (
    select 1
    from public.students s
    where s.profile_id = p_profile_id
      and public.teacher_has_class(s.grade, s.class_number)
  );
$$;


--
-- Name: teacher_has_class(integer, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.teacher_has_class(p_grade integer, p_class integer) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  select exists (
    select 1
    from public.teachers t
    join public.profiles pr on pr.id = t.profile_id
    join public.teacher_permissions tp on tp.teacher_id = t.id
    where t.profile_id = auth.uid()
      and pr.status = 'approved'
      and tp.grade = p_grade
      and tp.class_number = p_class
  );
$$;


--
-- Name: teacher_has_class_subject(integer, integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.teacher_has_class_subject(p_grade integer, p_class integer, p_subject text) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  select exists (
    select 1
    from public.teachers t
    join public.profiles pr on pr.id = t.profile_id
    join public.teacher_permissions tp on tp.teacher_id = t.id
    where t.profile_id = auth.uid()
      and pr.status = 'approved'
      and tp.grade = p_grade
      and tp.class_number = p_class
      and (p_subject is null or tp.subject = p_subject)
  );
$$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: activities; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.activities (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    slug text NOT NULL,
    title text NOT NULL,
    description text,
    subject text,
    activity_type text,
    created_at timestamp with time zone DEFAULT now(),
    content_blocks jsonb
);


--
-- Name: activity_overviews; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.activity_overviews (
    slug text NOT NULL,
    overview text DEFAULT ''::text NOT NULL,
    updated_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: activity_responses; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.activity_responses (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    activity_id uuid,
    student_id uuid NOT NULL,
    session_id uuid,
    teacher_id uuid,
    school_year integer NOT NULL,
    grade integer NOT NULL,
    class_number integer NOT NULL,
    student_number integer NOT NULL,
    subject text,
    activity_slug text,
    response_data jsonb DEFAULT '{}'::jsonb NOT NULL,
    reflection_data jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    student_code text,
    locked_at timestamp with time zone
);


--
-- Name: activity_scores; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.activity_scores (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    student_id uuid NOT NULL,
    activity_slug text NOT NULL,
    subject text,
    difficulty text,
    score integer NOT NULL,
    display_name text NOT NULL,
    school_year integer,
    grade integer,
    class_number integer,
    student_number integer,
    meta jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT activity_scores_score_check CHECK ((score >= 0))
);


--
-- Name: activity_visits; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.activity_visits (
    id bigint NOT NULL,
    profile_id uuid NOT NULL,
    activity_slug text NOT NULL,
    subject text,
    visited_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: activity_visits_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.activity_visits_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: activity_visits_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.activity_visits_id_seq OWNED BY public.activity_visits.id;


--
-- Name: ai_usage_log; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ai_usage_log (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    teacher_id uuid NOT NULL,
    student_id uuid,
    feature text DEFAULT 'sebteuk'::text NOT NULL,
    model text NOT NULL,
    input_tokens integer DEFAULT 0 NOT NULL,
    output_tokens integer DEFAULT 0 NOT NULL,
    cache_read_tokens integer DEFAULT 0 NOT NULL,
    cache_write_tokens integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: app_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.app_settings (
    key text NOT NULL,
    value text NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: bingo_rooms; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.bingo_rooms (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    room_code text NOT NULL,
    created_by uuid NOT NULL,
    grade integer,
    class_number integer,
    status text DEFAULT 'active'::text NOT NULL,
    state jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    group_id uuid,
    CONSTRAINT bingo_rooms_status_check CHECK ((status = ANY (ARRAY['active'::text, 'ended'::text])))
);


--
-- Name: class_birthdays; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.class_birthdays (
    student_id uuid NOT NULL,
    birthday_month smallint NOT NULL,
    birthday_day smallint NOT NULL,
    school_year integer NOT NULL,
    grade smallint NOT NULL,
    class_number smallint NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT class_birthdays_birthday_day_check CHECK (((birthday_day >= 1) AND (birthday_day <= 31))),
    CONSTRAINT class_birthdays_birthday_month_check CHECK (((birthday_month >= 1) AND (birthday_month <= 12)))
);


--
-- Name: TABLE class_birthdays; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.class_birthdays IS '학급 단위 생일 보드. 학생 1명당 1행. 통계 RPC만 외부 조회 가능(이름·학번 노출 X).';


--
-- Name: class_subject_permissions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.class_subject_permissions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    grade integer NOT NULL,
    class_number integer NOT NULL,
    subject text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: curriculum_units; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.curriculum_units (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    subject text NOT NULL,
    parent_id uuid,
    unit_key text NOT NULL,
    label text NOT NULL,
    depth integer NOT NULL,
    order_index integer DEFAULT 0 NOT NULL,
    content_blocks jsonb,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: daily_class_overrides; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.daily_class_overrides (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    teacher_id uuid NOT NULL,
    date date NOT NULL,
    grade integer NOT NULL,
    class_number integer NOT NULL,
    subject text NOT NULL,
    action text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT daily_class_overrides_action_check CHECK ((action = ANY (ARRAY['add'::text, 'remove'::text])))
);


--
-- Name: daily_schedule_meta; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.daily_schedule_meta (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    teacher_id uuid NOT NULL,
    date date NOT NULL,
    is_off boolean DEFAULT false NOT NULL,
    notes text DEFAULT ''::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: feedback; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.feedback (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    profile_id uuid NOT NULL,
    category text NOT NULL,
    title text NOT NULL,
    body text NOT NULL,
    status text DEFAULT 'received'::text NOT NULL,
    admin_reply text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    resolved_at timestamp with time zone,
    CONSTRAINT feedback_category_check CHECK ((category = ANY (ARRAY['bug'::text, 'activity_request'::text, 'other'::text]))),
    CONSTRAINT feedback_status_check CHECK ((status = ANY (ARRAY['received'::text, 'reviewing'::text, 'resolved'::text, 'rejected'::text])))
);


--
-- Name: general_subject_permissions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.general_subject_permissions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    profile_id uuid NOT NULL,
    subject text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: learning_progress; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.learning_progress (
    profile_id uuid NOT NULL,
    subject text NOT NULL,
    unit_key text NOT NULL,
    unit_title text NOT NULL,
    last_seen_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: legacy_reflections; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.legacy_reflections (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    student_id uuid NOT NULL,
    source_subject text,
    activity_label text NOT NULL,
    payload jsonb NOT NULL,
    legacy_created_at timestamp with time zone,
    imported_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: legacy_users_audit; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.legacy_users_audit (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    legacy_login_id text,
    legacy_name text,
    legacy_group text,
    new_profile_id uuid,
    status text,
    note text,
    imported_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: login_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.login_logs (
    id bigint NOT NULL,
    profile_id uuid NOT NULL,
    log_date date NOT NULL,
    logged_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: login_logs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.login_logs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: login_logs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.login_logs_id_seq OWNED BY public.login_logs.id;


--
-- Name: notices; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.notices (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    title text NOT NULL,
    body text NOT NULL,
    target_kind text NOT NULL,
    target_value text,
    created_by uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT notices_target_kind_check CHECK ((target_kind = ANY (ARRAY['all'::text, 'role'::text, 'class'::text, 'profile'::text])))
);


--
-- Name: notifications; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.notifications (
    id bigint NOT NULL,
    recipient_profile_id uuid NOT NULL,
    type text NOT NULL,
    title text NOT NULL,
    body text,
    ref_table text,
    ref_id text,
    read_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT notifications_type_check CHECK ((type = ANY (ARRAY['feedback_received'::text, 'feedback_replied'::text, 'response_locked'::text])))
);


--
-- Name: notifications_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.notifications_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: notifications_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.notifications_id_seq OWNED BY public.notifications.id;


--
-- Name: profiles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.profiles (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    login_id text NOT NULL,
    name text NOT NULL,
    role text DEFAULT 'general'::text NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    email text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    last_login_at timestamp with time zone,
    must_change_password boolean DEFAULT false NOT NULL,
    CONSTRAINT profiles_role_check CHECK ((role = ANY (ARRAY['admin'::text, 'teacher'::text, 'student'::text, 'general'::text]))),
    CONSTRAINT profiles_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'approved'::text, 'rejected'::text, 'locked'::text])))
);


--
-- Name: progress_tracker; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.progress_tracker (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    teacher_id uuid NOT NULL,
    school_year integer NOT NULL,
    date date NOT NULL,
    grade integer NOT NULL,
    class_number integer NOT NULL,
    subject text NOT NULL,
    lesson_topic text DEFAULT ''::text NOT NULL,
    notes text DEFAULT ''::text NOT NULL,
    activity_slug text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: reflection_priority; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.reflection_priority (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    activity_response_id uuid NOT NULL,
    student_id uuid NOT NULL,
    marked boolean DEFAULT false NOT NULL,
    priority_rank integer,
    comment text DEFAULT ''::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: school_classes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.school_classes (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    grade integer NOT NULL,
    class_number integer NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: sebteuk_drafts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sebteuk_drafts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    teacher_id uuid NOT NULL,
    student_id uuid NOT NULL,
    school_year integer NOT NULL,
    body text DEFAULT ''::text NOT NULL,
    ai_model text,
    ai_usage jsonb,
    status text DEFAULT 'draft'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    finalized_at timestamp with time zone,
    CONSTRAINT sebteuk_drafts_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'finalized'::text])))
);


--
-- Name: sessions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sessions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    activity_id uuid,
    title text NOT NULL,
    join_code text NOT NULL,
    teacher_name text,
    is_active boolean DEFAULT true,
    created_at timestamp with time zone DEFAULT now(),
    teacher_id uuid,
    subject text,
    grade integer,
    class_number integer,
    content_blocks jsonb,
    created_by uuid DEFAULT auth.uid()
);


--
-- Name: student_roster; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.student_roster (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    school_year integer NOT NULL,
    grade integer NOT NULL,
    class_number integer NOT NULL,
    student_number integer NOT NULL,
    student_code text NOT NULL,
    name text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: students; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.students (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    profile_id uuid NOT NULL,
    school_year integer NOT NULL,
    student_code text NOT NULL,
    student_login_id text NOT NULL,
    grade integer NOT NULL,
    class_number integer NOT NULL,
    student_number integer NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: study_group_members; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.study_group_members (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    group_id uuid NOT NULL,
    profile_id uuid NOT NULL,
    role text NOT NULL,
    added_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT study_group_members_role_check CHECK ((role = ANY (ARRAY['teacher'::text, 'student'::text])))
);


--
-- Name: study_group_subjects; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.study_group_subjects (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    group_id uuid NOT NULL,
    subject text NOT NULL,
    added_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: study_groups; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.study_groups (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    note text DEFAULT ''::text NOT NULL,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: subjects; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.subjects (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    order_index integer
);


--
-- Name: survey_responses; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.survey_responses (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    survey_id uuid NOT NULL,
    student_id uuid,
    answers jsonb NOT NULL,
    is_legacy boolean DEFAULT false NOT NULL,
    legacy_created_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    profile_id uuid,
    respondent_kind text
);


--
-- Name: surveys; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.surveys (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    slug text NOT NULL,
    title text NOT NULL,
    description text,
    kind text,
    questions jsonb NOT NULL,
    is_active boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    consent_text text
);


--
-- Name: teacher_permissions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.teacher_permissions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    teacher_id uuid NOT NULL,
    subject text NOT NULL,
    grade integer NOT NULL,
    class_number integer NOT NULL,
    can_read_reflections boolean DEFAULT true NOT NULL,
    can_manage_sessions boolean DEFAULT true NOT NULL,
    can_manage_activities boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: teacher_student_notes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.teacher_student_notes (
    teacher_profile_id uuid NOT NULL,
    student_id uuid NOT NULL,
    note text DEFAULT ''::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: teacher_subject_permissions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.teacher_subject_permissions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    profile_id uuid NOT NULL,
    subject text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: teacher_unit_overrides; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.teacher_unit_overrides (
    teacher_profile_id uuid NOT NULL,
    subject text NOT NULL,
    unit_key text NOT NULL,
    block_ids text[] DEFAULT '{}'::text[] NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: teachers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.teachers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    profile_id uuid NOT NULL,
    teacher_group text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    ai_sebteuk_enabled boolean DEFAULT false NOT NULL,
    allowed_sebteuk_models text[]
);


--
-- Name: user_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_settings (
    profile_id uuid NOT NULL,
    weekly_goal integer,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT user_settings_weekly_goal_check CHECK (((weekly_goal IS NULL) OR ((weekly_goal >= 1) AND (weekly_goal <= 30))))
);


--
-- Name: weekly_schedule; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.weekly_schedule (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    teacher_id uuid NOT NULL,
    day_of_week smallint NOT NULL,
    grade integer NOT NULL,
    class_number integer NOT NULL,
    subject text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT weekly_schedule_day_of_week_check CHECK (((day_of_week >= 0) AND (day_of_week <= 4)))
);


--
-- Name: activity_visits id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_visits ALTER COLUMN id SET DEFAULT nextval('public.activity_visits_id_seq'::regclass);


--
-- Name: login_logs id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.login_logs ALTER COLUMN id SET DEFAULT nextval('public.login_logs_id_seq'::regclass);


--
-- Name: notifications id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications ALTER COLUMN id SET DEFAULT nextval('public.notifications_id_seq'::regclass);


--
-- Name: activities activities_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activities
    ADD CONSTRAINT activities_pkey PRIMARY KEY (id);


--
-- Name: activities activities_slug_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activities
    ADD CONSTRAINT activities_slug_key UNIQUE (slug);


--
-- Name: activity_overviews activity_overviews_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_overviews
    ADD CONSTRAINT activity_overviews_pkey PRIMARY KEY (slug);


--
-- Name: activity_responses activity_responses_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_responses
    ADD CONSTRAINT activity_responses_pkey PRIMARY KEY (id);


--
-- Name: activity_scores activity_scores_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_scores
    ADD CONSTRAINT activity_scores_pkey PRIMARY KEY (id);


--
-- Name: activity_visits activity_visits_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_visits
    ADD CONSTRAINT activity_visits_pkey PRIMARY KEY (id);


--
-- Name: ai_usage_log ai_usage_log_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_usage_log
    ADD CONSTRAINT ai_usage_log_pkey PRIMARY KEY (id);


--
-- Name: app_settings app_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.app_settings
    ADD CONSTRAINT app_settings_pkey PRIMARY KEY (key);


--
-- Name: bingo_rooms bingo_rooms_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bingo_rooms
    ADD CONSTRAINT bingo_rooms_pkey PRIMARY KEY (id);


--
-- Name: bingo_rooms bingo_rooms_room_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bingo_rooms
    ADD CONSTRAINT bingo_rooms_room_code_key UNIQUE (room_code);


--
-- Name: class_birthdays class_birthdays_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.class_birthdays
    ADD CONSTRAINT class_birthdays_pkey PRIMARY KEY (student_id);


--
-- Name: class_subject_permissions class_subject_permissions_grade_class_number_subject_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.class_subject_permissions
    ADD CONSTRAINT class_subject_permissions_grade_class_number_subject_key UNIQUE (grade, class_number, subject);


--
-- Name: class_subject_permissions class_subject_permissions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.class_subject_permissions
    ADD CONSTRAINT class_subject_permissions_pkey PRIMARY KEY (id);


--
-- Name: curriculum_units curriculum_units_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.curriculum_units
    ADD CONSTRAINT curriculum_units_pkey PRIMARY KEY (id);


--
-- Name: curriculum_units curriculum_units_subject_unit_key_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.curriculum_units
    ADD CONSTRAINT curriculum_units_subject_unit_key_key UNIQUE (subject, unit_key);


--
-- Name: daily_class_overrides daily_class_overrides_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_class_overrides
    ADD CONSTRAINT daily_class_overrides_pkey PRIMARY KEY (id);


--
-- Name: daily_class_overrides daily_class_overrides_teacher_id_date_grade_class_number_su_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_class_overrides
    ADD CONSTRAINT daily_class_overrides_teacher_id_date_grade_class_number_su_key UNIQUE (teacher_id, date, grade, class_number, subject);


--
-- Name: daily_schedule_meta daily_schedule_meta_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_schedule_meta
    ADD CONSTRAINT daily_schedule_meta_pkey PRIMARY KEY (id);


--
-- Name: daily_schedule_meta daily_schedule_meta_teacher_id_date_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_schedule_meta
    ADD CONSTRAINT daily_schedule_meta_teacher_id_date_key UNIQUE (teacher_id, date);


--
-- Name: feedback feedback_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.feedback
    ADD CONSTRAINT feedback_pkey PRIMARY KEY (id);


--
-- Name: general_subject_permissions general_subject_permissions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.general_subject_permissions
    ADD CONSTRAINT general_subject_permissions_pkey PRIMARY KEY (id);


--
-- Name: general_subject_permissions general_subject_permissions_profile_id_subject_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.general_subject_permissions
    ADD CONSTRAINT general_subject_permissions_profile_id_subject_key UNIQUE (profile_id, subject);


--
-- Name: learning_progress learning_progress_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.learning_progress
    ADD CONSTRAINT learning_progress_pkey PRIMARY KEY (profile_id, subject, unit_key);


--
-- Name: legacy_reflections legacy_reflections_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.legacy_reflections
    ADD CONSTRAINT legacy_reflections_pkey PRIMARY KEY (id);


--
-- Name: legacy_users_audit legacy_users_audit_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.legacy_users_audit
    ADD CONSTRAINT legacy_users_audit_pkey PRIMARY KEY (id);


--
-- Name: login_logs login_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.login_logs
    ADD CONSTRAINT login_logs_pkey PRIMARY KEY (id);


--
-- Name: login_logs login_logs_profile_id_log_date_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.login_logs
    ADD CONSTRAINT login_logs_profile_id_log_date_key UNIQUE (profile_id, log_date);


--
-- Name: notices notices_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notices
    ADD CONSTRAINT notices_pkey PRIMARY KEY (id);


--
-- Name: notifications notifications_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_pkey PRIMARY KEY (id);


--
-- Name: profiles profiles_login_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_login_id_key UNIQUE (login_id);


--
-- Name: profiles profiles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_pkey PRIMARY KEY (id);


--
-- Name: progress_tracker progress_tracker_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.progress_tracker
    ADD CONSTRAINT progress_tracker_pkey PRIMARY KEY (id);


--
-- Name: progress_tracker progress_tracker_teacher_id_date_grade_class_number_subject_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.progress_tracker
    ADD CONSTRAINT progress_tracker_teacher_id_date_grade_class_number_subject_key UNIQUE (teacher_id, date, grade, class_number, subject);


--
-- Name: reflection_priority reflection_priority_activity_response_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.reflection_priority
    ADD CONSTRAINT reflection_priority_activity_response_id_key UNIQUE (activity_response_id);


--
-- Name: reflection_priority reflection_priority_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.reflection_priority
    ADD CONSTRAINT reflection_priority_pkey PRIMARY KEY (id);


--
-- Name: school_classes school_classes_grade_class_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.school_classes
    ADD CONSTRAINT school_classes_grade_class_number_key UNIQUE (grade, class_number);


--
-- Name: school_classes school_classes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.school_classes
    ADD CONSTRAINT school_classes_pkey PRIMARY KEY (id);


--
-- Name: sebteuk_drafts sebteuk_drafts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sebteuk_drafts
    ADD CONSTRAINT sebteuk_drafts_pkey PRIMARY KEY (id);


--
-- Name: sessions sessions_join_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions
    ADD CONSTRAINT sessions_join_code_key UNIQUE (join_code);


--
-- Name: sessions sessions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions
    ADD CONSTRAINT sessions_pkey PRIMARY KEY (id);


--
-- Name: student_roster student_roster_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.student_roster
    ADD CONSTRAINT student_roster_pkey PRIMARY KEY (id);


--
-- Name: student_roster student_roster_school_year_student_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.student_roster
    ADD CONSTRAINT student_roster_school_year_student_code_key UNIQUE (school_year, student_code);


--
-- Name: students students_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.students
    ADD CONSTRAINT students_pkey PRIMARY KEY (id);


--
-- Name: students students_profile_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.students
    ADD CONSTRAINT students_profile_id_key UNIQUE (profile_id);


--
-- Name: students students_school_year_grade_class_number_student_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.students
    ADD CONSTRAINT students_school_year_grade_class_number_student_number_key UNIQUE (school_year, grade, class_number, student_number);


--
-- Name: students students_school_year_student_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.students
    ADD CONSTRAINT students_school_year_student_code_key UNIQUE (school_year, student_code);


--
-- Name: students students_student_login_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.students
    ADD CONSTRAINT students_student_login_id_key UNIQUE (student_login_id);


--
-- Name: study_group_members study_group_members_group_id_profile_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.study_group_members
    ADD CONSTRAINT study_group_members_group_id_profile_id_key UNIQUE (group_id, profile_id);


--
-- Name: study_group_members study_group_members_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.study_group_members
    ADD CONSTRAINT study_group_members_pkey PRIMARY KEY (id);


--
-- Name: study_group_subjects study_group_subjects_group_id_subject_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.study_group_subjects
    ADD CONSTRAINT study_group_subjects_group_id_subject_key UNIQUE (group_id, subject);


--
-- Name: study_group_subjects study_group_subjects_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.study_group_subjects
    ADD CONSTRAINT study_group_subjects_pkey PRIMARY KEY (id);


--
-- Name: study_groups study_groups_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.study_groups
    ADD CONSTRAINT study_groups_pkey PRIMARY KEY (id);


--
-- Name: subjects subjects_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.subjects
    ADD CONSTRAINT subjects_name_key UNIQUE (name);


--
-- Name: subjects subjects_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.subjects
    ADD CONSTRAINT subjects_pkey PRIMARY KEY (id);


--
-- Name: survey_responses survey_responses_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.survey_responses
    ADD CONSTRAINT survey_responses_pkey PRIMARY KEY (id);


--
-- Name: survey_responses survey_responses_survey_profile_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.survey_responses
    ADD CONSTRAINT survey_responses_survey_profile_unique UNIQUE (survey_id, profile_id);


--
-- Name: surveys surveys_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.surveys
    ADD CONSTRAINT surveys_pkey PRIMARY KEY (id);


--
-- Name: surveys surveys_slug_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.surveys
    ADD CONSTRAINT surveys_slug_key UNIQUE (slug);


--
-- Name: teacher_permissions teacher_permissions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_permissions
    ADD CONSTRAINT teacher_permissions_pkey PRIMARY KEY (id);


--
-- Name: teacher_permissions teacher_permissions_teacher_id_subject_grade_class_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_permissions
    ADD CONSTRAINT teacher_permissions_teacher_id_subject_grade_class_number_key UNIQUE (teacher_id, subject, grade, class_number);


--
-- Name: teacher_student_notes teacher_student_notes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_student_notes
    ADD CONSTRAINT teacher_student_notes_pkey PRIMARY KEY (teacher_profile_id, student_id);


--
-- Name: teacher_subject_permissions teacher_subject_permissions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_subject_permissions
    ADD CONSTRAINT teacher_subject_permissions_pkey PRIMARY KEY (id);


--
-- Name: teacher_subject_permissions teacher_subject_permissions_profile_id_subject_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_subject_permissions
    ADD CONSTRAINT teacher_subject_permissions_profile_id_subject_key UNIQUE (profile_id, subject);


--
-- Name: teacher_unit_overrides teacher_unit_overrides_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_unit_overrides
    ADD CONSTRAINT teacher_unit_overrides_pkey PRIMARY KEY (teacher_profile_id, subject, unit_key);


--
-- Name: teachers teachers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teachers
    ADD CONSTRAINT teachers_pkey PRIMARY KEY (id);


--
-- Name: teachers teachers_profile_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teachers
    ADD CONSTRAINT teachers_profile_id_key UNIQUE (profile_id);


--
-- Name: user_settings user_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_settings
    ADD CONSTRAINT user_settings_pkey PRIMARY KEY (profile_id);


--
-- Name: weekly_schedule weekly_schedule_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.weekly_schedule
    ADD CONSTRAINT weekly_schedule_pkey PRIMARY KEY (id);


--
-- Name: weekly_schedule weekly_schedule_teacher_id_day_of_week_grade_class_number_s_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.weekly_schedule
    ADD CONSTRAINT weekly_schedule_teacher_id_day_of_week_grade_class_number_s_key UNIQUE (teacher_id, day_of_week, grade, class_number, subject);


--
-- Name: activity_responses_lock_lookup_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX activity_responses_lock_lookup_idx ON public.activity_responses USING btree (subject, grade, class_number, activity_slug);


--
-- Name: activity_visits_profile_visited_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX activity_visits_profile_visited_idx ON public.activity_visits USING btree (profile_id, visited_at DESC);


--
-- Name: activity_visits_slug_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX activity_visits_slug_idx ON public.activity_visits USING btree (activity_slug);


--
-- Name: activity_visits_subject_slug_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX activity_visits_subject_slug_idx ON public.activity_visits USING btree (subject, activity_slug);


--
-- Name: ai_usage_log_created_at_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX ai_usage_log_created_at_idx ON public.ai_usage_log USING btree (created_at DESC);


--
-- Name: ai_usage_log_teacher_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX ai_usage_log_teacher_idx ON public.ai_usage_log USING btree (teacher_id, created_at DESC);


--
-- Name: bingo_rooms_class_active_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX bingo_rooms_class_active_idx ON public.bingo_rooms USING btree (grade, class_number, status);


--
-- Name: bingo_rooms_created_by_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX bingo_rooms_created_by_idx ON public.bingo_rooms USING btree (created_by);


--
-- Name: bingo_rooms_group_active_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX bingo_rooms_group_active_idx ON public.bingo_rooms USING btree (group_id, status);


--
-- Name: bingo_rooms_room_code_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX bingo_rooms_room_code_idx ON public.bingo_rooms USING btree (room_code);


--
-- Name: class_birthdays_class_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX class_birthdays_class_idx ON public.class_birthdays USING btree (school_year, grade, class_number);


--
-- Name: daily_class_overrides_teacher_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX daily_class_overrides_teacher_date_idx ON public.daily_class_overrides USING btree (teacher_id, date);


--
-- Name: daily_schedule_meta_teacher_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX daily_schedule_meta_teacher_date_idx ON public.daily_schedule_meta USING btree (teacher_id, date);


--
-- Name: feedback_profile_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX feedback_profile_idx ON public.feedback USING btree (profile_id);


--
-- Name: feedback_status_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX feedback_status_idx ON public.feedback USING btree (status, created_at DESC);


--
-- Name: idx_activity_responses_activity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_activity_responses_activity_id ON public.activity_responses USING btree (activity_id);


--
-- Name: idx_activity_responses_class_scope; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_activity_responses_class_scope ON public.activity_responses USING btree (subject, grade, class_number);


--
-- Name: idx_activity_responses_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_activity_responses_created_at ON public.activity_responses USING btree (created_at DESC);


--
-- Name: idx_activity_responses_session_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_activity_responses_session_id ON public.activity_responses USING btree (session_id);


--
-- Name: idx_activity_responses_student_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_activity_responses_student_id ON public.activity_responses USING btree (student_id);


--
-- Name: idx_activity_scores_class_scope; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_activity_scores_class_scope ON public.activity_scores USING btree (subject, grade, class_number);


--
-- Name: idx_activity_scores_slug_score; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_activity_scores_slug_score ON public.activity_scores USING btree (activity_slug, score DESC);


--
-- Name: idx_activity_scores_student; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_activity_scores_student ON public.activity_scores USING btree (student_id);


--
-- Name: idx_class_subject_permissions_class; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_class_subject_permissions_class ON public.class_subject_permissions USING btree (grade, class_number);


--
-- Name: idx_curriculum_units_parent; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_curriculum_units_parent ON public.curriculum_units USING btree (parent_id);


--
-- Name: idx_curriculum_units_subject; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_curriculum_units_subject ON public.curriculum_units USING btree (subject);


--
-- Name: idx_general_subject_permissions_profile; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_general_subject_permissions_profile ON public.general_subject_permissions USING btree (profile_id);


--
-- Name: idx_student_roster_year_class; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_student_roster_year_class ON public.student_roster USING btree (school_year, grade, class_number);


--
-- Name: idx_teacher_subject_permissions_profile; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_teacher_subject_permissions_profile ON public.teacher_subject_permissions USING btree (profile_id);


--
-- Name: learning_progress_profile_lastseen_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX learning_progress_profile_lastseen_idx ON public.learning_progress USING btree (profile_id, last_seen_at DESC);


--
-- Name: legacy_reflections_activity_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX legacy_reflections_activity_idx ON public.legacy_reflections USING btree (activity_label);


--
-- Name: legacy_reflections_student_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX legacy_reflections_student_idx ON public.legacy_reflections USING btree (student_id, legacy_created_at DESC);


--
-- Name: legacy_users_audit_login_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX legacy_users_audit_login_idx ON public.legacy_users_audit USING btree (legacy_login_id);


--
-- Name: legacy_users_audit_status_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX legacy_users_audit_status_idx ON public.legacy_users_audit USING btree (status);


--
-- Name: login_logs_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX login_logs_date_idx ON public.login_logs USING btree (log_date DESC);


--
-- Name: login_logs_profile_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX login_logs_profile_date_idx ON public.login_logs USING btree (profile_id, log_date DESC);


--
-- Name: notices_created_at_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX notices_created_at_idx ON public.notices USING btree (created_at DESC);


--
-- Name: notices_target_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX notices_target_idx ON public.notices USING btree (target_kind, target_value);


--
-- Name: notifications_recipient_created_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX notifications_recipient_created_idx ON public.notifications USING btree (recipient_profile_id, created_at DESC);


--
-- Name: notifications_recipient_unread_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX notifications_recipient_unread_idx ON public.notifications USING btree (recipient_profile_id) WHERE (read_at IS NULL);


--
-- Name: progress_tracker_class_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX progress_tracker_class_date_idx ON public.progress_tracker USING btree (grade, class_number, date);


--
-- Name: progress_tracker_teacher_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX progress_tracker_teacher_date_idx ON public.progress_tracker USING btree (teacher_id, date);


--
-- Name: reflection_priority_marked_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX reflection_priority_marked_idx ON public.reflection_priority USING btree (student_id, marked);


--
-- Name: reflection_priority_student_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX reflection_priority_student_idx ON public.reflection_priority USING btree (student_id);


--
-- Name: sebteuk_drafts_student_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sebteuk_drafts_student_idx ON public.sebteuk_drafts USING btree (student_id, school_year);


--
-- Name: sebteuk_drafts_teacher_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sebteuk_drafts_teacher_idx ON public.sebteuk_drafts USING btree (teacher_id, school_year);


--
-- Name: study_group_members_group_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX study_group_members_group_idx ON public.study_group_members USING btree (group_id);


--
-- Name: study_group_members_profile_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX study_group_members_profile_idx ON public.study_group_members USING btree (profile_id);


--
-- Name: study_group_subjects_group_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX study_group_subjects_group_idx ON public.study_group_subjects USING btree (group_id);


--
-- Name: study_group_subjects_subject_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX study_group_subjects_subject_idx ON public.study_group_subjects USING btree (subject);


--
-- Name: study_groups_name_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX study_groups_name_idx ON public.study_groups USING btree (name);


--
-- Name: survey_responses_kind_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX survey_responses_kind_idx ON public.survey_responses USING btree (respondent_kind);


--
-- Name: survey_responses_student_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX survey_responses_student_idx ON public.survey_responses USING btree (student_id);


--
-- Name: survey_responses_survey_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX survey_responses_survey_idx ON public.survey_responses USING btree (survey_id);


--
-- Name: teacher_student_notes_teacher_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX teacher_student_notes_teacher_idx ON public.teacher_student_notes USING btree (teacher_profile_id);


--
-- Name: teacher_unit_overrides_lookup_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX teacher_unit_overrides_lookup_idx ON public.teacher_unit_overrides USING btree (subject, unit_key);


--
-- Name: teachers_ai_sebteuk_enabled_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX teachers_ai_sebteuk_enabled_idx ON public.teachers USING btree (ai_sebteuk_enabled) WHERE (ai_sebteuk_enabled = true);


--
-- Name: weekly_schedule_class_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX weekly_schedule_class_idx ON public.weekly_schedule USING btree (grade, class_number);


--
-- Name: weekly_schedule_teacher_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX weekly_schedule_teacher_idx ON public.weekly_schedule USING btree (teacher_id);


--
-- Name: activity_overviews activity_overviews_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER activity_overviews_set_updated_at BEFORE UPDATE ON public.activity_overviews FOR EACH ROW EXECUTE FUNCTION public.set_activity_overviews_updated_at();


--
-- Name: bingo_rooms bingo_rooms_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER bingo_rooms_set_updated_at BEFORE UPDATE ON public.bingo_rooms FOR EACH ROW EXECUTE FUNCTION public.set_bingo_rooms_updated_at();


--
-- Name: daily_schedule_meta daily_schedule_meta_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER daily_schedule_meta_set_updated_at BEFORE UPDATE ON public.daily_schedule_meta FOR EACH ROW EXECUTE FUNCTION public.set_daily_schedule_meta_updated_at();


--
-- Name: feedback notify_feedback_received_after_insert; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER notify_feedback_received_after_insert AFTER INSERT ON public.feedback FOR EACH ROW EXECUTE FUNCTION public.notify_feedback_received();


--
-- Name: feedback notify_feedback_replied_after_update; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER notify_feedback_replied_after_update AFTER UPDATE ON public.feedback FOR EACH ROW EXECUTE FUNCTION public.notify_feedback_replied();


--
-- Name: activity_responses notify_response_locked_after_update; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER notify_response_locked_after_update AFTER UPDATE ON public.activity_responses FOR EACH ROW EXECUTE FUNCTION public.notify_response_locked();


--
-- Name: progress_tracker progress_tracker_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER progress_tracker_set_updated_at BEFORE UPDATE ON public.progress_tracker FOR EACH ROW EXECUTE FUNCTION public.set_progress_tracker_updated_at();


--
-- Name: reflection_priority reflection_priority_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER reflection_priority_set_updated_at BEFORE UPDATE ON public.reflection_priority FOR EACH ROW EXECUTE FUNCTION public.set_reflection_priority_updated_at();


--
-- Name: sebteuk_drafts sebteuk_drafts_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER sebteuk_drafts_set_updated_at BEFORE UPDATE ON public.sebteuk_drafts FOR EACH ROW EXECUTE FUNCTION public.set_sebteuk_drafts_updated_at();


--
-- Name: study_groups study_groups_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER study_groups_set_updated_at BEFORE UPDATE ON public.study_groups FOR EACH ROW EXECUTE FUNCTION public.set_study_groups_updated_at();


--
-- Name: survey_responses survey_responses_set_kind; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER survey_responses_set_kind BEFORE INSERT ON public.survey_responses FOR EACH ROW EXECUTE FUNCTION public.set_survey_response_kind();


--
-- Name: surveys surveys_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER surveys_set_updated_at BEFORE UPDATE ON public.surveys FOR EACH ROW EXECUTE FUNCTION public.set_surveys_updated_at();


--
-- Name: teacher_student_notes teacher_student_notes_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER teacher_student_notes_set_updated_at BEFORE UPDATE ON public.teacher_student_notes FOR EACH ROW EXECUTE FUNCTION public.set_teacher_student_notes_updated_at();


--
-- Name: teacher_unit_overrides teacher_unit_overrides_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER teacher_unit_overrides_set_updated_at BEFORE UPDATE ON public.teacher_unit_overrides FOR EACH ROW EXECUTE FUNCTION public.set_teacher_unit_overrides_updated_at();


--
-- Name: user_settings user_settings_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER user_settings_set_updated_at BEFORE UPDATE ON public.user_settings FOR EACH ROW EXECUTE FUNCTION public.set_user_settings_updated_at();


--
-- Name: activities activities_subject_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activities
    ADD CONSTRAINT activities_subject_fkey FOREIGN KEY (subject) REFERENCES public.subjects(name) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: activity_overviews activity_overviews_updated_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_overviews
    ADD CONSTRAINT activity_overviews_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES auth.users(id) ON DELETE SET NULL;


--
-- Name: activity_responses activity_responses_activity_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_responses
    ADD CONSTRAINT activity_responses_activity_id_fkey FOREIGN KEY (activity_id) REFERENCES public.activities(id) ON DELETE RESTRICT;


--
-- Name: activity_responses activity_responses_session_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_responses
    ADD CONSTRAINT activity_responses_session_id_fkey FOREIGN KEY (session_id) REFERENCES public.sessions(id) ON DELETE SET NULL;


--
-- Name: activity_responses activity_responses_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_responses
    ADD CONSTRAINT activity_responses_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(id) ON DELETE CASCADE;


--
-- Name: activity_responses activity_responses_subject_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_responses
    ADD CONSTRAINT activity_responses_subject_fkey FOREIGN KEY (subject) REFERENCES public.subjects(name) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: activity_responses activity_responses_teacher_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_responses
    ADD CONSTRAINT activity_responses_teacher_id_fkey FOREIGN KEY (teacher_id) REFERENCES public.teachers(id) ON DELETE SET NULL;


--
-- Name: activity_scores activity_scores_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_scores
    ADD CONSTRAINT activity_scores_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(id) ON DELETE CASCADE;


--
-- Name: activity_visits activity_visits_profile_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_visits
    ADD CONSTRAINT activity_visits_profile_id_fkey FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: ai_usage_log ai_usage_log_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_usage_log
    ADD CONSTRAINT ai_usage_log_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(id) ON DELETE SET NULL;


--
-- Name: ai_usage_log ai_usage_log_teacher_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_usage_log
    ADD CONSTRAINT ai_usage_log_teacher_id_fkey FOREIGN KEY (teacher_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: bingo_rooms bingo_rooms_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bingo_rooms
    ADD CONSTRAINT bingo_rooms_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: bingo_rooms bingo_rooms_group_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bingo_rooms
    ADD CONSTRAINT bingo_rooms_group_id_fkey FOREIGN KEY (group_id) REFERENCES public.study_groups(id) ON DELETE CASCADE;


--
-- Name: class_birthdays class_birthdays_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.class_birthdays
    ADD CONSTRAINT class_birthdays_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(id) ON DELETE CASCADE;


--
-- Name: class_subject_permissions class_subject_permissions_subject_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.class_subject_permissions
    ADD CONSTRAINT class_subject_permissions_subject_fkey FOREIGN KEY (subject) REFERENCES public.subjects(name) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: curriculum_units curriculum_units_parent_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.curriculum_units
    ADD CONSTRAINT curriculum_units_parent_id_fkey FOREIGN KEY (parent_id) REFERENCES public.curriculum_units(id) ON DELETE CASCADE;


--
-- Name: curriculum_units curriculum_units_subject_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.curriculum_units
    ADD CONSTRAINT curriculum_units_subject_fkey FOREIGN KEY (subject) REFERENCES public.subjects(name) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: daily_class_overrides daily_class_overrides_subject_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_class_overrides
    ADD CONSTRAINT daily_class_overrides_subject_fkey FOREIGN KEY (subject) REFERENCES public.subjects(name) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: daily_class_overrides daily_class_overrides_teacher_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_class_overrides
    ADD CONSTRAINT daily_class_overrides_teacher_id_fkey FOREIGN KEY (teacher_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: daily_schedule_meta daily_schedule_meta_teacher_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_schedule_meta
    ADD CONSTRAINT daily_schedule_meta_teacher_id_fkey FOREIGN KEY (teacher_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: feedback feedback_profile_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.feedback
    ADD CONSTRAINT feedback_profile_id_fkey FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: general_subject_permissions general_subject_permissions_profile_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.general_subject_permissions
    ADD CONSTRAINT general_subject_permissions_profile_id_fkey FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: general_subject_permissions general_subject_permissions_subject_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.general_subject_permissions
    ADD CONSTRAINT general_subject_permissions_subject_fkey FOREIGN KEY (subject) REFERENCES public.subjects(name) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: learning_progress learning_progress_profile_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.learning_progress
    ADD CONSTRAINT learning_progress_profile_id_fkey FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: learning_progress learning_progress_subject_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.learning_progress
    ADD CONSTRAINT learning_progress_subject_fkey FOREIGN KEY (subject) REFERENCES public.subjects(name) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: legacy_reflections legacy_reflections_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.legacy_reflections
    ADD CONSTRAINT legacy_reflections_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(id) ON DELETE CASCADE;


--
-- Name: legacy_users_audit legacy_users_audit_new_profile_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.legacy_users_audit
    ADD CONSTRAINT legacy_users_audit_new_profile_id_fkey FOREIGN KEY (new_profile_id) REFERENCES public.profiles(id) ON DELETE SET NULL;


--
-- Name: login_logs login_logs_profile_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.login_logs
    ADD CONSTRAINT login_logs_profile_id_fkey FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: notices notices_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notices
    ADD CONSTRAINT notices_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: notifications notifications_recipient_profile_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_recipient_profile_id_fkey FOREIGN KEY (recipient_profile_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: progress_tracker progress_tracker_subject_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.progress_tracker
    ADD CONSTRAINT progress_tracker_subject_fkey FOREIGN KEY (subject) REFERENCES public.subjects(name) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: progress_tracker progress_tracker_teacher_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.progress_tracker
    ADD CONSTRAINT progress_tracker_teacher_id_fkey FOREIGN KEY (teacher_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: reflection_priority reflection_priority_activity_response_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.reflection_priority
    ADD CONSTRAINT reflection_priority_activity_response_id_fkey FOREIGN KEY (activity_response_id) REFERENCES public.activity_responses(id) ON DELETE CASCADE;


--
-- Name: reflection_priority reflection_priority_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.reflection_priority
    ADD CONSTRAINT reflection_priority_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(id) ON DELETE CASCADE;


--
-- Name: sebteuk_drafts sebteuk_drafts_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sebteuk_drafts
    ADD CONSTRAINT sebteuk_drafts_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(id) ON DELETE CASCADE;


--
-- Name: sebteuk_drafts sebteuk_drafts_teacher_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sebteuk_drafts
    ADD CONSTRAINT sebteuk_drafts_teacher_id_fkey FOREIGN KEY (teacher_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: sessions sessions_activity_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions
    ADD CONSTRAINT sessions_activity_id_fkey FOREIGN KEY (activity_id) REFERENCES public.activities(id) ON DELETE SET NULL;


--
-- Name: sessions sessions_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions
    ADD CONSTRAINT sessions_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.profiles(id);


--
-- Name: sessions sessions_teacher_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions
    ADD CONSTRAINT sessions_teacher_id_fkey FOREIGN KEY (teacher_id) REFERENCES public.teachers(id) ON DELETE SET NULL;


--
-- Name: students students_profile_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.students
    ADD CONSTRAINT students_profile_id_fkey FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: study_group_members study_group_members_group_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.study_group_members
    ADD CONSTRAINT study_group_members_group_id_fkey FOREIGN KEY (group_id) REFERENCES public.study_groups(id) ON DELETE CASCADE;


--
-- Name: study_group_members study_group_members_profile_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.study_group_members
    ADD CONSTRAINT study_group_members_profile_id_fkey FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: study_group_subjects study_group_subjects_group_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.study_group_subjects
    ADD CONSTRAINT study_group_subjects_group_id_fkey FOREIGN KEY (group_id) REFERENCES public.study_groups(id) ON DELETE CASCADE;


--
-- Name: study_group_subjects study_group_subjects_subject_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.study_group_subjects
    ADD CONSTRAINT study_group_subjects_subject_fkey FOREIGN KEY (subject) REFERENCES public.subjects(name) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: study_groups study_groups_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.study_groups
    ADD CONSTRAINT study_groups_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.profiles(id) ON DELETE SET NULL;


--
-- Name: survey_responses survey_responses_profile_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.survey_responses
    ADD CONSTRAINT survey_responses_profile_id_fkey FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: survey_responses survey_responses_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.survey_responses
    ADD CONSTRAINT survey_responses_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(id) ON DELETE CASCADE;


--
-- Name: survey_responses survey_responses_survey_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.survey_responses
    ADD CONSTRAINT survey_responses_survey_id_fkey FOREIGN KEY (survey_id) REFERENCES public.surveys(id) ON DELETE CASCADE;


--
-- Name: teacher_permissions teacher_permissions_subject_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_permissions
    ADD CONSTRAINT teacher_permissions_subject_fkey FOREIGN KEY (subject) REFERENCES public.subjects(name) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: teacher_permissions teacher_permissions_teacher_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_permissions
    ADD CONSTRAINT teacher_permissions_teacher_id_fkey FOREIGN KEY (teacher_id) REFERENCES public.teachers(id) ON DELETE CASCADE;


--
-- Name: teacher_student_notes teacher_student_notes_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_student_notes
    ADD CONSTRAINT teacher_student_notes_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(id) ON DELETE CASCADE;


--
-- Name: teacher_student_notes teacher_student_notes_teacher_profile_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_student_notes
    ADD CONSTRAINT teacher_student_notes_teacher_profile_id_fkey FOREIGN KEY (teacher_profile_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: teacher_subject_permissions teacher_subject_permissions_profile_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_subject_permissions
    ADD CONSTRAINT teacher_subject_permissions_profile_id_fkey FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: teacher_subject_permissions teacher_subject_permissions_subject_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_subject_permissions
    ADD CONSTRAINT teacher_subject_permissions_subject_fkey FOREIGN KEY (subject) REFERENCES public.subjects(name) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: teacher_unit_overrides teacher_unit_overrides_subject_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_unit_overrides
    ADD CONSTRAINT teacher_unit_overrides_subject_fkey FOREIGN KEY (subject) REFERENCES public.subjects(name) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: teacher_unit_overrides teacher_unit_overrides_teacher_profile_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_unit_overrides
    ADD CONSTRAINT teacher_unit_overrides_teacher_profile_id_fkey FOREIGN KEY (teacher_profile_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: teachers teachers_profile_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teachers
    ADD CONSTRAINT teachers_profile_id_fkey FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: user_settings user_settings_profile_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_settings
    ADD CONSTRAINT user_settings_profile_id_fkey FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: weekly_schedule weekly_schedule_subject_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.weekly_schedule
    ADD CONSTRAINT weekly_schedule_subject_fkey FOREIGN KEY (subject) REFERENCES public.subjects(name) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: weekly_schedule weekly_schedule_teacher_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.weekly_schedule
    ADD CONSTRAINT weekly_schedule_teacher_id_fkey FOREIGN KEY (teacher_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: activities Allow public read activities; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Allow public read activities" ON public.activities FOR SELECT TO authenticated, anon USING (true);


--
-- Name: sessions Allow public read sessions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Allow public read sessions" ON public.sessions FOR SELECT TO authenticated, anon USING (true);


--
-- Name: activities; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.activities ENABLE ROW LEVEL SECURITY;

--
-- Name: activity_overviews; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.activity_overviews ENABLE ROW LEVEL SECURITY;

--
-- Name: activity_overviews activity_overviews_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY activity_overviews_admin_all ON public.activity_overviews TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: activity_overviews activity_overviews_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY activity_overviews_read ON public.activity_overviews FOR SELECT TO authenticated USING (true);


--
-- Name: activity_responses; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.activity_responses ENABLE ROW LEVEL SECURITY;

--
-- Name: activity_scores; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.activity_scores ENABLE ROW LEVEL SECURITY;

--
-- Name: activity_visits; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.activity_visits ENABLE ROW LEVEL SECURITY;

--
-- Name: activity_visits activity_visits_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY activity_visits_admin_all ON public.activity_visits TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: activity_visits activity_visits_owner_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY activity_visits_owner_insert ON public.activity_visits FOR INSERT TO authenticated WITH CHECK ((profile_id = auth.uid()));


--
-- Name: activity_visits activity_visits_owner_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY activity_visits_owner_select ON public.activity_visits FOR SELECT TO authenticated USING ((profile_id = auth.uid()));


--
-- Name: activity_visits activity_visits_teacher_class_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY activity_visits_teacher_class_select ON public.activity_visits FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.students s
  WHERE ((s.profile_id = activity_visits.profile_id) AND public.teacher_has_class(s.grade, s.class_number)))));


--
-- Name: activity_responses admin all activity_responses; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admin all activity_responses" ON public.activity_responses TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: activity_scores admin all activity_scores; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admin all activity_scores" ON public.activity_scores TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: app_settings admin all app_settings; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admin all app_settings" ON public.app_settings TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: class_birthdays admin all class_birthdays; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admin all class_birthdays" ON public.class_birthdays TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: class_subject_permissions admin all class_subject_permissions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admin all class_subject_permissions" ON public.class_subject_permissions TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: curriculum_units admin all curriculum_units; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admin all curriculum_units" ON public.curriculum_units TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: general_subject_permissions admin all general_subject_permissions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admin all general_subject_permissions" ON public.general_subject_permissions TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: profiles admin all profiles; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admin all profiles" ON public.profiles TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: school_classes admin all school_classes; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admin all school_classes" ON public.school_classes TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: student_roster admin all student_roster; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admin all student_roster" ON public.student_roster TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: students admin all students; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admin all students" ON public.students TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: subjects admin all subjects; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admin all subjects" ON public.subjects TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: teacher_permissions admin all teacher_permissions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admin all teacher_permissions" ON public.teacher_permissions TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: teacher_subject_permissions admin all teacher_subject_permissions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admin all teacher_subject_permissions" ON public.teacher_subject_permissions TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: teachers admin all teachers; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admin all teachers" ON public.teachers TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: activities admin updates activities; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "admin updates activities" ON public.activities FOR UPDATE TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: ai_usage_log; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.ai_usage_log ENABLE ROW LEVEL SECURITY;

--
-- Name: ai_usage_log ai_usage_log_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY ai_usage_log_admin_all ON public.ai_usage_log TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: ai_usage_log ai_usage_log_teacher_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY ai_usage_log_teacher_insert ON public.ai_usage_log FOR INSERT TO authenticated WITH CHECK ((teacher_id = auth.uid()));


--
-- Name: ai_usage_log ai_usage_log_teacher_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY ai_usage_log_teacher_select ON public.ai_usage_log FOR SELECT TO authenticated USING ((teacher_id = auth.uid()));


--
-- Name: app_settings anon read app_settings; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "anon read app_settings" ON public.app_settings FOR SELECT TO anon USING (true);


--
-- Name: app_settings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.app_settings ENABLE ROW LEVEL SECURITY;

--
-- Name: curriculum_units authenticated read curriculum_units; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "authenticated read curriculum_units" ON public.curriculum_units FOR SELECT TO authenticated USING (true);


--
-- Name: subjects authenticated read subjects; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "authenticated read subjects" ON public.subjects FOR SELECT TO authenticated USING (true);


--
-- Name: bingo_rooms; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.bingo_rooms ENABLE ROW LEVEL SECURITY;

--
-- Name: bingo_rooms bingo_rooms_delete; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY bingo_rooms_delete ON public.bingo_rooms FOR DELETE TO authenticated USING (((created_by = auth.uid()) OR public.is_admin()));


--
-- Name: bingo_rooms bingo_rooms_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY bingo_rooms_insert ON public.bingo_rooms FOR INSERT TO authenticated WITH CHECK (((created_by = auth.uid()) AND (public.is_admin() OR (EXISTS ( SELECT 1
   FROM public.profiles p
  WHERE ((p.id = auth.uid()) AND (p.role = 'teacher'::text) AND (p.status = 'approved'::text)))))));


--
-- Name: bingo_rooms bingo_rooms_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY bingo_rooms_select ON public.bingo_rooms FOR SELECT TO authenticated USING (true);


--
-- Name: bingo_rooms bingo_rooms_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY bingo_rooms_update ON public.bingo_rooms FOR UPDATE TO authenticated USING (((created_by = auth.uid()) OR public.is_admin())) WITH CHECK (((created_by = auth.uid()) OR public.is_admin()));


--
-- Name: class_birthdays; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.class_birthdays ENABLE ROW LEVEL SECURITY;

--
-- Name: class_subject_permissions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.class_subject_permissions ENABLE ROW LEVEL SECURITY;

--
-- Name: curriculum_units; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.curriculum_units ENABLE ROW LEVEL SECURITY;

--
-- Name: daily_class_overrides; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.daily_class_overrides ENABLE ROW LEVEL SECURITY;

--
-- Name: daily_class_overrides daily_class_overrides_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY daily_class_overrides_admin_all ON public.daily_class_overrides TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: daily_class_overrides daily_class_overrides_owner_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY daily_class_overrides_owner_all ON public.daily_class_overrides TO authenticated USING ((teacher_id = auth.uid())) WITH CHECK ((teacher_id = auth.uid()));


--
-- Name: daily_class_overrides daily_class_overrides_student_class_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY daily_class_overrides_student_class_select ON public.daily_class_overrides FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.students s
  WHERE ((s.profile_id = auth.uid()) AND (s.grade = daily_class_overrides.grade) AND (s.class_number = daily_class_overrides.class_number)))));


--
-- Name: daily_schedule_meta; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.daily_schedule_meta ENABLE ROW LEVEL SECURITY;

--
-- Name: daily_schedule_meta daily_schedule_meta_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY daily_schedule_meta_admin_all ON public.daily_schedule_meta TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: daily_schedule_meta daily_schedule_meta_owner_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY daily_schedule_meta_owner_all ON public.daily_schedule_meta TO authenticated USING ((teacher_id = auth.uid())) WITH CHECK ((teacher_id = auth.uid()));


--
-- Name: feedback; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.feedback ENABLE ROW LEVEL SECURITY;

--
-- Name: feedback feedback_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY feedback_admin_all ON public.feedback TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: feedback feedback_owner_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY feedback_owner_insert ON public.feedback FOR INSERT TO authenticated WITH CHECK ((profile_id = auth.uid()));


--
-- Name: feedback feedback_owner_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY feedback_owner_select ON public.feedback FOR SELECT TO authenticated USING ((profile_id = auth.uid()));


--
-- Name: general_subject_permissions general reads own subjects; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "general reads own subjects" ON public.general_subject_permissions FOR SELECT TO authenticated USING ((profile_id = auth.uid()));


--
-- Name: general_subject_permissions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.general_subject_permissions ENABLE ROW LEVEL SECURITY;

--
-- Name: learning_progress; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.learning_progress ENABLE ROW LEVEL SECURITY;

--
-- Name: learning_progress learning_progress_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY learning_progress_admin_all ON public.learning_progress TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: learning_progress learning_progress_owner_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY learning_progress_owner_all ON public.learning_progress TO authenticated USING ((profile_id = auth.uid())) WITH CHECK ((profile_id = auth.uid()));


--
-- Name: legacy_reflections; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.legacy_reflections ENABLE ROW LEVEL SECURITY;

--
-- Name: legacy_reflections legacy_reflections_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY legacy_reflections_admin_all ON public.legacy_reflections TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: legacy_reflections legacy_reflections_owner_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY legacy_reflections_owner_select ON public.legacy_reflections FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.students s
  WHERE ((s.id = legacy_reflections.student_id) AND (s.profile_id = auth.uid())))));


--
-- Name: legacy_reflections legacy_reflections_teacher_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY legacy_reflections_teacher_select ON public.legacy_reflections FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.students s
  WHERE ((s.id = legacy_reflections.student_id) AND public.teacher_has_class(s.grade, s.class_number)))));


--
-- Name: legacy_users_audit; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.legacy_users_audit ENABLE ROW LEVEL SECURITY;

--
-- Name: legacy_users_audit legacy_users_audit_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY legacy_users_audit_admin_all ON public.legacy_users_audit TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: login_logs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.login_logs ENABLE ROW LEVEL SECURITY;

--
-- Name: login_logs login_logs_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY login_logs_admin_all ON public.login_logs TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: login_logs login_logs_owner_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY login_logs_owner_insert ON public.login_logs FOR INSERT TO authenticated WITH CHECK ((profile_id = auth.uid()));


--
-- Name: login_logs login_logs_owner_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY login_logs_owner_select ON public.login_logs FOR SELECT TO authenticated USING ((profile_id = auth.uid()));


--
-- Name: notices; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.notices ENABLE ROW LEVEL SECURITY;

--
-- Name: notices notices_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY notices_admin_all ON public.notices TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: notices notices_user_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY notices_user_select ON public.notices FOR SELECT TO authenticated USING (((target_kind = 'all'::text) OR ((target_kind = 'profile'::text) AND (target_value = (auth.uid())::text)) OR ((target_kind = 'role'::text) AND (target_value = ( SELECT profiles.role
   FROM public.profiles
  WHERE (profiles.id = auth.uid())))) OR ((target_kind = 'class'::text) AND (target_value IN ( SELECT (((s.grade)::text || '-'::text) || (s.class_number)::text)
   FROM public.students s
  WHERE (s.profile_id = auth.uid()))))));


--
-- Name: notifications; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;

--
-- Name: notifications notifications_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY notifications_admin_all ON public.notifications TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: notifications notifications_owner_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY notifications_owner_select ON public.notifications FOR SELECT TO authenticated USING ((recipient_profile_id = auth.uid()));


--
-- Name: notifications notifications_owner_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY notifications_owner_update ON public.notifications FOR UPDATE TO authenticated USING ((recipient_profile_id = auth.uid())) WITH CHECK ((recipient_profile_id = auth.uid()));


--
-- Name: sessions owner or admin deletes sessions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "owner or admin deletes sessions" ON public.sessions FOR DELETE TO authenticated USING ((public.is_admin() OR (created_by = auth.uid())));


--
-- Name: sessions owner or admin updates sessions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "owner or admin updates sessions" ON public.sessions FOR UPDATE TO authenticated USING ((public.is_admin() OR (created_by = auth.uid()))) WITH CHECK ((public.is_admin() OR (created_by = auth.uid())));


--
-- Name: profiles; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

--
-- Name: progress_tracker; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.progress_tracker ENABLE ROW LEVEL SECURITY;

--
-- Name: progress_tracker progress_tracker_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY progress_tracker_admin_all ON public.progress_tracker TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: progress_tracker progress_tracker_owner_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY progress_tracker_owner_all ON public.progress_tracker TO authenticated USING ((teacher_id = auth.uid())) WITH CHECK ((teacher_id = auth.uid()));


--
-- Name: progress_tracker progress_tracker_student_class_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY progress_tracker_student_class_select ON public.progress_tracker FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.students s
  WHERE ((s.profile_id = auth.uid()) AND (s.grade = progress_tracker.grade) AND (s.class_number = progress_tracker.class_number)))));


--
-- Name: reflection_priority; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.reflection_priority ENABLE ROW LEVEL SECURITY;

--
-- Name: reflection_priority reflection_priority_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY reflection_priority_admin_all ON public.reflection_priority TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: reflection_priority reflection_priority_owner_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY reflection_priority_owner_all ON public.reflection_priority TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.students s
  WHERE ((s.id = reflection_priority.student_id) AND (s.profile_id = auth.uid()))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM public.students s
  WHERE ((s.id = reflection_priority.student_id) AND (s.profile_id = auth.uid())))));


--
-- Name: reflection_priority reflection_priority_teacher_class_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY reflection_priority_teacher_class_select ON public.reflection_priority FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM (public.students s
     JOIN public.activity_responses ar ON ((ar.id = reflection_priority.activity_response_id)))
  WHERE ((s.id = reflection_priority.student_id) AND public.teacher_has_class_subject(s.grade, s.class_number, ar.subject)))));


--
-- Name: school_classes; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.school_classes ENABLE ROW LEVEL SECURITY;

--
-- Name: sebteuk_drafts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.sebteuk_drafts ENABLE ROW LEVEL SECURITY;

--
-- Name: sebteuk_drafts sebteuk_drafts_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY sebteuk_drafts_admin_all ON public.sebteuk_drafts TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: sebteuk_drafts sebteuk_drafts_teacher_delete; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY sebteuk_drafts_teacher_delete ON public.sebteuk_drafts FOR DELETE TO authenticated USING ((teacher_id = auth.uid()));


--
-- Name: sebteuk_drafts sebteuk_drafts_teacher_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY sebteuk_drafts_teacher_insert ON public.sebteuk_drafts FOR INSERT TO authenticated WITH CHECK ((((teacher_id = auth.uid()) AND (EXISTS ( SELECT 1
   FROM public.teachers t
  WHERE ((t.profile_id = auth.uid()) AND (t.ai_sebteuk_enabled = true))))) OR public.is_admin()));


--
-- Name: sebteuk_drafts sebteuk_drafts_teacher_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY sebteuk_drafts_teacher_select ON public.sebteuk_drafts FOR SELECT TO authenticated USING ((teacher_id = auth.uid()));


--
-- Name: sebteuk_drafts sebteuk_drafts_teacher_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY sebteuk_drafts_teacher_update ON public.sebteuk_drafts FOR UPDATE TO authenticated USING ((teacher_id = auth.uid())) WITH CHECK ((teacher_id = auth.uid()));


--
-- Name: profiles self reads own profile; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "self reads own profile" ON public.profiles FOR SELECT TO authenticated USING ((id = auth.uid()));


--
-- Name: sessions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.sessions ENABLE ROW LEVEL SECURITY;

--
-- Name: sessions staff writes sessions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "staff writes sessions" ON public.sessions FOR INSERT TO authenticated WITH CHECK (public.is_staff());


--
-- Name: activity_responses student inserts own activity_responses; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "student inserts own activity_responses" ON public.activity_responses FOR INSERT TO authenticated WITH CHECK ((EXISTS ( SELECT 1
   FROM public.students s
  WHERE ((s.id = activity_responses.student_id) AND (s.profile_id = auth.uid())))));


--
-- Name: class_birthdays student own all class_birthdays; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "student own all class_birthdays" ON public.class_birthdays TO authenticated USING ((student_id IN ( SELECT students.id
   FROM public.students
  WHERE (students.profile_id = auth.uid())))) WITH CHECK ((student_id IN ( SELECT students.id
   FROM public.students
  WHERE (students.profile_id = auth.uid()))));


--
-- Name: activity_responses student reads own activity_responses; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "student reads own activity_responses" ON public.activity_responses FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.students s
  WHERE ((s.id = activity_responses.student_id) AND (s.profile_id = auth.uid())))));


--
-- Name: activity_scores student reads own activity_scores; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "student reads own activity_scores" ON public.activity_scores FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.students s
  WHERE ((s.id = activity_scores.student_id) AND (s.profile_id = auth.uid())))));


--
-- Name: class_subject_permissions student reads own class subjects; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "student reads own class subjects" ON public.class_subject_permissions FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.students st
  WHERE ((st.profile_id = auth.uid()) AND (st.grade = class_subject_permissions.grade) AND (st.class_number = class_subject_permissions.class_number)))));


--
-- Name: students student reads own students; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "student reads own students" ON public.students FOR SELECT TO authenticated USING ((profile_id = auth.uid()));


--
-- Name: activity_responses student updates own activity_responses; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "student updates own activity_responses" ON public.activity_responses FOR UPDATE TO authenticated USING (((locked_at IS NULL) AND (student_id IN ( SELECT students.id
   FROM public.students
  WHERE (students.profile_id = auth.uid()))))) WITH CHECK (((locked_at IS NULL) AND (student_id IN ( SELECT students.id
   FROM public.students
  WHERE (students.profile_id = auth.uid())))));


--
-- Name: student_roster; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.student_roster ENABLE ROW LEVEL SECURITY;

--
-- Name: students; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.students ENABLE ROW LEVEL SECURITY;

--
-- Name: study_group_members; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.study_group_members ENABLE ROW LEVEL SECURITY;

--
-- Name: study_group_members study_group_members_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY study_group_members_admin_all ON public.study_group_members TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: study_group_members study_group_members_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY study_group_members_select ON public.study_group_members FOR SELECT TO authenticated USING ((public.is_admin() OR (profile_id = auth.uid()) OR public.is_group_member(group_id)));


--
-- Name: study_group_subjects; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.study_group_subjects ENABLE ROW LEVEL SECURITY;

--
-- Name: study_group_subjects study_group_subjects_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY study_group_subjects_admin_all ON public.study_group_subjects TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: study_group_subjects study_group_subjects_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY study_group_subjects_select ON public.study_group_subjects FOR SELECT TO authenticated USING ((public.is_admin() OR public.is_group_member(group_id)));


--
-- Name: study_groups; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.study_groups ENABLE ROW LEVEL SECURITY;

--
-- Name: study_groups study_groups_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY study_groups_admin_all ON public.study_groups TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: study_groups study_groups_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY study_groups_select ON public.study_groups FOR SELECT TO authenticated USING ((public.is_admin() OR public.is_group_member(id)));


--
-- Name: subjects; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.subjects ENABLE ROW LEVEL SECURITY;

--
-- Name: survey_responses; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.survey_responses ENABLE ROW LEVEL SECURITY;

--
-- Name: survey_responses survey_responses_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY survey_responses_admin_all ON public.survey_responses TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: survey_responses survey_responses_owner_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY survey_responses_owner_insert ON public.survey_responses FOR INSERT TO authenticated WITH CHECK ((profile_id = auth.uid()));


--
-- Name: survey_responses survey_responses_owner_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY survey_responses_owner_select ON public.survey_responses FOR SELECT TO authenticated USING ((profile_id = auth.uid()));


--
-- Name: survey_responses survey_responses_owner_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY survey_responses_owner_update ON public.survey_responses FOR UPDATE TO authenticated USING ((profile_id = auth.uid())) WITH CHECK ((profile_id = auth.uid()));


--
-- Name: survey_responses survey_responses_teacher_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY survey_responses_teacher_select ON public.survey_responses FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.students s
  WHERE ((s.id = survey_responses.student_id) AND public.teacher_has_class(s.grade, s.class_number)))));


--
-- Name: surveys; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.surveys ENABLE ROW LEVEL SECURITY;

--
-- Name: surveys surveys_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY surveys_admin_all ON public.surveys TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: surveys surveys_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY surveys_select ON public.surveys FOR SELECT TO authenticated USING (true);


--
-- Name: activity_responses teacher deletes scoped activity_responses; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "teacher deletes scoped activity_responses" ON public.activity_responses FOR DELETE TO authenticated USING (public.teacher_has_class_subject(grade, class_number, subject));


--
-- Name: teacher_permissions teacher reads own permissions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "teacher reads own permissions" ON public.teacher_permissions FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.teachers t
  WHERE ((t.id = teacher_permissions.teacher_id) AND (t.profile_id = auth.uid())))));


--
-- Name: teacher_subject_permissions teacher reads own subjects; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "teacher reads own subjects" ON public.teacher_subject_permissions FOR SELECT TO authenticated USING ((profile_id = auth.uid()));


--
-- Name: teachers teacher reads own teacher row; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "teacher reads own teacher row" ON public.teachers FOR SELECT TO authenticated USING ((profile_id = auth.uid()));


--
-- Name: activity_responses teacher reads scoped activity_responses; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "teacher reads scoped activity_responses" ON public.activity_responses FOR SELECT TO authenticated USING (public.teacher_has_class_subject(grade, class_number, subject));


--
-- Name: activity_scores teacher reads scoped activity_scores; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "teacher reads scoped activity_scores" ON public.activity_scores FOR SELECT TO authenticated USING (public.teacher_has_class_subject(grade, class_number, subject));


--
-- Name: profiles teacher reads scoped student profiles; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "teacher reads scoped student profiles" ON public.profiles FOR SELECT TO authenticated USING (public.teacher_can_see_profile(id));


--
-- Name: students teacher reads scoped students; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "teacher reads scoped students" ON public.students FOR SELECT TO authenticated USING (public.teacher_has_class(grade, class_number));


--
-- Name: activity_responses teacher updates scoped activity_responses; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "teacher updates scoped activity_responses" ON public.activity_responses FOR UPDATE TO authenticated USING (public.teacher_has_class_subject(grade, class_number, subject)) WITH CHECK (public.teacher_has_class_subject(grade, class_number, subject));


--
-- Name: teacher_permissions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.teacher_permissions ENABLE ROW LEVEL SECURITY;

--
-- Name: teacher_student_notes; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.teacher_student_notes ENABLE ROW LEVEL SECURITY;

--
-- Name: teacher_student_notes teacher_student_notes_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY teacher_student_notes_admin_all ON public.teacher_student_notes TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: teacher_student_notes teacher_student_notes_owner_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY teacher_student_notes_owner_all ON public.teacher_student_notes TO authenticated USING ((teacher_profile_id = auth.uid())) WITH CHECK ((teacher_profile_id = auth.uid()));


--
-- Name: teacher_subject_permissions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.teacher_subject_permissions ENABLE ROW LEVEL SECURITY;

--
-- Name: teacher_unit_overrides; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.teacher_unit_overrides ENABLE ROW LEVEL SECURITY;

--
-- Name: teacher_unit_overrides teacher_unit_overrides_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY teacher_unit_overrides_admin_all ON public.teacher_unit_overrides TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: teacher_unit_overrides teacher_unit_overrides_owner_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY teacher_unit_overrides_owner_all ON public.teacher_unit_overrides TO authenticated USING ((teacher_profile_id = auth.uid())) WITH CHECK ((teacher_profile_id = auth.uid()));


--
-- Name: teacher_unit_overrides teacher_unit_overrides_student_class_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY teacher_unit_overrides_student_class_select ON public.teacher_unit_overrides FOR SELECT TO authenticated USING (public.student_can_see_teacher_override(teacher_profile_id, subject));


--
-- Name: teachers; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.teachers ENABLE ROW LEVEL SECURITY;

--
-- Name: user_settings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.user_settings ENABLE ROW LEVEL SECURITY;

--
-- Name: user_settings user_settings_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY user_settings_admin_all ON public.user_settings TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: user_settings user_settings_owner_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY user_settings_owner_all ON public.user_settings TO authenticated USING ((profile_id = auth.uid())) WITH CHECK ((profile_id = auth.uid()));


--
-- Name: weekly_schedule; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.weekly_schedule ENABLE ROW LEVEL SECURITY;

--
-- Name: weekly_schedule weekly_schedule_admin_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY weekly_schedule_admin_all ON public.weekly_schedule TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());


--
-- Name: weekly_schedule weekly_schedule_owner_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY weekly_schedule_owner_all ON public.weekly_schedule TO authenticated USING ((teacher_id = auth.uid())) WITH CHECK ((teacher_id = auth.uid()));


--
-- Name: weekly_schedule weekly_schedule_student_class_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY weekly_schedule_student_class_select ON public.weekly_schedule FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.students s
  WHERE ((s.profile_id = auth.uid()) AND (s.grade = weekly_schedule.grade) AND (s.class_number = weekly_schedule.class_number)))));


--
-- PostgreSQL database dump complete
--


