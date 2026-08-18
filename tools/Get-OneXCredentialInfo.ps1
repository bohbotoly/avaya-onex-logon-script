# Reads ONLY metadata of the Avaya one-X credential entry (no secret content is printed).
$code = @"
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class CredMeta {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct CREDENTIAL {
        public uint Flags;
        public uint Type;
        public string TargetName;
        public string Comment;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
        public uint CredentialBlobSize;
        public IntPtr CredentialBlob;
        public uint Persist;
        public uint AttributeCount;
        public IntPtr Attributes;
        public string TargetAlias;
        public string UserName;
    }

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredRead(string target, uint type, uint flags, out IntPtr credentialPtr);

    [DllImport("advapi32.dll", SetLastError = true)]
    static extern void CredFree(IntPtr cred);

    public static string Dump(string target) {
        IntPtr p;
        if (!CredRead(target, 1 /* CRED_TYPE_GENERIC */, 0, out p)) {
            return "CredRead failed, Win32 error " + Marshal.GetLastWin32Error();
        }
        try {
            CREDENTIAL c = (CREDENTIAL)Marshal.PtrToStructure(p, typeof(CREDENTIAL));
            var sb = new StringBuilder();
            sb.AppendLine("TargetName : " + c.TargetName);
            sb.AppendLine("Type       : " + c.Type + " (1=GENERIC)");
            sb.AppendLine("Flags      : " + c.Flags);
            sb.AppendLine("Persist    : " + c.Persist + " (1=SESSION 2=LOCAL_MACHINE 3=ENTERPRISE)");
            sb.AppendLine("UserName   : " + c.UserName);
            sb.AppendLine("Comment    : " + c.Comment);
            sb.AppendLine("TargetAlias: " + c.TargetAlias);
            sb.AppendLine("AttrCount  : " + c.AttributeCount);
            sb.AppendLine("BlobSize   : " + c.CredentialBlobSize + " bytes");
            if (c.CredentialBlobSize > 0 && c.CredentialBlob != IntPtr.Zero) {
                byte[] blob = new byte[c.CredentialBlobSize];
                Marshal.Copy(c.CredentialBlob, blob, 0, blob.Length);
                bool evenLen = (blob.Length % 2 == 0);
                bool oddBytesZero = true;
                for (int i = 1; i < blob.Length; i += 2) { if (blob[i] != 0) { oddBytesZero = false; break; } }
                sb.AppendLine("Blob looks like UTF-16LE text: " + (evenLen && oddBytesZero));
                sb.AppendLine("Blob char count if UTF-16LE  : " + (blob.Length / 2));
                sb.AppendLine("Blob ends with NUL terminator : " + (blob.Length >= 2 && blob[blob.Length-1] == 0 && blob[blob.Length-2] == 0));
            }
            return sb.ToString();
        } finally {
            CredFree(p);
        }
    }
}
"@
Add-Type -TypeDefinition $code -Language CSharp
[CredMeta]::Dump("Avaya one-X Communicator | Sip")
