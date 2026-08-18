param([ValidateSet('Backup','Restore')][string]$Mode = 'Backup')
# Backs up / restores the "Avaya one-X Communicator | Sip" generic credential to a DPAPI-protected file (CurrentUser scope).
# The secret is never written to the console.
$target = 'Avaya one-X Communicator | Sip'
$file = Join-Path $PSScriptRoot 'onexc-cred.backup.dpapi'
$code = @"
using System; using System.Runtime.InteropServices; using System.Text;
public static class CredIO {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct CREDENTIAL { public uint Flags; public uint Type; public string TargetName; public string Comment;
    public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten; public uint CredentialBlobSize; public IntPtr CredentialBlob;
    public uint Persist; public uint AttributeCount; public IntPtr Attributes; public string TargetAlias; public string UserName; }
  [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CredRead(string target, uint type, uint flags, out IntPtr cred);
  [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CredWrite(ref CREDENTIAL cred, uint flags);
  [DllImport("advapi32.dll", SetLastError = true)] static extern void CredFree(IntPtr cred);
  // returns: userName \0 persist \0 base64(blob)
  public static string Export(string target) {
    IntPtr p; if (!CredRead(target, 1, 0, out p)) throw new Exception("CredRead failed: " + Marshal.GetLastWin32Error());
    try { CREDENTIAL c = (CREDENTIAL)Marshal.PtrToStructure(p, typeof(CREDENTIAL));
      byte[] blob = new byte[c.CredentialBlobSize]; if (c.CredentialBlobSize > 0) Marshal.Copy(c.CredentialBlob, blob, 0, blob.Length);
      return c.UserName + "\0" + c.Persist + "\0" + Convert.ToBase64String(blob); } finally { CredFree(p); } }
  public static void Import(string target, string packed) {
    string[] parts = packed.Split('\0'); byte[] blob = Convert.FromBase64String(parts[2]);
    CREDENTIAL c = new CREDENTIAL(); c.Type = 1; c.TargetName = target; c.UserName = parts[0]; c.Persist = uint.Parse(parts[1]);
    c.CredentialBlobSize = (uint)blob.Length; c.CredentialBlob = Marshal.AllocHGlobal(blob.Length);
    try { Marshal.Copy(blob, 0, c.CredentialBlob, blob.Length); if (!CredWrite(ref c, 0)) throw new Exception("CredWrite failed: " + Marshal.GetLastWin32Error()); }
    finally { Marshal.FreeHGlobal(c.CredentialBlob); } }
}
"@
Add-Type -TypeDefinition $code -Language CSharp
Add-Type -AssemblyName System.Security
if ($Mode -eq 'Backup') {
    $packed = [CredIO]::Export($target)
    $prot = [System.Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($packed), $null, 'CurrentUser')
    [IO.File]::WriteAllBytes($file, $prot)
    "Backup written: $file ($($prot.Length) bytes, DPAPI-protected). UserName field = $($packed.Split([char]0)[0]), Persist = $($packed.Split([char]0)[1])"
} else {
    $prot = [IO.File]::ReadAllBytes($file)
    $packed = [Text.Encoding]::UTF8.GetString([System.Security.Cryptography.ProtectedData]::Unprotect($prot, $null, 'CurrentUser'))
    [CredIO]::Import($target, $packed)
    "Restored credential '$target' (UserName = $($packed.Split([char]0)[0]))"
}
