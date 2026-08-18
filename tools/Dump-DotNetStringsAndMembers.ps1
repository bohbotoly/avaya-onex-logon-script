param([Parameter(Mandatory)][string]$Path, [string]$OutDir)
# Dumps the #US (user string) heap and type/method names of a .NET assembly using System.Reflection.Metadata (PowerShell 7).
Add-Type -AssemblyName System.Reflection.Metadata
Add-Type -AssemblyName System.Collections.Immutable
$fs = [System.IO.File]::OpenRead($Path)
try {
    $pe = [System.Reflection.PortableExecutable.PEReader]::new($fs)
    $md = [System.Reflection.Metadata.PEReaderExtensions]::GetMetadataReader($pe)
    $name = [System.IO.Path]::GetFileNameWithoutExtension($Path)
    $ext = [System.Reflection.Metadata.Ecma335.MetadataReaderExtensions]
    $tok = [System.Reflection.Metadata.Ecma335.MetadataTokens]
    # --- user strings ---
    $strings = New-Object System.Collections.Generic.List[string]
    $heapSize = $ext::GetHeapSize($md, [System.Reflection.Metadata.Ecma335.HeapIndex]::UserString)
    $handle = $tok::UserStringHandle(1)
    while (-not $handle.IsNil) {
        try { $s = $md.GetUserString($handle) } catch { break }
        if ($s -ne $null -and $s.Length -gt 0) { $strings.Add($s) }
        $handle = $ext::GetNextHandle($md, $handle)
        if ($tok::GetHeapOffset($handle) -ge $heapSize) { break }
    }
    $strings | Set-Content -Path (Join-Path $OutDir "$name.userstrings.txt") -Encoding UTF8
    # --- types & methods ---
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($th in $md.TypeDefinitions) {
        $t = $md.GetTypeDefinition($th)
        $tn = $md.GetString($t.Namespace) + "." + $md.GetString($t.Name)
        foreach ($mh in $t.GetMethods()) { $m = $md.GetMethodDefinition($mh); $lines.Add("$tn::" + $md.GetString($m.Name)) }
        foreach ($fh in $t.GetFields())  { $f = $md.GetFieldDefinition($fh);  $lines.Add("$tn." + $md.GetString($f.Name) + " (field)") }
        foreach ($ph in $t.GetProperties()) { $p = $md.GetPropertyDefinition($ph); $lines.Add("$tn." + $md.GetString($p.Name) + " (prop)") }
    }
    $lines | Set-Content -Path (Join-Path $OutDir "$name.members.txt") -Encoding UTF8
    "{0}: {1} user strings, {2} members" -f $name, $strings.Count, $lines.Count
} finally { $fs.Dispose() }
