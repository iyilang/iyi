# peak_working_set.ps1 STDOUT STDERR EXE ARGS...: runs EXE with ARGS, its output and error streams written to the
# STDOUT and STDERR files, then prints "peak working set: <MB> MB" and "wall time: <s> s" and exits with EXE's exit
# status. The peak is the process's PeakWorkingSetSize (GetProcessMemoryInfo on its handle after it exits), the
# Windows counterpart of the peak RSS that /usr/bin/time reports. EXE's process id is written to STDERR.pid while it
# runs: stopping this script does not stop EXE, so a caller interrupted meanwhile stops EXE by that id.
# bench/selfhost_fixed_point_exercise.sh uses it on Windows hosts.
$out, $err, $exe, $rest = $args
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class IyiPeak {
  [StructLayout(LayoutKind.Sequential)]
  public struct Counters { public uint cb, faults; public UIntPtr peakWS, ws, a, b, c, d, pagefile, peakPagefile; }
  [DllImport("psapi.dll")] public static extern bool GetProcessMemoryInfo(IntPtr h, out Counters c, uint size);
}
'@
$line = ($rest | ForEach-Object { if ($_ -match '[\s"]' -or $_ -eq '') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' '
$clock = [Diagnostics.Stopwatch]::StartNew()
$p = Start-Process -FilePath $exe -ArgumentList $line -RedirectStandardOutput $out -RedirectStandardError $err -NoNewWindow -PassThru
Set-Content -Path "$err.pid" -Value $p.Id -Encoding ascii
$handle = $p.Handle
$p.WaitForExit()
$clock.Stop()
$c = New-Object IyiPeak+Counters
if (-not [IyiPeak]::GetProcessMemoryInfo($handle, [ref]$c, [Runtime.InteropServices.Marshal]::SizeOf($c))) {
  Write-Output "peak working set: ? MB"
} else {
  Write-Output ("peak working set: {0} MB" -f [int]($c.peakWS.ToUInt64() / 1MB))
}
Write-Output ("wall time: {0:F1} s" -f $clock.Elapsed.TotalSeconds)
exit $p.ExitCode
