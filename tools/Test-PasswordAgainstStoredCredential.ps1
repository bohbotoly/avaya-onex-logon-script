param([Parameter(Mandatory)][string]$Password, [string]$Target = 'Avaya one-X Communicator | Sip')
# Compares a candidate password with the blob stored in the Credential Manager entry the way one-X writes it
# (UTF-16LE + one trailing 0x00 byte). Prints only metadata and a boolean - never the stored secret.
# Handy to validate a derivation scheme (Get-DerivedStationPassword) against a credential the GUI created.
$code = @"
using System; using System.Runtime.InteropServices; using System.Text;
public static class CredCmp {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct CREDENTIAL { public uint Flags; public uint Type; public string TargetName; public string Comment;
    public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten; public uint CredentialBlobSize; public IntPtr CredentialBlob;
    public uint Persist; public uint AttributeCount; public IntPtr Attributes; public string TargetAlias; public string UserName; }
  [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CredRead(string target, uint type, uint flags, out IntPtr cred);
  [DllImport("advapi32.dll", SetLastError = true)] static extern void CredFree(IntPtr cred);
  public static string Compare(string target, string expectedPassword) {
    IntPtr p; if (!CredRead(target, 1, 0, out p)) return "no credential '" + target + "' (Win32 " + Marshal.GetLastWin32Error() + ")";
    try { CREDENTIAL c = (CREDENTIAL)Marshal.PtrToStructure(p, typeof(CREDENTIAL));
      byte[] blob = new byte[c.CredentialBlobSize]; Marshal.Copy(c.CredentialBlob, blob, 0, blob.Length);
      byte[] exp = Encoding.Unicode.GetBytes(expectedPassword);
      bool sameChars = blob.Length >= exp.Length;
      for (int i = 0; sameChars && i < exp.Length; i++) if (blob[i] != exp[i]) sameChars = false;
      bool sameLen = blob.Length == exp.Length + 1;
      return "userName=" + c.UserName + " storedBlobBytes=" + blob.Length + " expectedBytes=" + (exp.Length + 1) + " passwordMatches=" + (sameChars && sameLen);
    } finally { CredFree(p); } }
}
"@
Add-Type -TypeDefinition $code -Language CSharp
[CredCmp]::Compare($Target, $Password)
