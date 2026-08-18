param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$TypeRegex, [Parameter(Mandatory)][string]$MethodRegex)
# Full IL disassembler using System.Reflection.Emit.OpCodes for the opcode table and System.Reflection.Metadata for token resolution.
Add-Type -AssemblyName System.Reflection.Metadata
Add-Type -AssemblyName System.Collections.Immutable
$fs = [System.IO.File]::OpenRead($Path)
$pe = [System.Reflection.PortableExecutable.PEReader]::new($fs)
$md = [System.Reflection.Metadata.PEReaderExtensions]::GetMetadataReader($pe)
$tok = [System.Reflection.Metadata.Ecma335.MetadataTokens]

$one = @{}; $two = @{}
foreach ($f in [System.Reflection.Emit.OpCodes].GetFields([System.Reflection.BindingFlags]::Public -bor [System.Reflection.BindingFlags]::Static)) {
    $oc = $f.GetValue($null)
    if ($oc.Size -eq 1) { $one[[int]($oc.Value -band 0xFF)] = $oc } else { $two[[int]($oc.Value -band 0xFF)] = $oc }
}
function Resolve-Token([int]$token) {
    try {
        $h = $tok::EntityHandle($token)
        switch ($h.Kind) {
            'MethodDefinition' { $m = $md.GetMethodDefinition([System.Reflection.Metadata.MethodDefinitionHandle]$h); $t = $md.GetTypeDefinition($m.GetDeclaringType()); return ($md.GetString($t.Name) + "::" + $md.GetString($m.Name)) }
            'MemberReference' { $mr = $md.GetMemberReference([System.Reflection.Metadata.MemberReferenceHandle]$h); $parent = $mr.Parent; $pn = '?'
                if ($parent.Kind -eq 'TypeReference') { $tr = $md.GetTypeReference([System.Reflection.Metadata.TypeReferenceHandle]$parent); $pn = $md.GetString($tr.Name) }
                elseif ($parent.Kind -eq 'TypeDefinition') { $td = $md.GetTypeDefinition([System.Reflection.Metadata.TypeDefinitionHandle]$parent); $pn = $md.GetString($td.Name) }
                elseif ($parent.Kind -eq 'TypeSpecification') { $pn = 'TypeSpec' }
                return ($pn + "::" + $md.GetString($mr.Name)) }
            'MethodSpecification' { $ms = $md.GetMethodSpecification([System.Reflection.Metadata.MethodSpecificationHandle]$h); return (Resolve-Token ($tok::GetToken($ms.Method))) + "<T>" }
            'FieldDefinition' { $f = $md.GetFieldDefinition([System.Reflection.Metadata.FieldDefinitionHandle]$h); return ("fld " + $md.GetString($f.Name)) }
            'TypeReference' { $tr = $md.GetTypeReference([System.Reflection.Metadata.TypeReferenceHandle]$h); return ("type " + $md.GetString($tr.Name)) }
            'TypeDefinition' { $td = $md.GetTypeDefinition([System.Reflection.Metadata.TypeDefinitionHandle]$h); return ("type " + $md.GetString($td.Name)) }
            'TypeSpecification' { return "typespec" }
            default { return "tok:" + $h.Kind }
        }
    } catch { return ("tok:0x{0:X8}" -f $token) }
}
foreach ($th in $md.TypeDefinitions) {
    $t = $md.GetTypeDefinition($th)
    $tn = $md.GetString($t.Namespace) + "." + $md.GetString($t.Name)
    if ($tn -notmatch $TypeRegex) { continue }
    foreach ($mh in $t.GetMethods()) {
        $m = $md.GetMethodDefinition($mh); $mn = $md.GetString($m.Name)
        if ($mn -notmatch $MethodRegex) { continue }
        if ($m.RelativeVirtualAddress -eq 0) { continue }
        $body = [System.Reflection.Metadata.PEReaderExtensions]::GetMethodBody($pe, $m.RelativeVirtualAddress)
        $il = $body.GetILBytes()
        Write-Output "### $tn::$mn  (IL size $($il.Length))"
        $i = 0
        while ($i -lt $il.Length) {
            $start = $i
            $b = $il[$i]
            if ($b -eq 0xFE) { $oc = $two[[int]$il[$i+1]]; $i += 2 } else { $oc = $one[[int]$b]; $i += 1 }
            if ($null -eq $oc) { Write-Output ("IL_{0:X4}: ??? 0x{1:X2}" -f $start, $b); continue }
            $operand = ''
            switch ($oc.OperandType.ToString()) {
                'InlineNone' { }
                'ShortInlineBrTarget' { $d = [sbyte]$il[$i]; $i += 1; $operand = ("IL_{0:X4}" -f ($i + $d)) }
                'InlineBrTarget' { $d = [BitConverter]::ToInt32($il, $i); $i += 4; $operand = ("IL_{0:X4}" -f ($i + $d)) }
                'ShortInlineI' { $operand = [sbyte]$il[$i]; $i += 1 }
                'InlineI' { $operand = [BitConverter]::ToInt32($il, $i); $i += 4 }
                'InlineI8' { $operand = [BitConverter]::ToInt64($il, $i); $i += 8 }
                'ShortInlineR' { $operand = [BitConverter]::ToSingle($il, $i); $i += 4 }
                'InlineR' { $operand = [BitConverter]::ToDouble($il, $i); $i += 8 }
                'ShortInlineVar' { $operand = "V_" + $il[$i]; $i += 1 }
                'InlineVar' { $operand = "V_" + [BitConverter]::ToUInt16($il, $i); $i += 2 }
                'InlineString' { $t32 = [BitConverter]::ToInt32($il, $i); $i += 4; $operand = '"' + $md.GetUserString($tok::UserStringHandle($t32 -band 0x00FFFFFF)) + '"' }
                'InlineSwitch' { $n = [BitConverter]::ToInt32($il, $i); $i += 4 + 4*$n; $operand = "switch[$n]" }
                'InlineSig' { $i += 4; $operand = 'sig' }
                default { $t32 = [BitConverter]::ToInt32($il, $i); $i += 4; $operand = Resolve-Token $t32 }
            }
            Write-Output ("IL_{0:X4}: {1,-12} {2}" -f $start, $oc.Name, $operand)
        }
    }
}
$fs.Dispose()
