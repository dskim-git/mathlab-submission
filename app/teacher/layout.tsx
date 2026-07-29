"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { useEffect, useState } from "react";
import { supabase } from "@/lib/supabase/client";
import { buttonClasses } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { PageShell } from "@/components/dashboard/PageShell";

type TeacherProfile = {
  id: string;
  login_id: string;
  name: string;
  role: string;
  status: string;
};

type GateState = "loading" | "denied" | "ok";

export default function TeacherLayout({
  children,
}: {
  children: React.ReactNode;
}) {
  const pathname = usePathname();

  // 로그인·회원가입 페이지는 게이트 없이 항상 통과시키고 셸도 적용하지 않는다.
  const isPublicPage =
    pathname === "/teacher/login" || pathname === "/teacher/signup";

  const [gateState, setGateState] = useState<GateState>("loading");
  const [teacherName, setTeacherName] = useState("");
  const [teacherRole, setTeacherRole] = useState<"teacher" | "admin" | "">("");

  useEffect(() => {
    if (isPublicPage) {
      return;
    }

    let active = true;
    setGateState("loading");

    (async () => {
      const {
        data: { session },
      } = await supabase.auth.getSession();

      if (!session) {
        if (active) setGateState("denied");
        return;
      }

      const { data: profile } = await supabase
        .from("profiles")
        .select("id, login_id, name, role, status")
        .eq("id", session.user.id)
        .maybeSingle();

      if (!active) return;

      const profileData = profile as TeacherProfile | null;

      if (
        !profileData ||
        profileData.status !== "approved" ||
        (profileData.role !== "teacher" && profileData.role !== "admin")
      ) {
        setGateState("denied");
        return;
      }

      setTeacherName(profileData.name);
      setTeacherRole(profileData.role as "teacher" | "admin");
      setGateState("ok");
    })();

    return () => {
      active = false;
    };
  }, [pathname, isPublicPage]);

  if (isPublicPage) {
    return <>{children}</>;
  }

  if (gateState === "loading") {
    return (
      <main className="min-h-screen px-6 py-10">
        <Card className="mx-auto max-w-3xl p-6 text-slate-300 sm:p-8">
          확인 중...
        </Card>
      </main>
    );
  }

  if (gateState === "denied") {
    return (
      <main className="min-h-screen px-6 py-10">
        <Card className="mx-auto max-w-3xl p-6 sm:p-8">
          <p className="text-sm font-semibold text-cyan-300">교사용 대시보드</p>

          <h1 className="mt-3 text-3xl font-bold">교사 로그인이 필요합니다</h1>

          <p className="mt-4 leading-7 text-slate-300">
            교사용 페이지는 승인된 교사·관리자 계정으로 로그인한 후에 이용할 수
            있습니다.
          </p>

          <div className="mt-8 flex flex-wrap gap-3">
            <Link href="/teacher/login" className={buttonClasses("primary")}>
              교사 로그인하러 가기
            </Link>

            <Link href="/" className={buttonClasses("neutral")}>
              홈으로 돌아가기
            </Link>
          </div>
        </Card>
      </main>
    );
  }

  return (
    <PageShell
      role="teacher"
      userName={teacherName}
      isAdmin={teacherRole === "admin"}
    >
      {children}
    </PageShell>
  );
}
