import { createClient } from "@supabase/supabase-js";

const SUPABASE_URL =
  process.env.NEXT_PUBLIC_SUPABASE_URL ??
  process.env.SUPABASE_URL;

const SERVICE_ROLE_KEY =
  process.env.SUPABASE_SERVICE_ROLE_KEY;

const SYNTH_EMAIL_DOMAIN =
  process.env.NEXT_PUBLIC_SYNTH_EMAIL_DOMAIN ??
  "mathlab.app";

if (!SUPABASE_URL) {
  console.error(
    "NEXT_PUBLIC_SUPABASE_URL 또는 SUPABASE_URL 환경변수가 없습니다."
  );
  process.exit(1);
}

if (!SERVICE_ROLE_KEY) {
  console.error(
    "SUPABASE_SERVICE_ROLE_KEY 환경변수가 없습니다."
  );
  process.exit(1);
}

const supabase = createClient(
  SUPABASE_URL,
  SERVICE_ROLE_KEY,
  {
    auth: {
      autoRefreshToken: false,
      persistSession: false,
    },
  }
);

function loginIdToEmail(loginId) {
  return `${loginId.trim().toLowerCase()}@${SYNTH_EMAIL_DOMAIN}`;
}

const PASSWORD = process.env.DEMO_ACCOUNT_PASSWORD ?? "11111111";

const users = [
  {
    loginId: "demo_teacher1",
    name: "김수학",
    role: "teacher",
  },
  {
    loginId: "demo_teacher2",
    name: "이수학",
    role: "teacher",
  },

  {
    loginId: "202610101",
    name: "김민준",
    role: "student",
    schoolYear: 2026,
    studentCode: "10101",
  },
  {
    loginId: "202610102",
    name: "박지우",
    role: "student",
    schoolYear: 2026,
    studentCode: "10102",
  },
  {
    loginId: "202610103",
    name: "이서준",
    role: "student",
    schoolYear: 2026,
    studentCode: "10103",
  },
  {
    loginId: "202610104",
    name: "최유진",
    role: "student",
    schoolYear: 2026,
    studentCode: "10104",
  },
  {
    loginId: "202610105",
    name: "정하린",
    role: "student",
    schoolYear: 2026,
    studentCode: "10105",
  },

  {
    loginId: "202610201",
    name: "강민재",
    role: "student",
    schoolYear: 2026,
    studentCode: "10201",
  },
  {
    loginId: "202610202",
    name: "윤서아",
    role: "student",
    schoolYear: 2026,
    studentCode: "10202",
  },
  {
    loginId: "202610203",
    name: "한지호",
    role: "student",
    schoolYear: 2026,
    studentCode: "10203",
  },
  {
    loginId: "202610204",
    name: "오채원",
    role: "student",
    schoolYear: 2026,
    studentCode: "10204",
  },
  {
    loginId: "202610205",
    name: "임도현",
    role: "student",
    schoolYear: 2026,
    studentCode: "10205",
  },

  {
    loginId: "202620101",
    name: "김서연",
    role: "student",
    schoolYear: 2026,
    studentCode: "20101",
  },
  {
    loginId: "202620102",
    name: "박준혁",
    role: "student",
    schoolYear: 2026,
    studentCode: "20102",
  },
  {
    loginId: "202620103",
    name: "이수빈",
    role: "student",
    schoolYear: 2026,
    studentCode: "20103",
  },
  {
    loginId: "202620104",
    name: "최민서",
    role: "student",
    schoolYear: 2026,
    studentCode: "20104",
  },
  {
    loginId: "202620105",
    name: "정시우",
    role: "student",
    schoolYear: 2026,
    studentCode: "20105",
  },

  {
    loginId: "202620201",
    name: "강지민",
    role: "student",
    schoolYear: 2026,
    studentCode: "20201",
  },
  {
    loginId: "202620202",
    name: "윤태현",
    role: "student",
    schoolYear: 2026,
    studentCode: "20202",
  },
  {
    loginId: "202620203",
    name: "한서윤",
    role: "student",
    schoolYear: 2026,
    studentCode: "20203",
  },
  {
    loginId: "202620204",
    name: "오현우",
    role: "student",
    schoolYear: 2026,
    studentCode: "20204",
  },
  {
    loginId: "202620205",
    name: "임가영",
    role: "student",
    schoolYear: 2026,
    studentCode: "20205",
  },
];

async function findUserByEmail(email) {
  let page = 1;
  const perPage = 1000;

  while (true) {
    const { data, error } =
      await supabase.auth.admin.listUsers({
        page,
        perPage,
      });

    if (error) {
      throw error;
    }

    const found = data.users.find(
      (user) => user.email?.toLowerCase() === email.toLowerCase()
    );

    if (found) {
      return found;
    }

    if (data.users.length < perPage) {
      return null;
    }

    page += 1;
  }
}

async function createOrUpdateUser(account) {
  const email = loginIdToEmail(account.loginId);
  const existing = await findUserByEmail(email);

  const metadata =
    account.role === "student"
      ? {
          login_id: account.loginId,
          name: account.name,
          role: "student",
          school_year: account.schoolYear,
          student_code: account.studentCode,
        }
      : {
          login_id: account.loginId,
          name: account.name,
          role: account.role,
        };

  if (existing) {
    const { error } =
      await supabase.auth.admin.updateUserById(
        existing.id,
        {
          password: PASSWORD,
          email_confirm: true,
          user_metadata: metadata,
        }
      );

    if (error) {
      throw error;
    }

    console.log(
      `UPDATED  ${account.loginId}  ${account.name}`
    );

    return;
  }

  const { error } =
    await supabase.auth.admin.createUser({
      email,
      password: PASSWORD,
      email_confirm: true,
      user_metadata: metadata,
    });

  if (error) {
    throw error;
  }

  console.log(
    `CREATED  ${account.loginId}  ${account.name}`
  );
}

async function main() {
  console.log("");
  console.log("Mathlab 데모 Auth 계정 생성 시작");
  console.log(`합성 이메일 도메인: ${SYNTH_EMAIL_DOMAIN}`);
  console.log("");

  for (const account of users) {
    try {
      await createOrUpdateUser(account);
    } catch (error) {
      console.error(
        `FAILED   ${account.loginId}  ${account.name}`
      );
      console.error(error);
      process.exitCode = 1;
    }
  }

  console.log("");
  console.log("Auth 계정 처리 완료");
  console.log(
    "아직 이 스크립트를 실행하지 마세요. 먼저 student_roster 시드가 필요합니다."
  );
}

main();



