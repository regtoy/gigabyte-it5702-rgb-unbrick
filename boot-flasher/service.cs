// It5702Recovery - temporary boot service.
// While this service stays in the "starting" state during automatic start-up, the Windows service manager does not
// continue with the services that come after it. During that window the service runs flash.ps1, then reports
// "running", lets flash.ps1 restart whatever it stopped, and stops itself.
// Build (install.ps1 does this automatically):
//   csc /nologo /target:exe /out:It5702Recovery.exe /r:System.ServiceProcess.dll service.cs
using System;
using System.Diagnostics;
using System.IO;
using System.ServiceProcess;
using System.Text;
using System.Threading;

public class It5702Recovery : ServiceBase
{
    string exeDir, workDir, logPath;

    public It5702Recovery()
    {
        ServiceName = "It5702Recovery";
        CanStop = true;
        AutoLog = false;
    }

    void Log(string s)
    {
        try
        {
            string line = DateTime.Now.ToString("HH:mm:ss.fff") + "  " + s + "\r\n";
            using (var fs = new FileStream(logPath, FileMode.Append, FileAccess.Write, FileShare.Read, 4096, FileOptions.WriteThrough))
            {
                byte[] b = Encoding.UTF8.GetBytes(line);
                fs.Write(b, 0, b.Length);
                fs.Flush(true);
            }
        }
        catch { }
    }

    // Runs the script. While pending=true it keeps asking the service manager for more time (holds the start-up).
    int RunPs(string extra, int timeoutMs, bool pending)
    {
        var psi = new ProcessStartInfo();
        psi.FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
        psi.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"" + Path.Combine(exeDir, "flash.ps1") + "\" "
                        + extra + " -ImagePath \"" + Path.Combine(exeDir, "image.bin") + "\" -WorkDir \"" + workDir + "\"";
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.WorkingDirectory = exeDir;
        using (var p = Process.Start(psi))
        {
            var sw = Stopwatch.StartNew();
            while (!p.WaitForExit(2000))
            {
                if (pending) RequestAdditionalTime(15000);
                if (sw.ElapsedMilliseconds > timeoutMs)
                {
                    Log("TIMEOUT (" + (timeoutMs / 1000) + " s) - killing the script: " + extra);
                    try { p.Kill(); } catch { }
                    return -999;
                }
            }
            return p.ExitCode;
        }
    }

    protected override void OnStart(string[] args)
    {
        exeDir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
        string[] cl = Environment.GetCommandLineArgs();
        workDir = cl.Length > 1 ? cl[1].TrimEnd('\\') : exeDir;
        logPath = Path.Combine(workDir, "service_log.txt");
        string mode = "probe";       // no mode.txt or unreadable: probe only, never write
        try { mode = File.ReadAllText(Path.Combine(exeDir, "mode.txt")).Trim(); } catch { }
        Log("==== " + DateTime.Now.ToString("yyyy-MM-dd") + " service started; mode=" + mode
            + " seconds since boot=" + (Stopwatch.GetTimestamp() / Stopwatch.Frequency));
        int rc = -1;
        try
        {
            RequestAdditionalTime(15000);
            rc = RunPs(mode == "write" ? "-Boot" : "-Boot -ProbeOnly", 170000, true);
        }
        catch (Exception e) { Log("ERROR: " + e.Message); }
        Log("flasher script finished; exit code=" + rc + " (0=done, 2=chip silent, 3=went silent midway, 4=safety stop, 1=error)");

        var t = new Thread(delegate()
        {
            try
            {
                Thread.Sleep(1500);
                int r2 = RunPs("-PostBoot", 150000, false);
                Log("post-boot step finished; exit code=" + r2);
            }
            catch (Exception e) { Log("ERROR (post-boot): " + e.Message); }
            finally
            {
                Log("service is stopping itself");
                try { Stop(); } catch { }
            }
        });
        t.IsBackground = false;
        t.Start();
    }

    protected override void OnStop() { }

    public static void Main()
    {
        ServiceBase.Run(new It5702Recovery());
    }
}
