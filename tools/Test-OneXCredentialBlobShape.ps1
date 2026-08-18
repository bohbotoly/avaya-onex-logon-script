# Checks ONLY the *shape* of the credential blob (printable-ASCII heuristic). Prints no secret bytes.
$code = @"
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class CredShape {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct CREDENTIAL {
        public uint Flags; public uint Type; public string TargetName; public string Comment;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
        public uint CredentialBlobSize; public IntPtr CredentialBlob; public uint Persist;
        public uint AttributeCount; public IntPtr Attributes; public string TargetAlias; public string UserName;
    }
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredRead(string target, uint type, uint flags, out IntPtr credentialPtr);
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern void CredFree(IntPtr cred);

    public static string Check(string target) {
        IntPtr p;
        if (!CredRead(target, 1, 0, out p)) return "CredRead failed " + Marshal.GetLastWin32Error();
        try {
            CREDENTIAL c = (CREDENTIAL)Marshal.PtrToStructure(p, typeof(CREDENTIAL));
            byte[] blob = new byte[c.CredentialBlobSize];
            Marshal.Copy(c.CredentialBlob, blob, 0, blob.Length);
            int printable = 0, digits = 0, letters = 0, other = 0, nul = 0;
            for (int i = 0; i < blob.Length; i++) {
                byte b = blob[i];
                if (b == 0) nul++;
                else if (b >= 0x30 && b <= 0x39) { digits++; printable++; }
                else if ((b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)) { letters++; printable++; }
                else if (b >= 0x20 && b <= 0x7E) { other++; printable++; }
            }
            return "len=" + blob.Length + " printableASCII=" + printable + " digits=" + digits + " letters=" + letters + " otherPrintable=" + other + " NUL=" + nul + " nonPrintable=" + (blob.Length - printable - nul);
        } finally { CredFree(p); }
    }
}
"@
Add-Type -TypeDefinition $code -Language CSharp
[CredShape]::Check("Avaya one-X Communicator | Sip")
