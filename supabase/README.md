\# Supabase 제출용 데이터베이스 구성



\## 1. 스키마 생성



새 Supabase 프로젝트의 SQL Editor에서 다음 파일의 내용을 실행합니다.



\- `submission\_schema\_clean.sql`



이 파일은 public 스키마의 테이블, 함수, 트리거, RLS 정책을 생성합니다.



\## 2. 관리자 계정 생성



Supabase Dashboard에서 Authentication → Users → Add user를 선택해 제출용 관리자 계정을 생성합니다.



예시:



\- Email: `admin@mathlab.app`

\- Auto Confirm User: 활성화



그다음 SQL Editor에서 관리자 프로필을 추가합니다.



```sql

insert into public.profiles (

&#x20; id,

&#x20; login\_id,

&#x20; name,

&#x20; role,

&#x20; status,

&#x20; email

)

select

&#x20; id,

&#x20; 'admin',

&#x20; '관리자',

&#x20; 'admin',

&#x20; 'approved',

&#x20; email

from auth.users

where email = 'admin@mathlab.app'

on conflict (id) do update

set

&#x20; login\_id = excluded.login\_id,

&#x20; name = excluded.name,

&#x20; role = excluded.role,

&#x20; status = excluded.status,

&#x20; email = excluded.email;


\## 3. 기본 교육 콘텐츠 가져오기

새 Supabase 프로젝트에서 **Connect → Session pooler**의 연결 문자열을 확인합니다.

연결 문자열 형식은 다음과 같습니다.

```text
postgresql://postgres.프로젝트REF:[YOUR-PASSWORD]@호스트주소:5432/postgres

\copy public.subjects FROM 'C:/git-math/mathlab-submission-clean/supabase/seed-export/subjects.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')

주의: 아래 `\copy` 명령은 대상 테이블이 비어 있는 새 Supabase 프로젝트에서 한 번만 실행합니다. 이미 데이터가 들어 있는 상태에서 다시 실행하면 중복 키 오류가 발생합니다.

