# CoreAudioSessions.ps1
# Enumerates and controls per-app audio sessions across ALL active Windows render endpoints
# (matching Windows 11 Volume Mixer behavior when virtual audio routers like FxSound are active).

if (-not ('YourMixer.CoreAudio' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;

namespace YourMixer {
    public class SessionInfo {
        public string AppName { get; set; }
        public string ExeName { get; set; }
        public int Pid { get; set; }
        public int State { get; set; }
        public float Volume { get; set; }
        public bool Muted { get; set; }
        public string DeviceId { get; set; }
        public string DeviceName { get; set; }
    }

    public static class CoreAudio {
        private static readonly Guid IID_IAudioSessionManager2 = new Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F");
        private static readonly PROPERTYKEY PKEY_Device_FriendlyName = new PROPERTYKEY {
            fmtid = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"),
            pid = 14
        };
        private const int eRender = 0;
        private const int DEVICE_STATE_ACTIVE = 1;
        private const int CLSCTX_ALL = 23;

        [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
        private class MMDeviceEnumerator {}

        [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IMMDeviceEnumerator {
            int EnumAudioEndpoints(int dataFlow, int dwStateMask, out IMMDeviceCollection ppDevices);
            int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice ppEndpoint);
        }

        [Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IMMDeviceCollection {
            int GetCount(out int pcDevices);
            int Item(int nDevice, out IMMDevice ppDevice);
        }

        [Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IMMDevice {
            int Activate(ref Guid iid, int dwClsCtx, IntPtr pActivationParams, [MarshalAs(UnmanagedType.IUnknown)] out object ppInterface);
            int OpenPropertyStore(int stgmAccess, out IPropertyStore ppProperties);
            int GetId([MarshalAs(UnmanagedType.LPWStr)] out string ppstrId);
        }

        [Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IPropertyStore {
            int GetCount(out int cProps);
            int GetAt(int iProp, out PROPERTYKEY pkey);
            int GetValue(ref PROPERTYKEY key, out PROPVARIANT pv);
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct PROPERTYKEY { public Guid fmtid; public int pid; }

        [StructLayout(LayoutKind.Sequential)]
        private struct PROPVARIANT { public ushort vt, r1, r2, r3; public IntPtr p, p2; }

        [Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IAudioSessionManager2 {
            int GetAudioSessionControl(IntPtr AudioSessionGuid, int StreamFlags, out IntPtr SessionControl);
            int GetSimpleAudioVolume(IntPtr AudioSessionGuid, int StreamFlags, out IntPtr AudioVolume);
            int GetSessionEnumerator(out IAudioSessionEnumerator SessionEnum);
        }

        [Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IAudioSessionEnumerator {
            int GetCount(out int SessionCount);
            int GetSession(int idx, out IAudioSessionControl2 Session);
        }

        [Guid("bfb7ff88-7239-4fc9-8fa2-07c950be9c6d"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IAudioSessionControl2 {
            int GetState(out int pRetVal);
            int GetDisplayName([MarshalAs(UnmanagedType.LPWStr)] out string pRetVal);
            int SetDisplayName([MarshalAs(UnmanagedType.LPWStr)] string Value, ref Guid EventContext);
            int GetIconPath([MarshalAs(UnmanagedType.LPWStr)] out string pRetVal);
            int SetIconPath([MarshalAs(UnmanagedType.LPWStr)] string Value, ref Guid EventContext);
            int GetGroupingParam(out Guid pRetVal);
            int SetGroupingParam(ref Guid Override, ref Guid EventContext);
            int RegisterAudioSessionNotification(IntPtr NewNotifications);
            int UnregisterAudioSessionNotification(IntPtr NewNotifications);
            int GetSessionIdentifier([MarshalAs(UnmanagedType.LPWStr)] out string pRetVal);
            int GetSessionInstanceIdentifier([MarshalAs(UnmanagedType.LPWStr)] out string pRetVal);
            int GetProcessId(out int pRetVal);
            int IsSystemSoundsSession();
        }

        [Guid("87CE5498-68D6-44E5-9215-6DA47EF883D8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface ISimpleAudioVolume {
            int SetMasterVolume(float fLevel, ref Guid EventContext);
            int GetMasterVolume(out float pfLevel);
            int SetMute([MarshalAs(UnmanagedType.Bool)] bool bMute, ref Guid EventContext);
            int GetMute([MarshalAs(UnmanagedType.Bool)] out bool pbMute);
        }

        public static List<SessionInfo> GetSessions(string[] excludeApps, bool ignoreSystemSound) {
            var results = new List<SessionInfo>();
            var excluded = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (excludeApps != null) {
                foreach (var ex in excludeApps) {
                    var trimmed = (ex ?? "").Trim();
                    if (trimmed.Length > 0) {
                        excluded.Add(trimmed);
                        if (trimmed.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)) {
                            excluded.Add(trimmed.Substring(0, trimmed.Length - 4));
                        }
                    }
                }
            }

            var enumerator = (IMMDeviceEnumerator)new MMDeviceEnumerator();
            IMMDeviceCollection col;
            enumerator.EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, out col);
            int devCount;
            col.GetCount(out devCount);
            var iid = IID_IAudioSessionManager2;
            var pk = PKEY_Device_FriendlyName;

            for (int i = 0; i < devCount; i++) {
                IMMDevice dev;
                col.Item(i, out dev);
                string devId;
                dev.GetId(out devId);
                string devName = "";
                try {
                    IPropertyStore ps;
                    dev.OpenPropertyStore(0, out ps);
                    PROPVARIANT pv;
                    ps.GetValue(ref pk, out pv);
                    devName = Marshal.PtrToStringUni(pv.p) ?? "";
                } catch {}

                object oMgr = null;
                try {
                    dev.Activate(ref iid, CLSCTX_ALL, IntPtr.Zero, out oMgr);
                } catch { continue; }
                var mgr = (IAudioSessionManager2)oMgr;
                IAudioSessionEnumerator se;
                if (mgr.GetSessionEnumerator(out se) != 0 || se == null) continue;
                int sc;
                se.GetCount(out sc);

                for (int s = 0; s < sc; s++) {
                    IAudioSessionControl2 ctrl;
                    if (se.GetSession(s, out ctrl) != 0 || ctrl == null) continue;
                    int pid;
                    ctrl.GetProcessId(out pid);
                    if (ignoreSystemSound && pid == 0) continue;

                    string procName = pid == 0 ? "SystemSounds" : "";
                    if (pid != 0) {
                        try { procName = Process.GetProcessById(pid).ProcessName; }
                        catch { continue; }
                    }
                    if (string.IsNullOrEmpty(procName) || excluded.Contains(procName)) continue;

                    int state = 0;
                    ctrl.GetState(out state);
                    float vol = 1f;
                    bool muted = false;
                    var sav = ctrl as ISimpleAudioVolume;
                    if (sav != null) {
                        sav.GetMasterVolume(out vol);
                        sav.GetMute(out muted);
                    }

                    results.Add(new SessionInfo {
                        AppName = procName,
                        ExeName = pid == 0 ? "SystemSounds" : procName + ".exe",
                        Pid = pid,
                        State = state,
                        Volume = vol,
                        Muted = muted,
                        DeviceId = devId,
                        DeviceName = devName
                    });
                }
            }
            return results;
        }

        public static void SetAppVolume(string appName, float level) {
            if (level < 0f) level = 0f;
            if (level > 1f) level = 1f;
            ForEachMatchingSession(appName, sav => {
                Guid ctx = Guid.Empty;
                sav.SetMasterVolume(level, ref ctx);
            });
        }

        public static void StepAppVolume(string appName, float delta) {
            ForEachMatchingSession(appName, sav => {
                float cur;
                if (sav.GetMasterVolume(out cur) == 0) {
                    float next = Math.Max(0f, Math.Min(1f, cur + delta));
                    Guid ctx = Guid.Empty;
                    sav.SetMasterVolume(next, ref ctx);
                }
            });
        }

        public static void ToggleAppMute(string appName) {
            bool targetMute = false;
            bool first = true;
            ForEachMatchingSession(appName, sav => {
                if (first) {
                    bool cur;
                    if (sav.GetMute(out cur) == 0) targetMute = !cur;
                    first = false;
                }
                Guid ctx = Guid.Empty;
                sav.SetMute(targetMute, ref ctx);
            });
        }

        private static void ForEachMatchingSession(string appName, Action<ISimpleAudioVolume> action) {
            if (string.IsNullOrWhiteSpace(appName)) return;
            var target = appName.Trim();
            if (target.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)) {
                target = target.Substring(0, target.Length - 4);
            }

            var enumerator = (IMMDeviceEnumerator)new MMDeviceEnumerator();
            IMMDeviceCollection col;
            enumerator.EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, out col);
            int devCount;
            col.GetCount(out devCount);
            var iid = IID_IAudioSessionManager2;

            for (int i = 0; i < devCount; i++) {
                IMMDevice dev;
                col.Item(i, out dev);
                object oMgr = null;
                try { dev.Activate(ref iid, CLSCTX_ALL, IntPtr.Zero, out oMgr); }
                catch { continue; }
                var mgr = (IAudioSessionManager2)oMgr;
                IAudioSessionEnumerator se;
                if (mgr.GetSessionEnumerator(out se) != 0 || se == null) continue;
                int sc;
                se.GetCount(out sc);

                for (int s = 0; s < sc; s++) {
                    IAudioSessionControl2 ctrl;
                    if (se.GetSession(s, out ctrl) != 0 || ctrl == null) continue;
                    int pid;
                    ctrl.GetProcessId(out pid);
                    string procName = pid == 0 ? "SystemSounds" : "";
                    if (pid != 0) {
                        try { procName = Process.GetProcessById(pid).ProcessName; }
                        catch { continue; }
                    }
                    if (!string.Equals(procName, target, StringComparison.OrdinalIgnoreCase)) continue;
                    var sav = ctrl as ISimpleAudioVolume;
                    if (sav != null) action(sav);
                }
            }
        }
    }
}
'@
}

function Get-AllAudioSessions {
    param(
        [string[]]$ExcludeApps = @(),
        [switch]$IgnoreSystemSound
    )
    return [YourMixer.CoreAudio]::GetSessions($ExcludeApps, $IgnoreSystemSound.IsPresent)
}

function Set-AppVolumeLevel {
    param([string]$AppName, [float]$Level)
    [YourMixer.CoreAudio]::SetAppVolume($AppName, $Level)
}

function Step-AppVolumeLevel {
    param([string]$AppName, [float]$Delta)
    [YourMixer.CoreAudio]::StepAppVolume($AppName, $Delta)
}

function Toggle-AppMuteState {
    param([string]$AppName)
    [YourMixer.CoreAudio]::ToggleAppMute($AppName)
}
