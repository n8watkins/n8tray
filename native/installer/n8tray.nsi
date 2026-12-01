; N8 Tray's installer for the native shell (NSIS 3, per-user, no administrator rights).
;
; It reproduces what Tauri's NSIS template installed for N8 Tray 0.6.x, so a 0.6.x install takes the
; native build as an ordinary update and keeps working afterwards (docs/NATIVE-SWITCH.md, "The update
; bridge"): the same folder, the same Installed-apps key, the same Start menu shortcut with the same
; AppUserModelID, the same exe name, and the flags Tauri's updater passes:
;
;   /P        passive: progress only, no questions
;   /S        silent: no window at all (NSIS's own flag)
;   /UPDATE   an update: never uninstall first, keep the shortcuts as they are
;   /R        start the app again when done (only with /P or /S)
;   /ARGS x   the arguments for that start: everything after it on the command line
;   /NS       do not create the Start menu or desktop shortcut
;   /D=dir    NSIS's own: the install folder (must be the last argument)
;
; native/installer/build-installer.ps1 passes the defines below with /D. Every name comes from this
; block, so a test build can use another name and never touch a real install:
;   PRODUCT_NAME  shown name, install folder, shortcut and Installed-apps key ("N8 Tray")
;   MANUFACTURER  Publisher, and the name of the registry key above the product's ("n8builds.dev")
;   BUNDLE_ID     the AppUserModelID of the shortcut ("com.n8watkins.n8tray")
;   MAIN_BINARY   the exe's name without ".exe" ("n8tray")
;   VERSION       x.y.z
;   VERSION_4     x.y.z.0, for the installer's own file version
;   EXE_SRC       the built exe (n8tray-native.exe); it is installed as MAIN_BINARY.exe
;   ICON_FILE     the icon of the installer and of the uninstaller
;   OUT_FILE      path of the installer to write
;
; The Restart Manager call and the shortcut macros follow Tauri's NSIS template (Apache-2.0 or MIT).
;
; Never touched, by the installer and the uninstaller alike: %LOCALAPPDATA%\N8Tray (the host's own
; folder: settings, history, hosted apps) and every process except the n8tray.exe of this folder.

!ifndef PRODUCT_NAME
  !define PRODUCT_NAME "N8 Tray"
!endif
!ifndef MANUFACTURER
  !define MANUFACTURER "n8builds.dev"
!endif
!ifndef BUNDLE_ID
  !define BUNDLE_ID "com.n8watkins.n8tray"
!endif
!ifndef MAIN_BINARY
  !define MAIN_BINARY "n8tray"
!endif
!ifndef VERSION
  !define VERSION "0.0.0"
!endif
!ifndef VERSION_4
  !define VERSION_4 "0.0.0.0"
!endif
!ifndef OUT_FILE
  !define OUT_FILE "${PRODUCT_NAME}-${VERSION}-setup.exe"
!endif
!ifndef EXE_SRC
  !error "pass /DEXE_SRC=<path to the built exe>"
!endif
!ifndef ICON_FILE
  !error "pass /DICON_FILE=<path to the icon>"
!endif

!define UNINSTKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}"
!define MANUKEY "Software\${MANUFACTURER}"
!define MANUPRODUCTKEY "${MANUKEY}\${PRODUCT_NAME}"
!define RUNKEY "Software\Microsoft\Windows\CurrentVersion\Run"
; The installed size in kB. As in Tauri's template, the sum written is the uninstaller's size plus
; this, the exe's size (build-installer.ps1 passes /DESTIMATEDSIZE).
!ifndef ESTIMATEDSIZE
  !define ESTIMATEDSIZE "0"
!endif

Unicode true
ManifestDPIAware true
ManifestDPIAwareness PerMonitorV2
SetCompressor /SOLID lzma
RequestExecutionLevel user
Name "${PRODUCT_NAME}"
BrandingText "Copyright (c) 2026 ${MANUFACTURER}"
OutFile "${OUT_FILE}"
; Only a placeholder (as in Tauri's template): .onInit sets the real default, so a /D=dir
; argument is told apart from "none given".
!define PLACEHOLDER_INSTALL_DIR "placeholder\${PRODUCT_NAME}"
InstallDir "${PLACEHOLDER_INSTALL_DIR}"

VIProductVersion "${VERSION_4}"
VIAddVersionKey "ProductName" "${PRODUCT_NAME}"
VIAddVersionKey "FileDescription" "${PRODUCT_NAME}"
VIAddVersionKey "LegalCopyright" "Copyright (c) 2026 ${MANUFACTURER}"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "ProductVersion" "${VERSION}"

!include MUI2.nsh
!include FileFunc.nsh
!include LogicLib.nsh
!include x64.nsh
!include "Win\COM.nsh"
!include "Win\Propkey.nsh"
!include "Win\RestartManager.nsh"

Var PassiveMode
Var UpdateMode
Var NoShortcutMode

!define MUI_ICON "${ICON_FILE}"
!define MUI_UNICON "${ICON_FILE}"
!define MUI_ABORTWARNING

; Installer pages: the welcome, folder and finish pages are skipped in passive mode.
!define MUI_PAGE_CUSTOMFUNCTION_PRE SkipIfPassive
!insertmacro MUI_PAGE_WELCOME
!define MUI_PAGE_CUSTOMFUNCTION_PRE SkipIfPassive
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_NOAUTOCLOSE
!define MUI_FINISHPAGE_SHOWREADME
!define MUI_FINISHPAGE_SHOWREADME_TEXT "Create a desktop shortcut"
!define MUI_FINISHPAGE_SHOWREADME_FUNCTION CreateOrUpdateDesktopShortcut
!define MUI_FINISHPAGE_RUN
!define MUI_FINISHPAGE_RUN_FUNCTION RunMainBinary
!define MUI_PAGE_CUSTOMFUNCTION_PRE SkipIfPassive
!insertmacro MUI_PAGE_FINISH

!define MUI_PAGE_CUSTOMFUNCTION_PRE un.SkipIfPassive
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

; ---- shortcut helpers -----------------------------------------------------------------------

; Sets the AppUserModelID on a shortcut (Windows keys notifications and the taskbar by it).
!macro SetLnkAppUserModelId shortcut
  !insertmacro ComHlpr_CreateInProcInstance ${CLSID_ShellLink} ${IID_IShellLink} r0 ""
  ${If} $0 P<> 0
    ${IUnknown::QueryInterface} $0 '("${IID_IPersistFile}",.r1)'
    ${If} $1 P<> 0
      ${IPersistFile::Load} $1 '("${shortcut}", ${STGM_READWRITE})'
      ${IUnknown::QueryInterface} $0 '("${IID_IPropertyStore}",.r2)'
      ${If} $2 P<> 0
        System::Call 'Oleaut32::SysAllocString(w "${BUNDLE_ID}") i.r3'
        System::Call '*${SYSSTRUCT_PROPERTYKEY}(${PKEY_AppUserModel_ID})p.r4'
        System::Call '*${SYSSTRUCT_PROPVARIANT}(${VT_BSTR},,&i4 $3)p.r5'
        ${IPropertyStore::SetValue} $2 '($4,$5)'

        System::Call 'Oleaut32::SysFreeString($3)'
        System::Free $4
        System::Free $5
        ${IPropertyStore::Commit} $2 ""
        ${IUnknown::Release} $2 ""
        ${IPersistFile::Save} $1 '("${shortcut}",1)'
      ${EndIf}
      ${IUnknown::Release} $1 ""
    ${EndIf}
    ${IUnknown::Release} $0 ""
  ${EndIf}
!macroend

; Deletes jump list entries and recent destinations of the AppUserModelID (from Tauri's template).
!macro DeleteAppUserModelId
  !insertmacro ComHlpr_CreateInProcInstance ${CLSID_DestinationList} ${IID_ICustomDestinationList} r1 ""
  ${If} $1 P<> 0
    ${ICustomDestinationList::DeleteList} $1 '("${BUNDLE_ID}")'
    ${IUnknown::Release} $1 ""
  ${EndIf}
  !insertmacro ComHlpr_CreateInProcInstance ${CLSID_ApplicationDestinations} ${IID_IApplicationDestinations} r1 ""
  ${If} $1 P<> 0
    ${IApplicationDestinations::SetAppID} $1 '("${BUNDLE_ID}")i.r0'
    ${If} $0 >= 0
      ${IApplicationDestinations::RemoveAllDestinations} $1 ''
    ${EndIf}
    ${IUnknown::Release} $1 ""
  ${EndIf}
!macroend

; Unpins a shortcut from the Start menu and the taskbar (from Tauri's template).
!macro UnpinShortcut shortcut
  !insertmacro ComHlpr_CreateInProcInstance ${CLSID_StartMenuPin} ${IID_IStartMenuPinnedList} r0 ""
  ${If} $0 P<> 0
    System::Call 'SHELL32::SHCreateItemFromParsingName(ws, p0, g "${IID_IShellItem}", *p0r1)' "${shortcut}"
    ${If} $1 P<> 0
      ${IStartMenuPinnedList::RemoveFromList} $0 '(r1)'
      ${IUnknown::Release} $1 ""
    ${EndIf}
    ${IUnknown::Release} $0 ""
  ${EndIf}
!macroend

!define /ifndef MAX_PATH 260
!define /ifndef SLGP_RAWPATH 0x4

; Pushes 1 when the .lnk's target is `target`, else 0. Modifies $0 to $3.
!macro IsShortcutTarget shortcut target
  StrCpy $3 0
  !insertmacro ComHlpr_CreateInProcInstance ${CLSID_ShellLink} ${IID_IShellLink} r0 ""
  ${If} $0 P<> 0
    ${IUnknown::QueryInterface} $0 '("${IID_IPersistFile}", .r1)'
    ${If} $1 P<> 0
      ${IPersistFile::Load} $1 '("${shortcut}", ${STGM_READ})'
      System::Alloc ${MAX_PATH}
      Pop $2
      ${IShellLink::GetPath} $0 '(.r2, ${MAX_PATH}, 0, ${SLGP_RAWPATH})'
      ${If} $2 == "${target}"
        StrCpy $3 1
      ${EndIf}
      System::Free $2
      ${IUnknown::Release} $1 ""
    ${EndIf}
    ${IUnknown::Release} $0 ""
  ${EndIf}
  Push $3
!macroend

; ---- failing without waiting for anyone -----------------------------------------------------

; Abort ends the install, but a passive install then stays on its "failed" page until someone
; clicks Close or Cancel (and .onInstFailed only runs on that click): nobody does in an update. So
; passive and silent runs leave at once with exit code 2, and the installer starts the app that
; was there again first (/R), as .onInstFailed's comment promises.
!macro FailInstall message
  ${If} $PassiveMode = 1
  ${OrIf} ${Silent}
    DetailPrint "${message}"
    Call RestartApp
    SetErrorLevel 2
    Quit
  ${EndIf}
  Abort "${message}"
!macroend

!macro FailUninstall message
  ${If} $PassiveMode = 1
  ${OrIf} ${Silent}
    SetErrorLevel 2
    Quit
  ${EndIf}
  Abort "${message}"
!macroend

; ---- closing the running app ----------------------------------------------------------------

; Ends the n8tray.exe that runs from $INSTDIR, and nothing else: the Restart Manager is asked about
; that one file, so a copy running from another folder and the hosted apps are never touched.
; No file in use (or no such file) is a success.
;
; The Restart Manager can also report a failure when nothing of ours runs: a virus scanner that is
; still looking at a file written a moment ago holds a handle, and it cannot be shut down. So a
; failure is tried again a few times, and then:
;   - a normal (interactive) run says so and stops, so the user can close the app;
;   - a passive or silent run never shows a dialog (an update has nobody to click it, and one
;     here once hung a CI run for good): the INSTALLER goes on, and the file copy that follows
;     fails the install (and starts the old app again with /R) if the exe really is still in use.
;     The UNINSTALLER has no such second check (it would delete the Installed-apps entry and
;     leave the exe), so it stops, without a dialog, whenever the app could not be closed.
!macro CloseAppFunction un
Function ${un}CloseApp
  ${If} ${FileExists} "$INSTDIR\${MAIN_BINARY}.exe"
    StrCpy $1 0
    ${Do}
      !insertmacro RestartManager_ShutdownFile "$INSTDIR\${MAIN_BINARY}.exe" $0
      ${If} $0 = 0
        ${ExitDo}
      ${EndIf}
      IntOp $1 $1 + 1
      ${If} $1 >= 5
        ${ExitDo}
      ${EndIf}
      Sleep 1000
    ${Loop}
    ${If} $0 <> 0
      ${If} $PassiveMode <> 1
      ${AndIfNot} ${Silent}
        MessageBox MB_ICONSTOP "${PRODUCT_NAME} is running and could not be closed (error $0). Close it and try again."
      ${EndIf}
      !if "${un}" == ""
        ${If} $PassiveMode <> 1
        ${AndIfNot} ${Silent}
          Abort "${PRODUCT_NAME} is running and could not be closed (error $0)."
        ${EndIf}
        DetailPrint "The Restart Manager reported error $0 for ${MAIN_BINARY}.exe; going on."
      !else
        !insertmacro FailUninstall "${PRODUCT_NAME} is running and could not be closed (error $0)."
      !endif
    ${EndIf}
  ${EndIf}
FunctionEnd
!macroend
!insertmacro CloseAppFunction ""
!insertmacro CloseAppFunction "un."

; ---- install --------------------------------------------------------------------------------

Function .onInit
  ${GetOptions} $CMDLINE "/P" $PassiveMode
  ${IfNot} ${Errors}
    StrCpy $PassiveMode 1
  ${EndIf}
  ${GetOptions} $CMDLINE "/NS" $NoShortcutMode
  ${IfNot} ${Errors}
    StrCpy $NoShortcutMode 1
  ${EndIf}
  ${GetOptions} $CMDLINE "/UPDATE" $UpdateMode
  ${IfNot} ${Errors}
    StrCpy $UpdateMode 1
  ${EndIf}

  SetShellVarContext current
  ${If} ${RunningX64}
    SetRegView 64
  ${EndIf}

  ; Without /D=dir: the folder an earlier install (this one or a Tauri one) recorded, else the
  ; per-user default.
  ${If} $INSTDIR == "${PLACEHOLDER_INSTALL_DIR}"
    StrCpy $INSTDIR "$LOCALAPPDATA\${PRODUCT_NAME}"
    ReadRegStr $4 HKCU "${MANUPRODUCTKEY}" ""
    ${If} $4 != ""
      StrCpy $INSTDIR $4
    ${EndIf}
  ${EndIf}
FunctionEnd

Function SkipIfPassive
  ${IfThen} $PassiveMode = 1 ${|} Abort ${|}
FunctionEnd

Function un.SkipIfPassive
  ${IfThen} $PassiveMode = 1 ${|} Abort ${|}
FunctionEnd

Function RunMainBinary
  Exec '"$INSTDIR\${MAIN_BINARY}.exe"'
FunctionEnd

Function CreateOrUpdateStartMenuShortcut
  ; An update keeps the shortcuts as they are, so a shortcut the user removed stays removed.
  ${If} $UpdateMode = 1
  ${OrIf} $NoShortcutMode = 1
    Return
  ${EndIf}
  CreateShortcut "$SMPROGRAMS\${PRODUCT_NAME}.lnk" "$INSTDIR\${MAIN_BINARY}.exe"
  !insertmacro SetLnkAppUserModelId "$SMPROGRAMS\${PRODUCT_NAME}.lnk"
FunctionEnd

Function CreateOrUpdateDesktopShortcut
  ${If} $UpdateMode = 1
  ${OrIf} $NoShortcutMode = 1
    Return
  ${EndIf}
  CreateShortcut "$DESKTOP\${PRODUCT_NAME}.lnk" "$INSTDIR\${MAIN_BINARY}.exe"
  !insertmacro SetLnkAppUserModelId "$DESKTOP\${PRODUCT_NAME}.lnk"
FunctionEnd

Section Install
  SetOutPath $INSTDIR

  ; An install that died between its two renames leaves no exe but an .exe.old: put it back first,
  ; so the app that was there is never lost (and /R of a failed install can start it).
  ${IfNot} ${FileExists} "$INSTDIR\${MAIN_BINARY}.exe"
  ${AndIf} ${FileExists} "$INSTDIR\${MAIN_BINARY}.exe.old"
    Rename "$INSTDIR\${MAIN_BINARY}.exe.old" "$INSTDIR\${MAIN_BINARY}.exe"
  ${EndIf}

  Call CloseApp

  ; An exe that stays locked (the app could not be closed in time) must fail the install instead
  ; of leaving the old exe next to a new version number. Writing over it with File would raise
  ; NSIS's own "Error opening file for writing" Abort/Retry/Ignore box (/nonfatal only covers a
  ; missing source file), which waits for a click that never comes in a passive install. So the
  ; exe is replaced by renaming (below), where every failure sets the error flag and no box.
  ;
  ; The uninstaller is written first: if it cannot be (error flag, no box), the install stops before
  ; the exe is touched, and the app that was there can simply be started again.
  ClearErrors
  WriteUninstaller "$INSTDIR\uninstall.exe"
  ${If} ${Errors}
    !insertmacro FailInstall "${PRODUCT_NAME}: could not write uninstall.exe."
  ${EndIf}
  ; The exe is replaced by renaming, in an order that never leaves the folder without an exe (a
  ; running exe cannot be deleted or overwritten, but it CAN be renamed, within its folder):
  ;   1. stale leftovers of an earlier install go (.exe.old, .exe.new);
  ;   2. the new exe is written as .exe.new (after a probe: a file that cannot be opened would
  ;      raise the same Abort/Retry/Ignore box);
  ;   3. the old exe is renamed to .exe.old - if that fails the old exe is untouched;
  ;   4. .exe.new is renamed to the exe - if that fails, .exe.old goes back;
  ;   5. .exe.old is deleted once the registry is written (a failure is harmless: the next install
  ;      and the uninstaller delete it).
  ; A first install has no exe to rename aside.
  Delete "$INSTDIR\${MAIN_BINARY}.exe.old"
  Delete "$INSTDIR\${MAIN_BINARY}.exe.new"
  ClearErrors
  FileOpen $0 "$INSTDIR\${MAIN_BINARY}.exe.new" w
  ${If} ${Errors}
    !insertmacro FailInstall "${PRODUCT_NAME}: could not write ${MAIN_BINARY}.exe.new."
  ${EndIf}
  FileClose $0
  File "/oname=${MAIN_BINARY}.exe.new" "${EXE_SRC}"
  ${If} ${FileExists} "$INSTDIR\${MAIN_BINARY}.exe"
    ClearErrors
    Rename "$INSTDIR\${MAIN_BINARY}.exe" "$INSTDIR\${MAIN_BINARY}.exe.old"
    ${If} ${Errors}
      Delete "$INSTDIR\${MAIN_BINARY}.exe.new"
      !insertmacro FailInstall "${PRODUCT_NAME}: could not replace ${MAIN_BINARY}.exe (is it still running?)."
    ${EndIf}
  ${EndIf}
  ClearErrors
  Rename "$INSTDIR\${MAIN_BINARY}.exe.new" "$INSTDIR\${MAIN_BINARY}.exe"
  ${If} ${Errors}
    Rename "$INSTDIR\${MAIN_BINARY}.exe.old" "$INSTDIR\${MAIN_BINARY}.exe"
    Delete "$INSTDIR\${MAIN_BINARY}.exe.new"
    !insertmacro FailInstall "${PRODUCT_NAME}: could not put ${MAIN_BINARY}.exe in place."
  ${EndIf}

  ; The install folder, for the next install and for the uninstaller (as Tauri's template does).
  WriteRegStr HKCU "${MANUPRODUCTKEY}" "" $INSTDIR

  WriteRegStr HKCU "${UNINSTKEY}" "MainBinaryName" "${MAIN_BINARY}.exe"
  WriteRegStr HKCU "${UNINSTKEY}" "DisplayName" "${PRODUCT_NAME}"
  WriteRegStr HKCU "${UNINSTKEY}" "DisplayIcon" '"$INSTDIR\${MAIN_BINARY}.exe"'
  WriteRegStr HKCU "${UNINSTKEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNINSTKEY}" "Publisher" "${MANUFACTURER}"
  WriteRegStr HKCU "${UNINSTKEY}" "InstallLocation" '"$INSTDIR"'
  WriteRegStr HKCU "${UNINSTKEY}" "UninstallString" '"$INSTDIR\uninstall.exe"'
  WriteRegDWORD HKCU "${UNINSTKEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINSTKEY}" "NoRepair" 1

  ${GetSize} "$INSTDIR" "/M=uninstall.exe /S=0K /G=0" $0 $1 $2
  IntOp $0 $0 + ${ESTIMATEDSIZE}
  IntFmt $0 "0x%08X" $0
  WriteRegDWORD HKCU "${UNINSTKEY}" "EstimatedSize" "$0"

  ; The old exe set aside above is no longer needed (a failure to delete it is harmless).
  Delete "$INSTDIR\${MAIN_BINARY}.exe.old"

  Call CreateOrUpdateStartMenuShortcut
  ; Silent and passive installs have no finish page, so they create the desktop shortcut here.
  ${If} $PassiveMode = 1
  ${OrIf} ${Silent}
    Call CreateOrUpdateDesktopShortcut
  ${EndIf}

  ${If} $PassiveMode = 1
    SetAutoClose true
  ${EndIf}
SectionEnd

; Sets $R0 to everything after "/ARGS " on the command line (Tauri's updater appends the app's
; own arguments there), or to "" when there is none. Uses $R1 to $R3.
Function GetArgsTail
  StrCpy $R0 ""
  StrCpy $R1 0
  StrLen $R2 $CMDLINE
  ${While} $R1 < $R2
    StrCpy $R3 $CMDLINE 6 $R1
    ${If} $R3 == "/ARGS "
      IntOp $R1 $R1 + 6
      StrCpy $R0 $CMDLINE "" $R1
      ${Break}
    ${EndIf}
    IntOp $R1 $R1 + 1
  ${EndWhile}
FunctionEnd

; Starts the installed app with the /ARGS arguments, when /R was given in a passive or silent
; install (the others have a finish page).
;
; The app is started with Exec, so it runs with the installer's rights. The installer asks for no
; elevation (RequestExecutionLevel user) and Tauri's updater runs it as the user, so that is a
; normal, un-elevated start. Only a user who chose "Run as administrator" gets an elevated app;
; starting it un-elevated from there needs a shell trick (Tauri's RunAsUser plugin) that is not
; worth a plugin for a case the update path never takes.
Function RestartApp
  ${If} $PassiveMode = 1
  ${OrIf} ${Silent}
    ${GetOptions} $CMDLINE "/R" $R0
    ${IfNot} ${Errors}
      ${If} ${FileExists} "$INSTDIR\${MAIN_BINARY}.exe"
        Call GetArgsTail
        Exec '"$INSTDIR\${MAIN_BINARY}.exe" $R0'
      ${EndIf}
    ${EndIf}
  ${EndIf}
FunctionEnd

Function .onInstSuccess
  Call RestartApp
FunctionEnd

; An install that fails (the app could not be closed, a file stayed locked) must not leave an
; update without its tray: the app that was there is started again, as /R asked.
;
; A passive install would otherwise stay on its "failed" page waiting for a click: it leaves with a
; nonzero exit code instead (a silent one does so by itself).
Function .onInstFailed
  Call RestartApp
  ${If} $PassiveMode = 1
    SetErrorLevel 2
    Quit
  ${EndIf}
FunctionEnd

; ---- uninstall ------------------------------------------------------------------------------

; Same for a failed passive uninstall: no waiting on a page.
Function un.onUninstFailed
  ${If} $PassiveMode = 1
    SetErrorLevel 2
    Quit
  ${EndIf}
FunctionEnd

Function un.onInit
  SetShellVarContext current
  ${If} ${RunningX64}
    SetRegView 64
  ${EndIf}
  ${GetOptions} $CMDLINE "/P" $PassiveMode
  ${IfNot} ${Errors}
    StrCpy $PassiveMode 1
  ${EndIf}
  ${GetOptions} $CMDLINE "/UPDATE" $UpdateMode
  ${IfNot} ${Errors}
    StrCpy $UpdateMode 1
  ${EndIf}
FunctionEnd

Section Uninstall
  Call un.CloseApp

  Delete "$INSTDIR\${MAIN_BINARY}.exe"
  ; An exe that could not be deleted must not leave the Installed-apps entry gone: stop here, with
  ; the entry, the shortcuts and the uninstaller still in place, so the uninstall can be run again.
  ${If} ${FileExists} "$INSTDIR\${MAIN_BINARY}.exe"
    !insertmacro FailUninstall "${PRODUCT_NAME}: could not delete ${MAIN_BINARY}.exe (is it still running?)."
  ${EndIf}
  Delete "$INSTDIR\${MAIN_BINARY}.exe.new"
  Delete "$INSTDIR\${MAIN_BINARY}.exe.old"
  Delete "$INSTDIR\uninstall.exe"
  RMDir "$INSTDIR"

  ; Shortcuts and the sign-in entry stay when this is only the first half of an update.
  ${If} $UpdateMode <> 1
    !insertmacro IsShortcutTarget "$SMPROGRAMS\${PRODUCT_NAME}.lnk" "$INSTDIR\${MAIN_BINARY}.exe"
    Pop $0
    ${If} $0 = 1
      !insertmacro UnpinShortcut "$SMPROGRAMS\${PRODUCT_NAME}.lnk"
      Delete "$SMPROGRAMS\${PRODUCT_NAME}.lnk"
    ${EndIf}
    !insertmacro IsShortcutTarget "$DESKTOP\${PRODUCT_NAME}.lnk" "$INSTDIR\${MAIN_BINARY}.exe"
    Pop $0
    ${If} $0 = 1
      !insertmacro UnpinShortcut "$DESKTOP\${PRODUCT_NAME}.lnk"
      Delete "$DESKTOP\${PRODUCT_NAME}.lnk"
    ${EndIf}
    !insertmacro DeleteAppUserModelId
    ; "Start with Windows" belongs to the app. Tauri's uninstaller deletes the value outright; here
    ; it goes only when it starts this folder's exe (a value another program wrote is left).
    ReadRegStr $0 HKCU "${RUNKEY}" "${PRODUCT_NAME}"
    ${If} $0 != ""
      System::Call 'shlwapi::StrStrIW(w r0, w "$INSTDIR\${MAIN_BINARY}.exe") p .r1'
      ${If} $1 P<> 0
        DeleteRegValue HKCU "${RUNKEY}" "${PRODUCT_NAME}"
      ${EndIf}
    ${EndIf}
  ${EndIf}

  ; The Installed-apps entry goes. The publisher key (the install folder, for the next install) stays
  ; on an ordinary uninstall, as with Tauri's: it only goes with its "delete app data" box.
  DeleteRegKey HKCU "${UNINSTKEY}"

  ; %LOCALAPPDATA%\N8Tray (settings, history, hosted apps) is deliberately left alone.

  ${If} $PassiveMode = 1
  ${OrIf} $UpdateMode = 1
    SetAutoClose true
  ${EndIf}
SectionEnd
