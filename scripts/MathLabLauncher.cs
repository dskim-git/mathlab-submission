// MathLab 실행 진입점 (아이콘 내장 실행 파일).
//
// 왜 exe 인가:
//   .vbs 는 자체 아이콘을 가질 수 없고, .lnk 는 아이콘 경로가 절대경로여야
//   탐색기가 렌더링한다. 절대경로는 USB 로 옮기면 깨진다.
//   아이콘을 실행 파일 리소스에 박으면 어느 PC·드라이브에서도 항상 정상이다.
//
// 이 프로그램이 하는 일은 하나다.
//   같은 폴더의 scripts\MathLab-Launcher.ps1 을 콘솔 창 없이 실행하고,
//   그 종료 코드를 그대로 돌려준다.
//   로딩 창·서버 기동·대기·브라우저 열기는 전부 PowerShell 런처가 담당한다.
//
// 빌드: scripts\build-launcher.ps1 (csc.exe + /win32icon)

using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;

internal static class MathLabLauncher
{
    private const string AppTitle = "MathLab";

    [STAThread]
    private static int Main(string[] args)
    {
        // 실행 파일이 놓인 폴더(= portable 루트)를 기준으로 동작한다.
        // 바로가기로 실행하거나 드라이브 문자가 달라져도 안전하다.
        string baseDir = Path.GetDirectoryName(Assembly.GetExecutingAssembly().Location);
        string scriptPath = Path.Combine(baseDir, @"scripts\MathLab-Launcher.ps1");
        string logPath = Path.Combine(baseDir, "mathlab-server.log");

        if (!File.Exists(scriptPath))
        {
            ShowError(
                "실행 런처를 찾을 수 없습니다." + Environment.NewLine + Environment.NewLine +
                scriptPath + Environment.NewLine + Environment.NewLine +
                "portable 폴더 전체를 복사했는지 확인해 주세요.");
            return 1;
        }

        // PowerShell 실행 정책을 우회하고 프로필도 읽지 않게 해서 빠르게 띄운다.
        // CreateNoWindow + Hidden 을 함께 지정해 검은 콘솔 창이 한순간도 보이지 않게 한다.
        var startInfo = new ProcessStartInfo
        {
            FileName = "powershell.exe",
            Arguments =
                "-NoProfile -NonInteractive -ExecutionPolicy Bypass " +
                "-WindowStyle Hidden -File \"" + scriptPath + "\"" +
                BuildForwardedArgs(args),
            UseShellExecute = false,
            CreateNoWindow = true,
            WindowStyle = ProcessWindowStyle.Hidden,
            WorkingDirectory = baseDir
        };

        try
        {
            using (Process process = Process.Start(startInfo))
            {
                if (process == null)
                {
                    ShowError(
                        "PowerShell 을 실행할 수 없어 MathLab 을 시작하지 못했습니다." + Environment.NewLine + Environment.NewLine +
                        "예비 실행 방법: scripts\\MathLab 실행.vbs 를 직접 실행해 주세요." + Environment.NewLine + Environment.NewLine +
                        "로그 파일: " + logPath);
                    return 1;
                }

                process.WaitForExit();
                return process.ExitCode;
            }
        }
        catch (Exception ex)
        {
            ShowError(
                "MathLab 을 시작하지 못했습니다." + Environment.NewLine + Environment.NewLine +
                ex.Message + Environment.NewLine + Environment.NewLine +
                "예비 실행 방법: scripts\\MathLab 실행.vbs 를 직접 실행해 주세요." + Environment.NewLine + Environment.NewLine +
                "로그 파일: " + logPath);
            return 1;
        }
    }

    // 종료용 실행 파일이 -Stop 같은 인자를 넘길 수 있게 그대로 전달한다.
    private static string BuildForwardedArgs(string[] args)
    {
        if (args == null || args.Length == 0)
        {
            return string.Empty;
        }

        var builder = new System.Text.StringBuilder();
        foreach (string arg in args)
        {
            builder.Append(' ');
            if (arg.IndexOf(' ') >= 0)
            {
                builder.Append('"').Append(arg).Append('"');
            }
            else
            {
                builder.Append(arg);
            }
        }
        return builder.ToString();
    }

    private static void ShowError(string message)
    {
        MessageBox.Show(message, AppTitle + " 실행 오류",
            MessageBoxButtons.OK, MessageBoxIcon.Error);
    }
}
