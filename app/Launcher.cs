using System;
using System.Diagnostics;
using System.IO;
using System.Text;

// WordTick 启动器：把 PowerShell 藏在后台，双击时不闪控制台窗口。
internal static class WordTickLauncher
{
    [STAThread]
    private static int Main(string[] args)
    {
        string dir = AppDomain.CurrentDomain.BaseDirectory;
        string script = Path.Combine(dir, "WordTick.ps1");
        if (!File.Exists(script))
        {
            return 2;
        }

        StringBuilder sb = new StringBuilder();
        sb.Append("-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"");
        sb.Append(script);
        sb.Append("\"");
        for (int i = 0; i < args.Length; i++)
        {
            sb.Append(' ');
            sb.Append(Quote(args[i]));
        }

        ProcessStartInfo psi = new ProcessStartInfo("powershell.exe", sb.ToString());
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.WindowStyle = ProcessWindowStyle.Hidden;
        psi.WorkingDirectory = dir;
        Process.Start(psi);
        return 0;
    }

    private static string Quote(string value)
    {
        if (value == null) { value = string.Empty; }
        // CommandLineToArgvW 规则：引号前的反斜杠要翻倍，引号本身要转义；
        // 收尾引号前的反斜杠同样翻倍，否则结尾的 \ 会把收尾引号变成字面引号，
        // 让 -DataDir "C:\dir\" 这类参数吞掉后面的开关。
        StringBuilder sb = new StringBuilder();
        sb.Append('"');
        int slashes = 0;
        foreach (char c in value)
        {
            if (c == '\\') { slashes++; continue; }
            if (c == '"') { sb.Append('\\', slashes * 2 + 1); }
            else { sb.Append('\\', slashes); }
            slashes = 0;
            sb.Append(c);
        }
        sb.Append('\\', slashes * 2);
        sb.Append('"');
        return sb.ToString();
    }
}
