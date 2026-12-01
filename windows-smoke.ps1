param([ValidateSet('old','new')] [string]$Phase)
$ErrorActionPreference='Stop'
$install=Join-Path $env:RUNNER_TEMP '客户安装\Content Studio'
$project=Join-Path $env:RUNNER_TEMP '项目原文件'
New-Item -ItemType Directory -Path $project -Force | Out-Null
$media=Join-Path $project '原片.mp4'
if($Phase -eq 'old'){[IO.File]::WriteAllText($media,'known-original-media')}
function Install-Studio($source) {
 Write-Output "Installing $source into the custom directory"
 $file=(Get-ChildItem "$source/*.exe").FullName
 $p=Start-Process $file -ArgumentList "/S /currentuser /D=$install" -PassThru
 $limit=(Get-Date).AddMinutes(23)
 while(!$p.WaitForExit(60000)){
  $p.Refresh()
  $files=if(Test-Path $install){@(Get-ChildItem -LiteralPath $install -Recurse -File -ErrorAction SilentlyContinue).Length}else{0}
  Write-Output "NSIS $source PID $($p.Id), CPU $($p.CPU), window $($p.MainWindowTitle), files in target $files, temp disk free $([math]::Round((Get-PSDrive -Name $install.Substring(0,1)).Free/1GB,1)) GB"
  if($p.MainWindowHandle -ne 0){
   Add-Type -AssemblyName UIAutomationClient
   $window=[System.Windows.Automation.AutomationElement]::FromHandle($p.MainWindowHandle)
   $children=$window.FindAll([System.Windows.Automation.TreeScope]::Descendants,[System.Windows.Automation.Condition]::TrueCondition)
   Write-Output (($children | ForEach-Object {$_.Current.Name} | Where-Object {$_} | Select-Object -First 16) -join ' | ')
   if($files -eq 0 -and $children.Count -gt 0){throw 'Silent installer is waiting for an interactive dialog; see controls above'}
  }
  if((Get-Date) -gt $limit){throw "NSIS $source timeout"}
 }
 if($p.ExitCode -ne 0){throw "NSIS $source exited $($p.ExitCode)"}
}
function Start-Studio {
 $exe=Join-Path $install '内容工作台.exe'
 if(!(Test-Path $exe)){throw 'Installer did not use the selected directory'}
 $script:ui=Start-Process $exe -PassThru
 $limit=(Get-Date).AddSeconds(120)
 while((Get-Date) -lt $limit){
  foreach($name in @('content-studio-desktop','内容工作台')){
   $root=Join-Path $env:APPDATA $name
   $log=Join-Path $root 'runtime.log'
   if(!(Test-Path $log)){continue}
   $ready=Select-String -Path $log -Pattern 'STUDIO_READY (http://127\.0\.0\.1:\d+)' | Select-Object -Last 1
   if(!$ready){continue}
   $script:url=$ready.Matches[0].Groups[1].Value
   try {$token=(Invoke-RestMethod "$url/api/bootstrap" -TimeoutSec 2).token} catch {continue}
   $script:headers=@{Authorization="Bearer $token"};$script:state=$root;Write-Output 'Installed desktop service is ready';return
  }
  Start-Sleep -Seconds 1
 }
 foreach($name in @('content-studio-desktop','内容工作台')){
  $log=Join-Path (Join-Path $env:APPDATA $name) 'runtime.log'
  if(Test-Path $log){Get-Content $log -Tail 12 | Write-Output}
 }
 throw 'Installed desktop did not start its local service'
}
function Stop-Studio {
 $p=Get-Process | Where-Object {$_.Path -eq (Join-Path $install '内容工作台.exe') -and $_.MainWindowHandle -ne 0} | Select-Object -First 1
 if(!$p -or !$p.CloseMainWindow() -or !$p.WaitForExit(45000)){throw 'Desktop failed to close gracefully'}
}
function Post($path,$body){Invoke-RestMethod "$url$path" -Method Post -Headers $headers -ContentType 'application/json; charset=utf-8' -Body ($body|ConvertTo-Json -Depth 12 -Compress)}
$checkpoint=Join-Path $env:RUNNER_TEMP 'user-baseline.json'
if($Phase -eq 'old'){
Install-Studio 'OLD'
Start-Studio
Post '/api/config' @{presetId='custom';api='openai-completions';model='fixture';apiKey='dummy-ci-only';baseUrl='https://model.example.invalid/v1'} | Out-Null
$ep=@{id='ep';accountId='a';episodeNo=1;title='升级项目';script='保留原稿';__empty=$false;assets=@(@{assetId='asset-one';path=$media})}
$existing=(Invoke-RestMethod "$url/api/workspace" -Headers $headers).workspace
Post '/api/workspace' @{revision=[int]$existing.revision;bundle=@{accounts=@(@{id='a';name='升级账号';platforms=@()});current=$ep;archive=@()}} | Out-Null
$oldState=$state
Stop-Studio
$secretHash=(Get-FileHash (Join-Path $state 'model-config.json')).Hash
@{state=$oldState;hash=$secretHash} | ConvertTo-Json | Set-Content $checkpoint
return
}
$before=Get-Content -Raw $checkpoint | ConvertFrom-Json
$oldState=$before.state;$secretHash=$before.hash
Install-Studio 'NEW'
Start-Studio
if($state -ne $oldState){throw 'User data directory changed'}
if((Get-FileHash (Join-Path $state 'model-config.json')).Hash -ne $secretHash){throw 'API config changed'}
$w=(Invoke-RestMethod "$url/api/workspace" -Headers $headers).workspace.bundle
if($w.accounts[0].name -ne '升级账号' -or $w.current.script -ne '保留原稿' -or $w.current.assets[0].assetId -ne 'asset-one' -or [IO.File]::ReadAllText($media) -ne 'known-original-media'){throw 'User data not preserved'}
$marker=Get-Content -Raw (Join-Path $state 'desktop-version.json')|ConvertFrom-Json
if(!(Test-Path (Join-Path $marker.backup 'upgrade-manifest.json')) -or $marker.previous -eq $marker.version){throw 'Upgrade snapshot missing'}
Stop-Studio
Write-Output "Verified Windows native upgrade $($marker.previous) to $($marker.version) under a custom install path, API config, accounts, episode references, media and backup."
