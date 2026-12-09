@echo off
rem Builds release Windows exe + installer + Android APK. Linux/macOS builds need their own OS (see build.sh).
cd /d "%~dp0"

set "ISCC=%LOCALAPPDATA%\Programs\Inno Setup 6\ISCC.exe"
if not exist "%ISCC%" set "ISCC=%ProgramFiles(x86)%\Inno Setup 6\ISCC.exe"
if not exist "%ISCC%" echo Inno Setup 6 is not installed. & exit /b 1

call flutter pub get || exit /b 1
rem Build number shown in the app: when it was built, yyMMddHHmm.
for /f "usebackq delims=" %%b in (`powershell -NoProfile -Command "Get-Date -Format yyMMddHHmm"`) do set "BUILD=%%b"
call flutter build windows --release --dart-define=BUILD=%BUILD% || exit /b 1
call flutter build apk --release --dart-define=BUILD=%BUILD% || exit /b 1

rem Moves the builds to the Desktop, replacing the last ones there.
for /f "usebackq delims=" %%d in (`powershell -NoProfile -Command "[Environment]::GetFolderPath('Desktop')"`) do set "OUT=%%d\repo-updater-build"
if exist "%OUT%" rmdir /s /q "%OUT%"
rem Before robocopy, which moves the files the installer packs.
"%ISCC%" /Q /O"%OUT%" windows\installer.iss || exit /b 1
rem robocopy because move can't take a folder to another drive. 8 and up are errors.
robocopy build\windows\x64\runner\Release "%OUT%\windows" /E /MOVE /NFL /NDL /NJH /NJS /NP >nul
if errorlevel 8 exit /b 1
move /y build\app\outputs\flutter-apk\app-release.apk "%OUT%\" >nul || exit /b 1

echo.
echo Windows: %OUT%\windows\
echo Installer: %OUT%\repo-updater-setup.exe
echo Android: %OUT%\app-release.apk
