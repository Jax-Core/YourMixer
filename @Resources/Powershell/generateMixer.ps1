function Get-DedupedAudioSessions {
    $coreAudioPath = "$($RmAPI.VariableStr('ROOTCONFIGPATH'))@Resources\Powershell\CoreAudioSessions.ps1"
    if (Test-Path -LiteralPath $coreAudioPath) {
        . $coreAudioPath
    }

    $excludeRaw = $RmAPI.VariableStr('ExcludeApp')
    $excludeList = @()
    if ($excludeRaw) {
        $excludeList = $excludeRaw -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ }
    }

    # Enumerate audio sessions across ALL active render endpoints (e.g. FxSound Speakers + Headphones),
    # matching Windows 11 Volume Mixer behavior.
    $allSessions = Get-AllAudioSessions -ExcludeApps $excludeList -IgnoreSystemSound

    # Deduplicate by AppName, preferring an active (State == 1) session if present on multiple endpoints.
    $deduped = @()
    foreach ($grp in ($allSessions | Group-Object -Property AppName)) {
        $best = $grp.Group | Sort-Object -Property @{Expression = { $_.State -eq 1 }; Descending = $true} | Select-Object -First 1
        $deduped += $best
    }
    return $deduped
}

function generateMixer {

    $SaveLocation = "$($RmAPI.VariableStr('ROOTCONFIGPATH'))Main\Elements\ControlScreen\Main.ini"
    $scale = $RmAPI.VariableStr('scale')
    $pageW = $RmAPI.VariableStr('W')
    $collapsetype = $RmAPI.VariableStr('CollapseIcons')

    $deduped = @(Get-DedupedAudioSessions)

    $rows = $deduped.Count
    $AppArray = @()
    $SkipIndex = @()
    for (($i = 1); $i -le $rows; $i++) {
        $AppName = $deduped[$i - 1].AppName
        $AppArray += $AppName
    }

    if ($collapsetype -contains 'Combine') {
        $AppHash = $AppArray | Group-Object -AsHashTable -AsString
    }

#     if (($rows -gt 0) -and ($RmAPI.Variable('Stroke') -eq 1)) {
#         $fileContent += @"

# [Divider]
# Meter=Shape
# MeterStyle=Divider:S

# "@
#     $additionalSize = 40
#     }

    # $pageH = ((80+(40+($RmAPI.Variable('line_pad')))*($rows+1-$SkipIndex.Count)+20+$additionalSize) * $scale)
    $pad = $RmAPI.Variable('line_pad')
    # $pageH = ((80 + (40 + $pad) * ($rows - $SkipIndex.Count) + 40 + $additionalSize) * $scale)

    $fileContent = ""
    $volStep = [math]::Round(([double]$RmAPI.Variable('VolumeChangeLevel') / 100.0), 4)
    if ($volStep -le 0) { $volStep = 0.02 }

    for (($i = 1); ($i -le $rows); $i++) {
        $sess = $deduped[$i - 1]
        $appName = $sess.AppName
        $volVal = [math]::Round([double]$sess.Volume, 4)
        $numVal = if ($sess.Muted) { -1 } else { $volVal }
        $safeApp = $appName.Replace("'", "''")

        $muteAction = "[!CommandMeasure generateMixer `"ToggleAppMute '$safeApp'`" `"YourMixer\Main`"]"
        $volUpAction = "[!CommandMeasure generateMixer `"StepAppVolume '$safeApp' $volStep`" `"YourMixer\Main`"]"
        $volDownAction = "[!CommandMeasure generateMixer `"StepAppVolume '$safeApp' -$volStep`" `"YourMixer\Main`"]"

        $fileContent += @"

[AppVol$i]
Measure=Calc
Formula=$numVal
Group=UpdateWhenChange

[AppVolName$i]
Measure=String
String=$appName
Substitute=#ReplaceApp#
Group=UpdateWhenChange

[AppRawName$i]
Measure=String
String=$appName

[AppVolPeak$i]
Measure=Calc
Formula=0
UpdateDivider=1
Disabled=(#VolumePeaks#-1)

[AppVolPer$i]
Measure=Calc
Formula=Round(AppVol$i * 100)
Group=UpdateWhenChange
Substitute="-100":"Muted"

[ppVol$i]
Meter=Shape
MeterStyle=Item.Background.Shape:S
LeftMouseDownAction=$muteAction

[pVol$i]
Meter=Image
MeterStyle=Item.Image:S
ImageName=#@#Images\AppIcons\$appName.exe.png
ImageAlpha=([AppVol${i}:] = -1 ? 180 : 255)
LeftMouseDownAction=$muteAction

[Vol$i]
Meter=String
MeterStyle=String:S | Item.Name.String:S
MeasureName=AppVolName$i
FontColor=#FontColor#,([AppVol${i}:] = -1 ? 180 : 255)
LeftMouseDownAction=$muteAction

[$i]
Meter=Shape
MeterStyle=Item.Shape:S
MouseScrollUpAction=$volUpAction
MouseScrollDownAction=$volDownAction

[VolPer$i]
Meter=String
MeterStyle=String:S | Item.Vol.String:S

"@
    }

    $fileContent | Out-File -FilePath $($RmAPI.VariableStr('ROOTCONFIGPATH') + 'Main\\Elements\\ControlScreen\\Cache\\MixerContent.inc') -Encoding unicode

    $RmAPI.Bang("[!Activateconfig `"YourMixer\Main\Elements\ControlScreen`"]")
}

function SyncControlScreen {
    $deduped = @(Get-DedupedAudioSessions)
    $bang = ""
    for (($i = 1); ($i -le $deduped.Count); $i++) {
        $sess = $deduped[$i - 1]
        $volVal = [math]::Round([double]$sess.Volume, 4)
        $numVal = if ($sess.Muted) { -1 } else { $volVal }
        $bang += "[!SetOption AppVol$i Formula $numVal `"YourMixer\Main\Elements\ControlScreen`"]"
    }
    $bang += "[!UpdateMeasureGroup UpdateWhenChange `"YourMixer\Main\Elements\ControlScreen`"][!UpdateMeter * `"YourMixer\Main\Elements\ControlScreen`"][!Redraw `"YourMixer\Main\Elements\ControlScreen`"]"
    $RmAPI.Bang($bang)
}

function SetAppVolume([string]$appName, [float]$level) {
    $coreAudioPath = "$($RmAPI.VariableStr('ROOTCONFIGPATH'))@Resources\Powershell\CoreAudioSessions.ps1"
    if (Test-Path -LiteralPath $coreAudioPath) { . $coreAudioPath }
    Set-AppVolumeLevel -AppName $appName -Level $level
}

function StepAppVolume([string]$appName, [float]$delta) {
    $coreAudioPath = "$($RmAPI.VariableStr('ROOTCONFIGPATH'))@Resources\Powershell\CoreAudioSessions.ps1"
    if (Test-Path -LiteralPath $coreAudioPath) { . $coreAudioPath }
    Step-AppVolumeLevel -AppName $appName -Delta $delta
    SyncControlScreen
}

function ToggleAppMute([string]$appName) {
    $coreAudioPath = "$($RmAPI.VariableStr('ROOTCONFIGPATH'))@Resources\Powershell\CoreAudioSessions.ps1"
    if (Test-Path -LiteralPath $coreAudioPath) { . $coreAudioPath }
    Toggle-AppMuteState -AppName $appName
    SyncControlScreen
}
