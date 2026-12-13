@echo off
chcp 65001>nul
rem Сборка установщика MagicKeys.msi. Ставить в систему ничего не надо: набор WiX
rem подтягивается пакетом. Сеть нужна не только при первом запуске — nuget сверяет
rem подпись пакета на каждой сборке, а у владельца ключа метка времени подписи идёт
rem на сервер DigiCert. Без сети сборка встанет на них.
rem
rem   build-msi.cmd            версия из BuildInfo.cs
rem   build-msi.cmd 0.1.0      то же, но со сверкой: не та версия — сборка встаёт
rem
rem Канал записан в EXE. Для всех каналов общие UpgradeCode и порядок версий MSI.
setlocal
set HERE=%~dp0
set ROOT=%HERE%..

rem Версию берём из самой программы, а не пишем второй раз. Иначе пакет 1.2.0 мог
rem нести программу 0.1.0: обновление это переживает, потому что старая версия
rem удаляется до установки новой, — но стоит удалению споткнуться, и Windows увидит
rem одинаковые версии файла, не заменит его и отчитается об успехе.
set "VERSION="
for /f "delims=" %%V in ('powershell -NoProfile -Command "[regex]::Match((Get-Content -Raw '%ROOT%\src\BuildInfo.cs'), 'const string Version = ' + [char]34 + '([^' + [char]34 + ']+)').Groups[1].Value"') do set VERSION=%%V
if not defined VERSION (
  echo Не удалось прочитать версию из BuildInfo.cs.
  exit /b 1
)
rem The MSI version is the SemVer core, within Windows Installer numeric limits.
powershell -NoProfile -Command "if ($env:VERSION -cmatch '\A(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,4})\z') { if (([int]$Matches[1] -le 255) -and ([int]$Matches[2] -le 255) -and ([int]$Matches[3] -le 65535)) { exit 0 } }; exit 1"
if errorlevel 1 (
  echo Refused: MSI version must be X.Y.Z without leading zeros, at most 255.255.65535.
  exit /b 1
)
if not "%~1"=="" if not "%~1"=="%VERSION%" (
  echo Просят собрать %~1, а в программе версия %VERSION% — поправьте BuildInfo.cs.
  exit /b 1
)

if not exist "%ROOT%\MagicKeys.exe" (
  echo Нет MagicKeys.exe — сначала соберите программу: scripts\build.cmd
  exit /b 1
)

rem И версия собранного файла та же. Читать её из BuildInfo.cs мало: это исходник, то есть
rem версия, какой она СТАНЕТ после следующей сборки. Забыв build.cmd, можно собрать пакет
rem 0.2.0 с программой 0.1.0 внутри — и человек получит вечное «есть новый выпуск»:
rem обновление сверяет тег с версией собранного файла, а не с именем пакета.
powershell -NoProfile -Command "$v=(Get-Item -LiteralPath '%ROOT%\MagicKeys.exe').VersionInfo.FileVersion; exit [int]($v -cne $env:VERSION -and $v -cne ($env:VERSION + '.0'))"
if errorlevel 1 (
  echo Версия собранного MagicKeys.exe не сходится с %VERSION% — пересоберите: scripts\build.cmd
  exit /b 1
)

rem Read metadata without executing the application. A local EXE cannot replace
rem a reserved build, even when both were compiled at the same FileVersion.
powershell -NoProfile -NonInteractive -Command ^
  "$ErrorActionPreference = 'Stop';" ^
  "$exe = [Reflection.Assembly]::ReflectionOnlyLoadFrom((Join-Path $env:ROOT 'MagicKeys.exe'));" ^
  "$build = $exe.GetType('MagicKeys.BuildInfo', $true);" ^
  "$id = $build.GetField('DistributionId').GetRawConstantValue();" ^
  "if ($id -or $env:MAGICKEYS_BUILD_METADATA) {" ^
  "  $plan = Get-Content -Raw -LiteralPath $env:MAGICKEYS_BUILD_METADATA | ConvertFrom-Json;" ^
  "  if (!$id -or $plan.project -cne 'magickeys' -or $plan.status -cne 'reserved' -or $plan.platformCheck -cne 'msi' -or $plan.version -cne $env:VERSION -or $plan.sourceVersion -cne $env:VERSION) { exit 1 };" ^
  "  if ($plan.family -cne $build.GetField('UpgradeCode').GetRawConstantValue() -or $plan.buildIdentifier -cne $id -or [string]$plan.buildNumber -cne $build.GetField('Number').GetRawConstantValue()) { exit 1 };" ^
  "  if ($plan.source -cne $build.GetField('DistributionSource').GetRawConstantValue() -or $plan.request -cne $build.GetField('DistributionRequest').GetRawConstantValue()) { exit 1 };" ^
  "  if ($plan.channel -cne $build.GetField('DistributionChannel').GetRawConstantValue()) { exit 1 };" ^
  "  if ($env:GIT_DIR -or $env:GIT_WORK_TREE -or $env:GIT_COMMON_DIR -or $env:GIT_INDEX_FILE) { exit 1 };" ^
  "  $prefix = git --no-replace-objects -C $env:ROOT rev-parse --show-prefix; if ($LASTEXITCODE -or $prefix) { exit 1 };" ^
  "  $head = git --no-replace-objects -C $env:ROOT rev-parse --verify HEAD; if ($LASTEXITCODE -or $head -cne $plan.source) { exit 1 };" ^
  "  git --no-replace-objects -C $env:ROOT diff --quiet HEAD --; if ($LASTEXITCODE) { exit 1 }" ^
  "}"
if errorlevel 1 (
  echo Refused: rebuild MagicKeys.exe using its matching reservation before packaging.
  exit /b 1
)

rem Эти три собирать нечем — они просто лежат в репозитории. Совет «соберите
rem программу» отправил бы делать то, что не помогает.
for %%F in ("%ROOT%\MagicKeys.ico" "%ROOT%\LICENSE" "%ROOT%\MANUAL.ru.md") do (
  if not exist %%F (
    echo Нет файла %%F — он должен лежать в корне репозитория.
    exit /b 1
  )
)
if not exist "%ROOT%\layouts" (
  echo Нет папки layouts — без неё раскладки Apple работать не будут.
  exit /b 1
)

set NUGET=%HERE%obj\nuget.exe
if not exist "%HERE%obj" mkdir "%HERE%obj"
if not exist "%NUGET%" (
  echo === nuget.exe ===
  rem Качаем во временное имя и переименовываем: оборванная закачка оставляла
  rem обрезанный nuget.exe на месте, повтор его уже не перекачивал, а проверка
  rem подписи говорила «подписан не Microsoft» — то есть называла подменой то,
  rem что было недокачано, и выхода из этого не было.
  powershell -NoProfile -Command "Invoke-WebRequest https://dist.nuget.org/win-x86-commandline/latest/nuget.exe -OutFile '%NUGET%.part' -UseBasicParsing" || (del "%NUGET%.part" >nul 2>&1 & exit /b 1)
  move /y "%NUGET%.part" "%NUGET%" >nul || exit /b 1
)

rem Скачанным отсюда собирается всё, что потом подписывается настоящим ключом.
rem TLS защищает дорогу, но не отвечает за то, что лежит на другом её конце,
rem — а проверить подпись Microsoft стоит одной строки.
rem Разделяем две беды: «подписан не тем» и «цепочку не удалось построить».
rem Второе бывает без сети или при недоступном списке отзыва — и удалять из-за
rem этого курьера нельзя: скачать его тогда уже нечем, а совет «запустите заново»
rem невыполним. Удаляем только когда подписант правда чужой.
powershell -NoProfile -Command "$s = Get-AuthenticodeSignature '%NUGET%'; if ($s.SignerCertificate -eq $null) { exit 2 }; if ($s.SignerCertificate.Subject -notlike '*Microsoft*') { exit 2 }; if ($s.Status -ne 'Valid') { exit 3 }; exit 0"
if errorlevel 3 (
  echo Подпись nuget.exe проверить не удалось — цепочку сертификатов не построить.
  echo Чаще всего это отсутствие сети. Файл оставлен, повторите сборку со связью.
  exit /b 1
)
if errorlevel 1 (
  del "%NUGET%" >nul 2>&1
  echo nuget.exe подписан не Microsoft — сборка остановлена. Файл удалён,
  echo запустите сборку заново.
  exit /b 1
)

set WIX=%HERE%wix\wix\tools
if not exist "%WIX%\light.exe" (
  rem Проверяем light.exe, а не candle.exe: оборвавшаяся установка оставляла дерево,
  rem в котором первый файл уже есть, а последнего нет, — и оно больше никогда
  rem не доустанавливалось и не проверялось.
  echo === Набор WiX ===
  "%NUGET%" install WiX -Version 3.14.1 -OutputDirectory "%HERE%wix" -NonInteractive -ExcludeVersion || exit /b 1
)

rem Пакет собирает как раз WiX, а не nuget: тот его только приносит. Проверка,
rem стоявшая на курьере, ничего не говорила об инструменте.
rem Замерено: сами candle.exe, light.exe и heat.exe подписи Authenticode не имеют
rem вовсе — проверять её у них нечего. Подписан пакет целиком, подписью хранилища
rem nuget.org, и вот её проверить можно: без этого весь набор, которым собирается
rem подписываемый нашим ключом пакет, приходит на одном доверии к TLS.
"%NUGET%" verify -Signatures "%HERE%wix\wix\wix.nupkg" >nul || (
  echo Подпись набора WiX не проверилась — сборка остановлена.
  exit /b 1
)

rem Подпись пакета не ловит подмену того, что из него распаковано: пакет лежит
rem нетронутым, а файлы правит кто угодно с правами того же пользователя. Поэтому
rem у них закреплены суммы — как отпечаток у сертификата обновления. Всё дерево,
rem а не только корень: подпапки doc, sdk и x86 эта сборка не запускает, но обещание
rem «набор закреплён» должно быть шире того, что мы сегодня используем.
if not exist "%HERE%wix.sha256" (
  echo Нет файла с закреплёнными суммами WiX — сборка остановлена.
  exit /b 1
)
powershell -NoProfile -Command "$root=(Resolve-Path '%WIX%').Path; $l = @(Get-Content '%HERE%wix.sha256' | Where-Object { $_.Trim() }); if ($l.Count -lt 200) { exit 1 }; $seen=@{}; foreach ($x in $l) { $i = $x.LastIndexOf(' '); $n = $x.Substring(0, $i); $h = $x.Substring($i + 1); $f = Join-Path $root $n; if (-not (Test-Path $f)) { exit 1 }; if ((Get-FileHash $f -Algorithm SHA256).Hash -ne $h) { exit 1 }; $seen[$n]=1 }; foreach ($f in Get-ChildItem $root -File -Force -Recurse) { if (-not $seen.ContainsKey($f.FullName.Substring($root.Length + 1))) { exit 1 } }; exit 0"
if errorlevel 1 (
  echo Файлы WiX не совпали с закреплёнными суммами — сборка остановлена.
  exit /b 1
)

rem Программу подписываем в копии, а не на месте: она может быть запущена,
rem и signtool упрётся в занятый файл. Заодно сборка не правит рабочий каталог.
echo === Подпись программы ===
if not exist "%HERE%obj\stage" mkdir "%HERE%obj\stage"
copy /y "%ROOT%\MagicKeys.exe" "%HERE%obj\stage\" >nul || exit /b 1
call "%HERE%sign.cmd" "%HERE%obj\stage\MagicKeys.exe" || exit /b 1

rem Раскладок тридцать три, и перечислять их в .wxs руками значило бы забыть
rem новую при первом же добавлении. Список собирает heat.exe из самой папки.
echo === Список раскладок ===
"%WIX%\heat.exe" dir "%ROOT%\layouts" -nologo -cg LayoutFiles -dr LayoutsFolder ^
  -var var.SourceDir -ag -g1 -srd -sfrag -sreg -out "%HERE%obj\layouts.wxs" || exit /b 1
rem heat пишет пути от корня дерева, а нам нужна подпапка layouts.
powershell -NoProfile -Command "(Get-Content -Raw -Encoding UTF8 '%HERE%obj\layouts.wxs').Replace('$(var.SourceDir)\', '$(var.SourceDir)\layouts\') | Set-Content -NoNewline -Encoding UTF8 '%HERE%obj\layouts.wxs'" || exit /b 1

echo === Лицензия ===
powershell -NoProfile -ExecutionPolicy Bypass -File "%HERE%make-license-rtf.ps1" -Source "%ROOT%\LICENSE" -Target "%HERE%obj\LICENSE.rtf" || exit /b 1

echo === Сборка пакета ===
"%WIX%\candle.exe" -nologo -arch x64 ^
  -dVersion=%VERSION% -dSourceDir="%ROOT%" -dBinDir="%HERE%obj\stage" -dLicenseRtf="%HERE%obj\LICENSE.rtf" ^
  -ext WixUtilExtension -ext WixUIExtension ^
  -out "%HERE%obj\\" "%HERE%MagicKeys.wxs" "%HERE%obj\layouts.wxs" || exit /b 1

rem Отключённые проверки:
rem   ICE60 — про шрифты в файлах без версии; к раскладкам не относится;
rem   ICE38, ICE43, ICE57 — считают меню «Пуск» пользовательским и требуют ключа
rem     в HKCU. Пакет ставится на всю машину, меню там общее, и ключ в HKLM
rem     для него верный — статические проверки этого не учитывают.
"%WIX%\light.exe" -nologo ^
  -ext WixUtilExtension -ext WixUIExtension ^
  -cultures:ru-RU ^
  -sice:ICE60 -sice:ICE38 -sice:ICE43 -sice:ICE57 ^
  -out "%ROOT%\MagicKeys-%VERSION%-x64.msi" "%HERE%obj\MagicKeys.wixobj" "%HERE%obj\layouts.wixobj" || exit /b 1

echo === Подпись пакета ===
call "%HERE%sign.cmd" "%ROOT%\MagicKeys-%VERSION%-x64.msi" || exit /b 1

rem Подпись — не украшение: обновление сверяет отпечаток и неподписанный пакет
rem не поставит. Такой годится только для проверки на своей машине, и сказать
rem об этом надо здесь, а не оставлять человека с бодрым «Готово».
echo.
rem Корень у сертификата самодельный, поэтому «доверенной» подпись здесь не будет
rem никогда — и не должна: Updater сверяет отпечаток, а не цепочку. Проверяем то,
rem что важно: подпись есть и совпадает с содержимым файла.
rem Сверяем и отпечаток: sign.cmd читает sign.thumbprint первым, а тот лежит в репозитории
rem всегда, — то есть подписать другим ключом можно только убрав файл. Обновление верит
rem ровно одному отпечатку и чужой пакет отвергнет словами «подписан чужим ключом».
rem Лучше узнать это здесь, чем от человека.
rem Отпечаток берём так же, как его берёт sign.cmd: файл первым, переменная запасной.
rem Читая только файл, проверка падала у того, кто подписал переменной окружения,
rem и говорила «пакет не подписан» про правильно подписанный пакет.
powershell -NoProfile -Command "$want = $env:MAGICKEYS_SIGN_THUMBPRINT; if (Test-Path '%HERE%sign.thumbprint') { $want = (Get-Content '%HERE%sign.thumbprint').Trim() }; $s = Get-AuthenticodeSignature '%ROOT%\MagicKeys-%VERSION%-x64.msi'; exit [int]([string]::IsNullOrEmpty($want) -or ($s.SignerCertificate -eq $null) -or ($s.Status -eq 'HashMismatch') -or ($s.SignerCertificate.Thumbprint -ne $want))"
if errorlevel 1 (
  rem Отказ это или отсутствие ключа — разные вещи, и путать их нельзя. Репозиторий
  rem открытый, а сертификат один: у всех, кроме владельца ключа, пакет выйдет
  rem неподписанным, и это не поломка сборки. Поломка — когда ключ есть, а подпись
  rem не легла: вот тогда отказ.
  powershell -NoProfile -Command "$want = $env:MAGICKEYS_SIGN_THUMBPRINT; if (Test-Path '%HERE%sign.thumbprint') { $want = (Get-Content '%HERE%sign.thumbprint').Trim() }; if ([string]::IsNullOrEmpty($want)) { exit 1 }; exit [int](-not (Get-ChildItem Cert:\CurrentUser\My, Cert:\LocalMachine\My -ErrorAction SilentlyContinue | Where-Object { $_.Thumbprint -eq $want }))"
  if errorlevel 1 (
    echo Готово, без подписи: %ROOT%\MagicKeys-%VERSION%-x64.msi
    echo Сертификата выпуска на этой машине нет — так и должно быть у всех, кроме
    echo владельца ключа. Ставится такой пакет как обычно; обновиться на него
    echo программа откажется, потому что сверяет отпечаток.
  ) else (
    echo Готово, НО ПАКЕТ НЕ ПОДПИСАН: %ROOT%\MagicKeys-%VERSION%-x64.msi
    echo Сертификат на месте, а подпись не легла — выкладывать такой нельзя.
    rem И код возврата — тоже отказ: человеку сказали правду, а машина считала
    rem сборку удачной.
    exit /b 1
  )
) else (
  echo Готово: %ROOT%\MagicKeys-%VERSION%-x64.msi
)

rem Both a signed build and an explicitly unsigned CI build completed successfully.
exit /b 0
