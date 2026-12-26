# Choose which display receives touch input. Touch hardware: ThinkVision M14t Gen2.
param([string]$Target, [switch]$Elevated)
$ErrorActionPreference = 'Stop'
trap { Write-Host "ERROR: $_" -ForegroundColor Red; Start-Sleep 8; exit 1 }

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -TypeDefinition @'
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class Displays {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DisplayDevice {
        public int Size;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Name;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Description;
        public int Flags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Id;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Key;
    }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern bool EnumDisplayDevices(string adapter, uint index, ref DisplayDevice device, uint flags);

    const int Active = 1;
    const uint GetInterfaceName = 1;

    // Returns several paths when displays are duplicated.
    public static string[] MonitorPaths(string adapter) {
        var paths = new List<string>();
        var device = new DisplayDevice();
        device.Size = Marshal.SizeOf(device);
        for (uint i = 0; EnumDisplayDevices(adapter, i, ref device, GetInterfaceName); i++)
            if ((device.Flags & Active) != 0) paths.Add(device.Id);
        return paths.ToArray();
    }
}
'@

function Get-MonitorName([string]$Path) {
    $model, $instance = $Path.Split('#')[1, 2]
    $monitor = Get-CimInstance -Namespace root\wmi WmiMonitorID -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceName -like "DISPLAY\$model\${instance}_*" } | Select-Object -First 1
    $name = -join ($monitor.UserFriendlyName | Where-Object { $_ } | ForEach-Object { [char]$_ })
    if ($name) { $name } else { $model }
}

function Select-Display {
    $script:choice = $null
    $script:forms = @(foreach ($screen in [Windows.Forms.Screen]::AllScreens) {
        $paths = @([Displays]::MonitorPaths($screen.DeviceName))
        if (-not $paths) { continue }
        $form = New-Object Windows.Forms.Form -Property @{
            Text = 'Choose touch display'; FormBorderStyle = 'None'; StartPosition = 'Manual'
            Location = $screen.Bounds.Location; WindowState = 'Maximized'; TopMost = $true; KeyPreview = $true
        }
        $form.Add_KeyDown({ if ($_.KeyCode -eq 'Escape') { $script:forms[0].Close() } })
        foreach ($path in $paths) {
            $button = New-Object Windows.Forms.Button -Property @{
                Text = "$(Get-MonitorName $path)`n`nClick with the MOUSE to use touch on this screen`nEsc = cancel"
                Tag = $path; Dock = 'Top'; Height = [int]($screen.Bounds.Height / $paths.Count)
                Font = New-Object Drawing.Font('Segoe UI', 28); BackColor = 'MidnightBlue'; ForeColor = 'White'
            }
            $button.Add_Click({ $script:choice = $this.Tag; $script:forms[0].Close() })
            $form.Controls.Add($button)
        }
        $form
    })
    $script:forms | Select-Object -Skip 1 | ForEach-Object { $_.Show() }
    [Windows.Forms.Application]::Run($script:forms[0])
    $script:forms | ForEach-Object { $_.Dispose() }
    $script:choice
}

$devices = Get-PnpDevice -PresentOnly
$touch = @($devices | Where-Object InstanceId -like 'HID\VID_2D1F&PID_53D1&MI_00&COL01\*')
$usb = @($devices | Where-Object InstanceId -like 'USB\VID_2D1F&PID_53D1\*')
if ($touch.Count -ne 1 -or $usb.Count -ne 1) { throw 'M14t touch not found. Replug the USB-C cable and retry.' }

if (-not $Target) { $Target = Select-Display }
if (-not $Target) { Write-Host 'Cancelled, nothing changed.'; exit 0 }

# Use the enum: IsInRole('Administrator') looks up a group by that name and is always false.
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    if ($Elevated) { throw 'Could not get administrator rights.' }
    $p = Start-Process powershell.exe -Verb RunAs -Wait -PassThru -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Target `"$Target`" -Elevated"
    exit $p.ExitCode
}

$touchId = $touch[0].InstanceId.Split('\')[2].ToLower()
$name = "20-\\?\HID#VID_2D1F&PID_53D1&MI_00&Col01#$touchId#{4d1e55b2-f16f-11cf-88cb-001111000030}"
[Microsoft.Win32.Registry]::SetValue('HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Wisp\Pen\Digimon', $name, $Target, 'String')

# Windows only rereads the mapping when the touch controller restarts.
pnputil.exe /restart-device $usb[0].InstanceId
if ($LASTEXITCODE -ne 0) { throw "Mapping saved, but touch restart failed ($LASTEXITCODE). Replug the M14t." }

Write-Host "OK: touch mapped to $(Get-MonitorName $Target)." -ForegroundColor Green
Start-Sleep 3
