"use client";

// /admin/students — 관리자가 학생 한 명 선택 후 그 학생의 옛+새 성찰 조회.
// 실제 UI 로직은 StudentsExplorer 공용 컴포넌트가 담당(/teacher/students 와 공유).
// admin RLS(ALL) 이라 전체 학생 보임.

import { getRoleTheme } from "@/lib/dashboard/roleTheme";
import { StudentsExplorer } from "@/components/students/StudentsExplorer";

export default function AdminStudentsPage() {
  const theme = getRoleTheme("admin");
  return (
    <>
      <div className="mb-6">
        <p className={`text-sm font-semibold ${theme.accentText}`}>학생</p>
        <h1 className="mt-1 text-2xl font-bold sm:text-3xl">학생 활동 기록</h1>
        <p className="mt-1 text-sm text-slate-400">
          학생을 선택해 옛 앱(Streamlit) 이식 성찰과 새 앱 성찰을 한 화면에서 봅니다.
        </p>
      </div>
      <StudentsExplorer accentText={theme.accentText} />
    </>
  );
}
