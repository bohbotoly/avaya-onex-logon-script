param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$TypeRegex, [string]$MethodRegex = '.*')
# Poor-man's decompiler: for each method of types matching $TypeRegex, list call/callvirt/newobj targets and ldstr literals in IL order.
Add-Type -AssemblyName System.Reflection.Metadata
Add-Type -AssemblyName System.Collections.Immutable
$fs = [System.IO.File]::OpenRead($Path)
$pe = [System.Reflection.PortableExecutable.PEReader]::new($fs)
$md = [System.Reflection.Metadata.PEReaderExtensions]::GetMetadataReader($pe)
$tok = [System.Reflection.Metadata.Ecma335.MetadataTokens]

function Resolve-Token([int]$token) {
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
        default { return "tok:" + $h.Kind }
    }
}

# opcode sizes for single-byte opcodes: map opcode -> operand size (bytes)
$op1 = @{}
# inline none (0)
foreach ($b in 0x00..0x25) { $op1[$b] = 0 }
$op1[0x26]=0; $op1[0x27]=4; $op1[0x28]=4; $op1[0x29]=4; $op1[0x2A]=0
$op1[0x2B]=1; $op1[0x2C]=1; $op1[0x2D]=1; $op1[0x2E]=1; $op1[0x2F]=1; $op1[0x30]=1; $op1[0x31]=1; $op1[0x32]=1; $op1[0x33]=1; $op1[0x34]=1; $op1[0x35]=1; $op1[0x36]=1; $op1[0x37]=1
$op1[0x38]=4; $op1[0x39]=4; $op1[0x3A]=4; $op1[0x3B]=4; $op1[0x3C]=4; $op1[0x3D]=4; $op1[0x3E]=4; $op1[0x3F]=4; $op1[0x40]=4; $op1[0x41]=4; $op1[0x42]=4; $op1[0x43]=4; $op1[0x44]=4
foreach ($b in 0x46..0x6E) { $op1[$b] = 0 }
$op1[0x6F]=4; $op1[0x70]=4; $op1[0x71]=4; $op1[0x72]=4; $op1[0x73]=4; $op1[0x74]=4; $op1[0x75]=4; $op1[0x76]=0; $op1[0x79]=4; $op1[0x7A]=0; $op1[0x7B]=4; $op1[0x7C]=4; $op1[0x7D]=4; $op1[0x7E]=4; $op1[0x7F]=4; $op1[0x80]=4; $op1[0x81]=4; $op1[0x82]=0; $op1[0x83]=0; $op1[0x84]=0; $op1[0x85]=0; $op1[0x86]=0; $op1[0x87]=0; $op1[0x88]=0; $op1[0x89]=0; $op1[0x8A]=0; $op1[0x8B]=0; $op1[0x8C]=4; $op1[0x8D]=4; $op1[0x8E]=0; $op1[0x8F]=4
foreach ($b in 0x90..0x9F) { $op1[$b] = 0 }
foreach ($b in 0xA0..0xA2) { $op1[$b] = 0 }
$op1[0xA3]=4; $op1[0xA4]=4; $op1[0xA5]=4; $op1[0xB3]=0; $op1[0xB4]=0; $op1[0xB5]=0; $op1[0xB6]=0; $op1[0xB7]=0; $op1[0xB8]=0; $op1[0xB9]=0; $op1[0xBA]=0; $op1[0xC2]=4; $op1[0xC3]=0; $op1[0xC6]=4; $op1[0xD0]=4; $op1[0xD1]=0; $op1[0xD2]=0; $op1[0xD3]=0; $op1[0xD4]=0; $op1[0xD5]=0; $op1[0xD6]=0; $op1[0xD7]=0; $op1[0xD8]=0; $op1[0xD9]=0; $op1[0xDA]=0; $op1[0xDB]=0; $op1[0xDC]=0; $op1[0xDD]=4; $op1[0xDE]=1; $op1[0xDF]=0; $op1[0xE0]=0
$op1[0x1F]=1; $op1[0x20]=4; $op1[0x21]=8; $op1[0x22]=4; $op1[0x23]=8; $op1[0x0E]=1; $op1[0x0F]=1; $op1[0x10]=1; $op1[0x11]=1; $op1[0x12]=1; $op1[0x13]=1
# two-byte opcodes 0xFE xx
$op2 = @{ 0x00=0;0x01=0;0x02=0;0x03=0;0x04=0;0x05=0;0x06=4;0x07=4;0x09=2;0x0A=2;0x0B=2;0x0C=2;0x0D=2;0x0E=2;0x0F=0;0x11=0;0x12=1;0x13=0;0x14=0;0x15=4;0x16=4;0x17=0;0x18=0;0x19=1;0x1A=0;0x1C=4;0x1D=0;0x1E=0 }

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
        Write-Output "### $tn::$mn"
        $i = 0
        while ($i -lt $il.Length) {
            $b = $il[$i]
            if ($b -eq 0xFE) {
                $b2 = $il[$i+1]; $sz = $op2[[int]$b2]; if ($null -eq $sz) { $sz = 0 }
                $i += 2 + $sz; continue
            }
            $sz = $op1[[int]$b]; if ($null -eq $sz) { $sz = 0 }
            if ($b -eq 0x28 -or $b -eq 0x6F -or $b -eq 0x73) {   # call, callvirt, newobj
                $t32 = [BitConverter]::ToInt32($il, $i+1)
                $kind = @{0x28='call';0x6F='callvirt';0x73='newobj'}[[int]$b]
                Write-Output ("    {0,-8} {1}" -f $kind, (Resolve-Token $t32))
            } elseif ($b -eq 0x72) {  # ldstr
                $t32 = [BitConverter]::ToInt32($il, $i+1)
                $s = $md.GetUserString($tok::UserStringHandle($t32 -band 0x00FFFFFF))
                Write-Output ("    ldstr    ""{0}""" -f $s)
            } elseif ($b -eq 0x7B -or $b -eq 0x7D -or $b -eq 0x7E -or $b -eq 0x80) { # ldfld/stfld/ldsfld/stsfld
                $t32 = [BitConverter]::ToInt32($il, $i+1)
                $kind = @{0x7B='ldfld';0x7D='stfld';0x7E='ldsfld';0x80='stsfld'}[[int]$b]
                Write-Output ("    {0,-8} {1}" -f $kind, (Resolve-Token $t32))
            } elseif ($b -eq 0x45) { # switch
                $n = [BitConverter]::ToInt32($il, $i+1); $i += 1 + 4 + 4*$n; continue
            } elseif ($b -ge 0x16 -and $b -le 0x1E) { Write-Output ("    ldc.i4   {0}" -f ($b - 0x16)) }
            elseif ($b -eq 0x1F) { Write-Output ("    ldc.i4.s {0}" -f [sbyte]$il[$i+1]) }
            elseif ($b -eq 0x20) { Write-Output ("    ldc.i4   {0}" -f [BitConverter]::ToInt32($il, $i+1)) }
            elseif ($b -eq 0x15) { Write-Output "    ldc.i4   -1" }
            elseif ($b -eq 0x2C -or $b -eq 0x39) { Write-Output "    brfalse" }
            elseif ($b -eq 0x2D -or $b -eq 0x3A) { Write-Output "    brtrue" }
            elseif ($b -eq 0x2B -or $b -eq 0x38) { Write-Output "    br" }
            elseif ($b -eq 0x2A) { Write-Output "    ret" }
            $i += 1 + $sz
        }
    }
}
$fs.Dispose()
