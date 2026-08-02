import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  distDir: ".next",
  // 심사용 PC(Node.js 미설치)에서 동봉 runtime\node.exe 로 바로 구동하기 위한
  // 자립형 출력. .next/standalone 에 server.js + 필요한 node_modules 만 생성된다.
  // public 과 .next/static 은 자동 복사되지 않으므로 scripts/prepare-portable.ps1 이 처리한다.
  output: "standalone",
};

export default nextConfig;