# Analise de dependencias dos mapas Sapo 1 a 15.
# Somente gera relatorios. NENHUM arquivo do mapa e apagado ou alterado.
$ErrorActionPreference = "Stop"

$root = (Get-Location).Path
$ytypXmlDir = Join-Path $root "relatorio_analise_ytyp_xml"
$outDir = Join-Path $root "relatorio_analise"

if (!(Test-Path $ytypXmlDir)) { throw "Pasta nao encontrada: $ytypXmlDir" }
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

function Get-JoaatHash([string]$text) {
    $h = [long]0
    $mask = [long]4294967295
    foreach ($ch in $text.ToLowerInvariant().ToCharArray()) {
        $h = ($h + [long][int][char]$ch) -band $mask
        $h = ($h + (($h -shl 10) -band $mask)) -band $mask
        $h = ($h -bxor ($h -shr 6)) -band $mask
    }
    $h = ($h + (($h -shl 3) -band $mask)) -band $mask
    $h = ($h -bxor ($h -shr 11)) -band $mask
    $h = ($h + (($h -shl 15) -band $mask)) -band $mask
    return ("hash_{0:X8}" -f $h)
}

function Get-ChildText($node, [string]$tag) {
    $child = $node.SelectSingleNode("./*[local-name()='$tag']")
    if ($null -eq $child) { return "" }
    return $child.InnerText.Trim()
}

# Confirma que o algoritmo de hash corresponde ao formato usado no mapa.
$testHash = Get-JoaatHash "fav_brkk_caixa"
if ($testHash -ne "hash_B3817547") {
    throw "Validacao JOAAT falhou: esperado hash_B3817547, obtido $testHash. Nenhuma analise foi continuada."
}

# 1) Coleta os archetypes colocados nos 15 YMAPs Sapo.
$usedArchetypes = @{}
$mapSummary = New-Object System.Collections.Generic.List[object]

for ($i = 1; $i -le 15; $i++) {
    $mapPath = Join-Path $root ("sapo{0}.ymap.xml" -f $i)
    if (!(Test-Path $mapPath)) { throw "XML do mapa ausente: $mapPath" }

    [xml]$mapDoc = Get-Content -LiteralPath $mapPath -Raw -Encoding UTF8
    $nodes = $mapDoc.SelectNodes("//*[local-name()='archetypeName']")
    $unique = @{}
    foreach ($node in $nodes) {
        $value = $node.InnerText.Trim().ToLowerInvariant()
        if ($value) {
            $usedArchetypes[$value] = $true
            $unique[$value] = $true
        }
    }
    $mapSummary.Add([pscustomobject]@{
        Map = "sapo$i"
        Placements = $nodes.Count
        UniqueArchetypes = $unique.Count
    })
}

# saoi15 e parte do conjunto Sapo, portanto tambem entra na analise.
$saoiPath = Join-Path $root "saoi15.ymap.xml"
if (!(Test-Path $saoiPath)) { throw "XML complementar do conjunto Sapo ausente: $saoiPath" }
[xml]$saoiDoc = Get-Content -LiteralPath $saoiPath -Raw -Encoding UTF8
$saoiNodes = $saoiDoc.SelectNodes("//*[local-name()='archetypeName']")
$saoiUnique = @{}
foreach ($node in $saoiNodes) {
    $value = $node.InnerText.Trim().ToLowerInvariant()
    if ($value) {
        $usedArchetypes[$value] = $true
        $saoiUnique[$value] = $true
    }
}
$mapSummary.Add([pscustomobject]@{
    Map = "saoi15 (Sapo)"
    Placements = $saoiNodes.Count
    UniqueArchetypes = $saoiUnique.Count
})

$usedArchetypes.Keys | Sort-Object | Set-Content -Encoding UTF8 (Join-Path $outDir "sapo_archetypes.txt")

# 2) Le todos os YTYPs exportados e identifica definicoes usadas pelos mapas.
$ytypRecords = New-Object System.Collections.Generic.List[object]
$ytypXmlFiles = Get-ChildItem -LiteralPath $ytypXmlDir -Filter "*.xml" -File | Sort-Object Name
foreach ($file in $ytypXmlFiles) {
    [xml]$doc = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8
    $defs = New-Object System.Collections.Generic.List[object]
    $directHits = New-Object System.Collections.Generic.List[string]

    foreach ($arch in $doc.SelectNodes("//*[local-name()='archetypes']/*[local-name()='Item']")) {
        $def = [pscustomobject]@{
            Name = (Get-ChildText $arch "name").ToLowerInvariant()
            AssetName = Get-ChildText $arch "assetName"
            TextureDictionary = Get-ChildText $arch "textureDictionary"
            PhysicsDictionary = Get-ChildText $arch "physicsDictionary"
            ClipDictionary = Get-ChildText $arch "clipDictionary"
            DrawableDictionary = Get-ChildText $arch "drawableDictionary"
        }
        if ($def.Name) {
            $defs.Add($def)
            if ($usedArchetypes.ContainsKey($def.Name)) { $directHits.Add($def.Name) }
        }
    }

    $rootNameNode = $doc.SelectSingleNode("/*/*[local-name()='name']")
    $rootName = ""
    if ($rootNameNode) { $rootName = $rootNameNode.InnerText.Trim().ToLowerInvariant() }

    $deps = New-Object System.Collections.Generic.List[string]
    foreach ($depNode in $doc.SelectNodes("//*[local-name()='dependencies']//*[not(*)]")) {
        $dep = $depNode.InnerText.Trim().ToLowerInvariant()
        if ($dep) { $deps.Add($dep) }
    }

    $ytypRecords.Add([pscustomobject]@{
        File = $file
        RuntimeName = $file.BaseName
        RootName = $rootName
        Definitions = $defs
        DirectHits = $directHits
        Dependencies = $deps
    })
}

# Indices de YTYP por archetype e nome de raiz, para resolver dependencias internas.
$recordsByName = @{}
$recordsByRoot = @{}
foreach ($record in $ytypRecords) {
    if ($record.RootName) {
        if (!$recordsByRoot.ContainsKey($record.RootName)) { $recordsByRoot[$record.RootName] = New-Object System.Collections.ArrayList }
        [void]$recordsByRoot[$record.RootName].Add($record)
    }
    foreach ($def in $record.Definitions) {
        if (!$recordsByName.ContainsKey($def.Name)) { $recordsByName[$def.Name] = New-Object System.Collections.ArrayList }
        [void]$recordsByName[$def.Name].Add($record)
    }
}

# Fecho transitivo simples das dependencias declaradas nos YTYPs.
# neededArchetypes começa com os archetypes dos mapas e recebe apenas os
# archetypes explicitamente citados nas dependencias dos YTYPs.
$neededArchetypes = @{}
foreach ($archetype in $usedArchetypes.Keys) { $neededArchetypes[$archetype] = $true }

$keepYtyp = @{}
$queue = New-Object System.Collections.Queue
foreach ($record in $ytypRecords) {
    if ($record.DirectHits.Count -gt 0) {
        $key = $record.File.FullName.ToLowerInvariant()
        if (!$keepYtyp.ContainsKey($key)) {
            $keepYtyp[$key] = $record
            $queue.Enqueue($record)
        }
    }
}
while ($queue.Count -gt 0) {
    $record = $queue.Dequeue()
    foreach ($dep in $record.Dependencies) {
        $related = @()
        if ($recordsByRoot.ContainsKey($dep)) { $related += @($recordsByRoot[$dep]) }
        if ($recordsByName.ContainsKey($dep)) {
            $neededArchetypes[$dep] = $true
            $related += @($recordsByName[$dep])
        }
        foreach ($candidate in $related) {
            $key = $candidate.File.FullName.ToLowerInvariant()
            if (!$keepYtyp.ContainsKey($key)) {
                $keepYtyp[$key] = $candidate
                $queue.Enqueue($candidate)
            }
        }
    }
}

$keepYtypNames = @{}
$usedYtypRows = New-Object System.Collections.Generic.List[object]
foreach ($record in $keepYtyp.Values) {
    $keepYtypNames[$record.RuntimeName.ToLowerInvariant()] = $true
    $usedYtypRows.Add([pscustomobject]@{
        YtypXml = $record.File.Name
        RuntimeYtyp = $record.RuntimeName
        ArchetypesMatched = ($record.DirectHits -join ";")
        DefinitionsInsideFile = $record.Definitions.Count
        DefinitionsRequired = @($record.Definitions | Where-Object { $neededArchetypes.ContainsKey($_.Name) }).Count
        Dependencies = ($record.Dependencies -join ";")
    })
}
$usedYtypRows | Sort-Object RuntimeYtyp | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $outDir "sapo_ytyp_usados.csv")

$matchedYmapArchetypes = @{}
foreach ($record in $ytypRecords) {
    foreach ($hit in $record.DirectHits) { $matchedYmapArchetypes[$hit] = $true }
}
$missingYmapArchetypes = @($usedArchetypes.Keys | Where-Object { !$matchedYmapArchetypes.ContainsKey($_) } | Sort-Object)
$missingYmapArchetypes | Set-Content -Encoding UTF8 (Join-Path $outDir "sapo_archetypes_sem_ytyp.txt")

# 3) Indexa os assets reais por nome e por hash JOAAT do nome do arquivo.
$extensions = @(".ydr", ".ydd", ".yft", ".ytd", ".ybn", ".ycd")
$assetIndex = @{}
foreach ($ext in $extensions) { $assetIndex[$ext] = @{} }

$assetFiles = Get-ChildItem -Path (Join-Path $root "MixCommunity_Favela1"),(Join-Path $root "MixCommunity_Favela2") -Recurse -File |
    Where-Object { $extensions -contains $_.Extension.ToLowerInvariant() }

foreach ($file in $assetFiles) {
    $ext = $file.Extension.ToLowerInvariant()
    $stem = $file.BaseName.ToLowerInvariant()
    $hash = (Get-JoaatHash $stem).ToLowerInvariant()
    foreach ($key in (@($stem, $hash) | Select-Object -Unique)) {
        if (!$assetIndex[$ext].ContainsKey($key)) {
            $assetIndex[$ext][$key] = New-Object System.Collections.ArrayList
        }
        [void]$assetIndex[$ext][$key].Add($file.FullName)
    }
}

$keepAssets = @{}
$assetReasons = @{}
function Add-AssetReference([string]$value, [string[]]$exts, [string]$reason) {
    if ([string]::IsNullOrWhiteSpace($value)) { return }
    $norm = $value.Trim().ToLowerInvariant()
    $keys = New-Object System.Collections.Generic.List[string]
    [void]$keys.Add($norm)
    if ($norm -notmatch '^hash_[0-9a-f]{8}$') {
        [void]$keys.Add((Get-JoaatHash $norm).ToLowerInvariant())
    }
    foreach ($ext in $exts) {
        foreach ($key in $keys) {
            if ($assetIndex[$ext].ContainsKey($key)) {
                foreach ($path in $assetIndex[$ext][$key]) {
                    $full = [string]$path
                    $script:keepAssets[$full.ToLowerInvariant()] = $full
                    if (!$script:assetReasons.ContainsKey($full.ToLowerInvariant())) {
                        $script:assetReasons[$full.ToLowerInvariant()] = New-Object System.Collections.ArrayList
                    }
                    [void]$script:assetReasons[$full.ToLowerInvariant()].Add("$reason => $value")
                }
            }
        }
    }
}

# Primeiro, preserva os YDRs com hash que aparece diretamente no YMAP.
foreach ($archetype in $usedArchetypes.Keys) {
    Add-AssetReference $archetype @(".ydr", ".ydd", ".yft") "YMAP archetype"
}

# Depois, preserva somente as dependencias das definicoes realmente necessarias:
# archetypes colocados nos mapas + archetypes citados explicitamente por dependencias.
# NAO marca todos os modelos de um YTYP apenas porque uma definicao daquele arquivo foi usada.
foreach ($record in $keepYtyp.Values) {
    foreach ($def in $record.Definitions) {
        if (!$neededArchetypes.ContainsKey($def.Name)) { continue }
        Add-AssetReference $def.AssetName @(".ydr", ".ydd", ".yft") ("YTYP " + $record.RuntimeName + " assetName [" + $def.Name + "]")
        Add-AssetReference $def.TextureDictionary @(".ytd") ("YTYP " + $record.RuntimeName + " textureDictionary [" + $def.Name + "]")
        Add-AssetReference $def.PhysicsDictionary @(".ybn") ("YTYP " + $record.RuntimeName + " physicsDictionary [" + $def.Name + "]")
        Add-AssetReference $def.ClipDictionary @(".ycd") ("YTYP " + $record.RuntimeName + " clipDictionary [" + $def.Name + "]")
        Add-AssetReference $def.DrawableDictionary @(".ydr", ".ydd", ".yft") ("YTYP " + $record.RuntimeName + " drawableDictionary [" + $def.Name + "]")
    }
}

# Exporta lista de assets usados e candidatos a revisao.
$usedAssetRows = New-Object System.Collections.Generic.List[object]
foreach ($path in $keepAssets.Values) {
    $item = Get-Item -LiteralPath $path
    $usedAssetRows.Add([pscustomobject]@{
        Path = $item.FullName.Substring($root.Length + 1).Replace("\","/")
        Extension = $item.Extension.ToLowerInvariant()
        Bytes = $item.Length
        Reason = ($assetReasons[$path.ToLowerInvariant()] -join " | ")
    })
}
$usedAssetRows | Sort-Object Path | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $outDir "sapo_assets_usados.csv")

$allYtypFiles = Get-ChildItem -Path (Join-Path $root "MixCommunity_Favela1/stream/favelas") -File -Filter "*.ytyp"
$ytypCandidates = @($allYtypFiles | Where-Object { !$keepYtypNames.ContainsKey($_.Name.ToLowerInvariant()) })
$ytypCandidates | ForEach-Object { $_.FullName.Substring($root.Length + 1).Replace("\","/") } |
    Sort-Object | Set-Content -Encoding UTF8 (Join-Path $outDir "sapo_ytyp_candidatos_revisar.txt")

$assetCandidates = @($assetFiles | Where-Object { !$keepAssets.ContainsKey($_.FullName.ToLowerInvariant()) })
$assetCandidateRows = New-Object System.Collections.Generic.List[object]
foreach ($item in $assetCandidates) {
    $assetCandidateRows.Add([pscustomobject]@{
        Path = $item.FullName.Substring($root.Length + 1).Replace("\","/")
        Extension = $item.Extension.ToLowerInvariant()
        Bytes = $item.Length
    })
}
$assetCandidateRows | Sort-Object Path | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $outDir "sapo_assets_candidatos_revisar.csv")

# 4) Relatorio de bytes: total, preservado e candidato por extensao.
$summary = New-Object System.Collections.Generic.List[object]
foreach ($ext in $extensions) {
    $all = @($assetFiles | Where-Object { $_.Extension.ToLowerInvariant() -eq $ext })
    $kept = @($usedAssetRows | Where-Object { $_.Extension -eq $ext })
    $candidate = @($assetCandidateRows | Where-Object { $_.Extension -eq $ext })
    $allBytes = ($all | Measure-Object -Property Length -Sum).Sum
    $keptBytes = ($kept | Measure-Object -Property Bytes -Sum).Sum
    $candidateBytes = ($candidate | Measure-Object -Property Bytes -Sum).Sum
    if ($null -eq $allBytes) { $allBytes = 0 }
    if ($null -eq $keptBytes) { $keptBytes = 0 }
    if ($null -eq $candidateBytes) { $candidateBytes = 0 }
    $summary.Add([pscustomobject]@{
        Extension = $ext
        Files = $all.Count
        Kept = $kept.Count
        ReviewCandidates = $candidate.Count
        TotalMB = [math]::Round($allBytes / 1000000, 2)
        KeptMB = [math]::Round($keptBytes / 1000000, 2)
        CandidateMB = [math]::Round($candidateBytes / 1000000, 2)
    })
}
$summary | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $outDir "sapo_resumo_por_extensao.csv")

$allSapoPlacements = ($mapSummary | Measure-Object -Property Placements -Sum).Sum
$allArchetypes = $usedArchetypes.Count
$ytypDirect = @($ytypRecords | Where-Object { $_.DirectHits.Count -gt 0 }).Count
$allAssetBytes = ($assetFiles | Measure-Object -Property Length -Sum).Sum
$keepAssetBytes = ($usedAssetRows | Measure-Object -Property Bytes -Sum).Sum
$candidateAssetBytes = ($assetCandidateRows | Measure-Object -Property Bytes -Sum).Sum

$lines = New-Object System.Collections.Generic.List[string]
$lines.Add("ANALISE DOS MAPAS SAPO 1 A 15")
$lines.Add("Validacao JOAAT: OK ($testHash)")
$lines.Add("Mapas XML analisados: $($mapSummary.Count)")
$lines.Add("Placements Sapo: $allSapoPlacements")
$lines.Add("Archetypes unicos nos mapas: $allArchetypes")
$lines.Add("Archetypes sem definicao encontrada nos YTYPs exportados: $($missingYmapArchetypes.Count)")
$lines.Add("YTYPs XML exportados analisados: $($ytypXmlFiles.Count)")
$lines.Add("YTYPs com archetype usado diretamente: $ytypDirect")
$lines.Add("YTYPs preservados (diretos + dependencias declaradas): $($keepYtyp.Count)")
$lines.Add("Definicoes YTYP necessarias contabilizadas: $(($keepYtyp.Values | ForEach-Object { @($_.Definitions | Where-Object { $neededArchetypes.ContainsKey($_.Name) }).Count } | Measure-Object -Sum).Sum)")
$lines.Add("YTYPs candidatos a revisao: $($ytypCandidates.Count)")
$lines.Add("Assets analisados: $($assetFiles.Count)")
$lines.Add("Assets identificados como usados: $($usedAssetRows.Count)")
$lines.Add("Assets candidatos a revisao: $($assetCandidates.Count)")
$lines.Add("Total assets MB: $([math]::Round($allAssetBytes/1000000,2))")
$lines.Add("Assets preservados MB: $([math]::Round($keepAssetBytes/1000000,2))")
$lines.Add("Assets candidatos MB: $([math]::Round($candidateAssetBytes/1000000,2))")
$lines.Add("")
$lines.Add("Resumo por extensao:")
foreach ($row in $summary) {
    $lines.Add(("{0}: total {1} arquivos / {2} MB; manter {3} / {4} MB; revisar {5} / {6} MB" -f $row.Extension,$row.Files,$row.TotalMB,$row.Kept,$row.KeptMB,$row.ReviewCandidates,$row.CandidateMB))
}
$lines.Add("")
$lines.Add("Mapas:")
foreach ($row in $mapSummary) {
    $lines.Add(("{0}: {1} placements; {2} archetypes unicos" -f $row.Map,$row.Placements,$row.UniqueArchetypes))
}
$lines.Add("")
$lines.Add("IMPORTANTE: candidatos NAO foram apagados. Revise todas as listas antes de qualquer remocao.")
$lines | Set-Content -Encoding UTF8 (Join-Path $outDir "sapo_relatorio.txt")

Write-Host ""
Write-Host "ANALISE CONCLUIDA" -ForegroundColor Green
Write-Host "YMAP archetypes unicos: $allArchetypes"
Write-Host "YTYPs com correspondencia: $ytypDirect"
Write-Host "YTYPs preservados: $($keepYtyp.Count)"
Write-Host "Definicoes YTYP necessarias: $(($keepYtyp.Values | ForEach-Object { @($_.Definitions | Where-Object { $neededArchetypes.ContainsKey($_.Name) }).Count } | Measure-Object -Sum).Sum)"
Write-Host "Archetypes sem YTYP correspondente: $($missingYmapArchetypes.Count)"
Write-Host "Assets a manter: $($usedAssetRows.Count)"
Write-Host ("Assets candidatos a revisao: {0} ({1} MB)" -f $assetCandidates.Count,[math]::Round($candidateAssetBytes/1000000,2))
Write-Host "Relatorio: relatorio_analise/sapo_relatorio.txt"
Write-Host "Nenhum arquivo do mapa foi apagado."
