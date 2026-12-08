!include "MUI2.nsh"

Name "Open Drive"
OutFile "..\dist\OpenDrive-Setup-1.0.0.exe"
InstallDir "$LOCALAPPDATA\Programs\OpenDrive"
RequestExecutionLevel user

!define UNINST_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\OpenDrive"

!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Section "Install"
  SetOutPath "$INSTDIR"
  File "..\dist\OpenDrive.exe"
  File /nonfatal "..\dist\libssl-3-x64.dll"
  File /nonfatal "..\dist\libcrypto-3-x64.dll"

  SetOutPath "$INSTDIR\rclone"
  File /nonfatal "..\vendor\win\rclone.exe"

  SetOutPath "$INSTDIR"
  WriteUninstaller "$INSTDIR\Uninstall.exe"

  ; Register in Windows Settings -> Apps -> Installed apps
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayName" "Open Drive"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayVersion" "1.0.0"
  WriteRegStr HKCU "${UNINST_KEY}" "Publisher" "Open Drive"
  WriteRegStr HKCU "${UNINST_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINST_KEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayIcon" "$INSTDIR\OpenDrive.exe"
  WriteRegDWORD HKCU "${UNINST_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINST_KEY}" "NoRepair" 1

  CreateDirectory "$SMPROGRAMS\Open Drive"
  CreateShortcut "$SMPROGRAMS\Open Drive\Open Drive.lnk" "$INSTDIR\OpenDrive.exe"
  CreateShortcut "$SMPROGRAMS\Open Drive\Uninstall Open Drive.lnk" "$INSTDIR\Uninstall.exe"
  CreateShortcut "$DESKTOP\Open Drive.lnk" "$INSTDIR\OpenDrive.exe"
SectionEnd

Section "Uninstall"
  DeleteRegKey HKCU "${UNINST_KEY}"
  Delete "$DESKTOP\Open Drive.lnk"
  Delete "$SMPROGRAMS\Open Drive\Open Drive.lnk"
  Delete "$SMPROGRAMS\Open Drive\Uninstall Open Drive.lnk"
  RMDir "$SMPROGRAMS\Open Drive"
  Delete "$INSTDIR\rclone\rclone.exe"
  RMDir "$INSTDIR\rclone"
  Delete "$INSTDIR\OpenDrive.exe"
  Delete "$INSTDIR\libssl-3-x64.dll"
  Delete "$INSTDIR\libcrypto-3-x64.dll"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
SectionEnd
