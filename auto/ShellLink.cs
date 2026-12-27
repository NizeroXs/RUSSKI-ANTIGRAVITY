using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;

[ComImport, Guid("00021401-0000-0000-C000-000000000046")]
public class ShellLinkCoClass {}

[ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("000214F9-0000-0000-C000-000000000046")]
public interface IShellLinkW {
    void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszFile, int cchMaxPath, IntPtr pfd, uint fFlags);
    void GetIDList(out IntPtr ppidl);
    void SetIDList(IntPtr pidl);
    void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszName, int cchMaxName);
    void SetDescription([In, MarshalAs(UnmanagedType.LPWStr)] string pszName);
    void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszDir, int cchMaxPath);
    void SetWorkingDirectory([In, MarshalAs(UnmanagedType.LPWStr)] string pszDir);
    void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszArgs, int cchMaxPath);
    void SetArguments([In, MarshalAs(UnmanagedType.LPWStr)] string pszArgs);
    void GetHotkey(out short pwHotkey);
    void SetHotkey(short wHotkey);
    void GetShowCmd(out int piShowCmd);
    void SetShowCmd(int iShowCmd);
    void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszIconPath, int cchIconPath, out int piIcon);
    void SetIconLocation([In, MarshalAs(UnmanagedType.LPWStr)] string pszIconPath, int iIcon);
    void SetRelativePath([In, MarshalAs(UnmanagedType.LPWStr)] string pszPathRel, uint dwReserved);
    void Resolve(IntPtr hwnd, uint fFlags);
    void SetPath([In, MarshalAs(UnmanagedType.LPWStr)] string pszFile);
}

public static class RaLnk {
    const int STGM_READ = 0;
    const int STGM_READWRITE = 2;
    const uint IO_REPARSE_TAG_MOUNT_POINT = 0xA0000003u;
    const uint IO_REPARSE_TAG_SYMLINK = 0xA000000Cu;
    const uint FILE_ATTRIBUTE_DIRECTORY = 0x10u;
    const uint FILE_ATTRIBUTE_REPARSE_POINT = 0x400u;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct WIN32_FIND_DATAW {
        public uint dwFileAttributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME ftCreationTime;
        public System.Runtime.InteropServices.ComTypes.FILETIME ftLastAccessTime;
        public System.Runtime.InteropServices.ComTypes.FILETIME ftLastWriteTime;
        public uint nFileSizeHigh;
        public uint nFileSizeLow;
        public uint dwReserved0;
        public uint dwReserved1;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
        public string cFileName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)]
        public string cAlternateFileName;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr FindFirstFileW(string lpFileName, out WIN32_FIND_DATAW lpFindFileData);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool FindClose(IntPtr hFindFile);

    public static bool IsLinkOrJunction(string path) {
        WIN32_FIND_DATAW fd;
        IntPtr h = FindFirstFileW(path, out fd);
        if (h == new IntPtr(-1)) return false;
        FindClose(h);
        if ((fd.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) == 0) return false;
        return fd.dwReserved0 == IO_REPARSE_TAG_SYMLINK || fd.dwReserved0 == IO_REPARSE_TAG_MOUNT_POINT;
    }

    public static bool IsAccessDenied(Exception ex) {
        while (ex != null) {
            if (ex is UnauthorizedAccessException || ex.HResult == unchecked((int)0x80070005)) return true;
            ex = ex.InnerException;
        }
        return false;
    }

    public static string[] Read(string path) {
        object obj = new ShellLinkCoClass();
        try {
            IPersistFile pf = (IPersistFile)obj;
            pf.Load(path, STGM_READ);
            IShellLinkW sl = (IShellLinkW)obj;
            StringBuilder sbTarget = new StringBuilder(1024);
            StringBuilder sbArgs = new StringBuilder(4096);
            StringBuilder sbCwd = new StringBuilder(1024);
            StringBuilder sbIcon = new StringBuilder(1024);
            int iconIdx = 0;
            sl.GetPath(sbTarget, sbTarget.Capacity, IntPtr.Zero, 0);
            sl.GetArguments(sbArgs, sbArgs.Capacity);
            sl.GetWorkingDirectory(sbCwd, sbCwd.Capacity);
            sl.GetIconLocation(sbIcon, sbIcon.Capacity, out iconIdx);
            string iconPath = sbIcon.ToString();
            string iconLoc = iconPath.Length > 0 ? (iconPath + "," + iconIdx.ToString()) : ("," + iconIdx.ToString());
            return new string[] { sbTarget.ToString(), sbArgs.ToString(), sbCwd.ToString(), iconLoc };
        } finally {
            Marshal.ReleaseComObject(obj);
        }
    }

    public static void Write(string path, string target, string args, string cwd, string iconPath, int iconIdx, bool hasDesc, string desc) {
        string parent = System.IO.Path.GetDirectoryName(path);
        if (!string.IsNullOrEmpty(parent) && !System.IO.Directory.Exists(parent)) {
            System.IO.Directory.CreateDirectory(parent);
        }
        bool existed = System.IO.File.Exists(path);
        object obj = new ShellLinkCoClass();
        try {
            IPersistFile pf = (IPersistFile)obj;
            if (existed) {
                pf.Load(path, STGM_READWRITE);
            }
            IShellLinkW sl = (IShellLinkW)obj;
            sl.SetPath(target);
            sl.SetArguments(args ?? "");
            sl.SetWorkingDirectory(cwd ?? "");
            sl.SetIconLocation(iconPath ?? "", iconIdx);
            if (hasDesc) {
                sl.SetDescription(desc ?? "");
            }
            pf.Save(path, true);
        } finally {
            Marshal.ReleaseComObject(obj);
        }
    }
}
