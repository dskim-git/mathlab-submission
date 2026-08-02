// MathLab 종료 진입점 (아이콘 내장 실행 파일).
//
// 같은 폴더의 scripts\stop-mathlab-portable.bat 을 콘솔 창 없이 실행해
// 포트 3000 의 MathLab 서버를 정리한 뒤 결과를 알려 준다.
//
// 종료 판정은 배치 파일 쪽에 맡긴다. 그 배치는 포트 3000 을 점유한 프로세스 중
// 명령행에 server.js 가 포함된 것만 종료하므로 다른 프로그램을 건드리지 않는다.
//
// 빌드: scripts\build-launcher.ps1 (csc.exe + /win32icon)

using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;

internal static class MathLabStopper
{
    private const string AppTitle = "MathLab";

    [STAThread]
    private static int Main()
    {
        string baseDir = Path.GetDirectoryName(Assembly.GetExecutingAssembly().Location);
        string batPath = Path.Combine(baseDir, @"scripts\stop-mathlab-portable.bat");

        if (!File.Exists(batPath))
        {
            MessageBox.Show(
                "종료 스크립트를 찾을 수 없습니다." + Environment.NewLine + Environment.NewLine +
                batPath + Environment.NewLine + Environment.NewLine +
                "portable 폴더 전체를 복사했는지 확인해 주세요.",
                AppTitle + " 종료 오류",
                MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }

        var startInfo = new ProcessStartInfo
        {
            FileName = batPath,
            UseShellExecute = false,
            CreateNoWindow = true,
            WindowStyle = ProcessWindowStyle.Hidden,
            WorkingDirectory = baseDir
        };

        try
        {
            using (Process process = Process.Start(startInfo))
            {
                if (process != null)
                {
                    process.WaitForExit();
                }
            }
        }
        catch (Exception ex)
        {
            MessageBox.Show(
                "종료 처리 중 문제가 발생했습니다." + Environment.NewLine + Environment.NewLine +
                ex.Message + Environment.NewLine + Environment.NewLine +
                "작업 관리자에서 node.exe 가 남아 있는지 확인해 주세요.",
                AppTitle + " 종료 오류",
                MessageBoxButtons.OK, MessageBoxIcon.Warning);
            return 1;
        }

        MessageBox.Show(
            "MathLab 서버를 종료했습니다." + Environment.NewLine + Environment.NewLine +
            "다시 사용하려면 'MathLab 실행' 을 실행해 주세요.",
            AppTitle + " 종료",
            MessageBoxButtons.OK, MessageBoxIcon.Information);

        return 0;
    }
}
