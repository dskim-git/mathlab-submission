-- ============================================================
-- MathLab 연구대회 제출용 데모 기본 데이터
-- 생성 대상:
--   1. 학급 4개
--   2. 학생 명렬표 20명
--   3. 학급별 교과 접근 권한
--
-- 주의:
--   이 파일은 Auth 계정 생성 전에 먼저 실행해야 합니다.
--   교사 계정과 학생 계정은 이 SQL 실행 후 별도 스크립트로 생성합니다.
-- ============================================================

begin;

-- ------------------------------------------------------------
-- 1. 데모 학급
-- ------------------------------------------------------------

insert into public.school_classes (
  grade,
  class_number
)
select
  v.grade,
  v.class_number
from (
  values
    (1, 1),
    (1, 2),
    (2, 1),
    (2, 2)
) as v(grade, class_number)
where not exists (
  select 1
  from public.school_classes sc
  where sc.grade = v.grade
    and sc.class_number = v.class_number
);


-- ------------------------------------------------------------
-- 2. 데모 학생 명렬표
--
-- student_code:
--   학년 1자리 + 반 2자리 + 번호 2자리
--
-- 예:
--   10101 = 1학년 1반 1번
--   20205 = 2학년 2반 5번
--
-- 실제 로그인 ID:
--   2026 + student_code
-- ------------------------------------------------------------

insert into public.student_roster (
  school_year,
  grade,
  class_number,
  student_number,
  student_code,
  name
)
select
  v.school_year,
  v.grade,
  v.class_number,
  v.student_number,
  v.student_code,
  v.name
from (
  values
    -- 1학년 1반
    (2026, 1, 1, 1, '10101', '김민준'),
    (2026, 1, 1, 2, '10102', '박지우'),
    (2026, 1, 1, 3, '10103', '이서준'),
    (2026, 1, 1, 4, '10104', '최유진'),
    (2026, 1, 1, 5, '10105', '정하린'),

    -- 1학년 2반
    (2026, 1, 2, 1, '10201', '강민재'),
    (2026, 1, 2, 2, '10202', '윤서아'),
    (2026, 1, 2, 3, '10203', '한지호'),
    (2026, 1, 2, 4, '10204', '오채원'),
    (2026, 1, 2, 5, '10205', '임도현'),

    -- 2학년 1반
    (2026, 2, 1, 1, '20101', '김서연'),
    (2026, 2, 1, 2, '20102', '박준혁'),
    (2026, 2, 1, 3, '20103', '이수빈'),
    (2026, 2, 1, 4, '20104', '최민서'),
    (2026, 2, 1, 5, '20105', '정시우'),

    -- 2학년 2반
    (2026, 2, 2, 1, '20201', '강지민'),
    (2026, 2, 2, 2, '20202', '윤태현'),
    (2026, 2, 2, 3, '20203', '한서윤'),
    (2026, 2, 2, 4, '20204', '오현우'),
    (2026, 2, 2, 5, '20205', '임가영')
) as v(
  school_year,
  grade,
  class_number,
  student_number,
  student_code,
  name
)
where not exists (
  select 1
  from public.student_roster sr
  where sr.school_year = v.school_year
    and sr.student_code = v.student_code
);


-- ------------------------------------------------------------
-- 3. 학급별 교과 접근 권한
--
-- 1학년 1·2반: 공통수학1
-- 2학년 1·2반: 확률과통계
-- ------------------------------------------------------------

insert into public.class_subject_permissions (
  grade,
  class_number,
  subject
)
select
  v.grade,
  v.class_number,
  v.subject
from (
  values
    (1, 1, '공통수학1'),
    (1, 2, '공통수학1'),
    (2, 1, '확률과통계'),
    (2, 2, '확률과통계')
) as v(grade, class_number, subject)
where not exists (
  select 1
  from public.class_subject_permissions csp
  where csp.grade = v.grade
    and csp.class_number = v.class_number
    and csp.subject = v.subject
);


-- ------------------------------------------------------------
-- 4. 확인
-- ------------------------------------------------------------

do $$
declare
  v_class_count integer;
  v_roster_count integer;
  v_permission_count integer;
begin
  select count(*)
  into v_class_count
  from public.school_classes
  where (grade, class_number) in (
    (1, 1),
    (1, 2),
    (2, 1),
    (2, 2)
  );

  select count(*)
  into v_roster_count
  from public.student_roster
  where school_year = 2026
    and student_code in (
      '10101', '10102', '10103', '10104', '10105',
      '10201', '10202', '10203', '10204', '10205',
      '20101', '20102', '20103', '20104', '20105',
      '20201', '20202', '20203', '20204', '20205'
    );

  select count(*)
  into v_permission_count
  from public.class_subject_permissions
  where
    (grade = 1 and class_number in (1, 2) and subject = '공통수학1')
    or
    (grade = 2 and class_number in (1, 2) and subject = '확률과통계');

  if v_class_count <> 4 then
    raise exception
      '데모 학급 확인 실패: 예상 4개, 실제 %개',
      v_class_count;
  end if;

  if v_roster_count <> 20 then
    raise exception
      '데모 학생 명렬표 확인 실패: 예상 20명, 실제 %명',
      v_roster_count;
  end if;

  if v_permission_count <> 4 then
    raise exception
      '학급별 교과 권한 확인 실패: 예상 4개, 실제 %개',
      v_permission_count;
  end if;

  raise notice
    '데모 기본 데이터 확인 완료: 학급 %개, 학생 %명, 학급 교과 권한 %개',
    v_class_count,
    v_roster_count,
    v_permission_count;
end
$$;

commit;
