import AppKit
import ApplicationServices


extension Controller {
 @objc func openMenuDataPermissions() { guard menuManagementSupported else { return }; openPrivacySettings("Privacy_AllFiles") }
 // Permission checks never display an alert or open another app.
 func probeSetupPermissions() {
  guard menuManagementSupported else { checkMenuDataAccess(); return }
  guard setupPending,!suspended,!terminating,!checkingPermissions,!setupReadiness.isActive else { return }
  checkingPermissions=true
  visibilityQueue.async {
   let access=self.menuSwitches.accessStatus()
   DispatchQueue.main.async {
    self.checkingPermissions=false
    guard self.setupPending,!self.suspended,!self.terminating else { return }
    self.menuDataAccess=access; self.menuDataReadable=access == .available
    self.advancePermissionSetup()
   }
  }
 }
 func advancePermissionSetup() {
  guard menuManagementSupported,setupPending,!suspended,!terminating,!wakeRecovery.isActive else { return }
  let granted=controlAccessGranted && menuDataAccess == .available
  if granted != setupPermissionsWereReady {
   setupPermissionsWereReady=granted; setupReadiness.cancel()
  }
  if granted && isInstalled && setupReadiness.state == .idle { beginSetupReadiness() }
  refreshSettingsUI()
 }
 func beginSetupReadiness() {
  setupReadiness.start(attempt:{ [weak self] token,done in
   guard let self,self.setupReadiness.accepts(token),self.setupPending,!self.suspended,!self.terminating else { done(false); return }
   let checked:()->Void = { [weak self] in
    guard let self,self.setupReadiness.accepts(token) else { return }
    done(self.accessReady)
   }
   #if SIDETRAY_UX_FIXTURE
   if let check=self.fixtureReadinessCheck { check(checked); return }
   #endif
   self.checkMenuDataAccess(completion:{ DispatchQueue.main.asyncAfter(deadline:.now()+0.3,execute:checked) })
  },finished:{ [weak self] ok in
   guard let self else { return }
   if ok { self.visibilityMessage="" }
   else if self.controlAccessGranted && self.menuDataAccess == .available {
    self.visibilityMessage="SideTray could not finish connecting to the menu bar. Your permissions are granted. Choose Retry."
   }
   self.refreshSettingsUI()
  })
  refreshSettingsUI()
 }
 // Returns true while access recovery owns resuming the saved layout.
 @discardableResult func updatePermissionRecovery() -> Bool {
  guard menuManagementSupported,!wakeRecovery.isActive else { return false }
  let action=permissionRecovery.evaluate(setupPending:setupPending,installed:isInstalled,
   controlGranted:controlAccessGranted,dataPermissionMissing:menuDataAccess == .permissionRequired,ready:accessReady && !visibilityPaused && !wakeRecovery.isActive)
  switch action {
  case .present:
   showSettings(destination:"permissions")
  case .resume:
   placementBusy=true; refreshSettingsUI()
   resumeAfterPermissions { ok in
    self.placementBusy=false
    self.permissionRecovery.finished(success:ok)
    if ok {
     self.visibilityMessage=""
     #if SIDETRAY_UX_FIXTURE
     if self.fixtureResumeVisibility == nil { self.arrangeControl() }
     #else
     self.arrangeControl()
     #endif
    }
    self.refreshSettingsUI()
   }
  case .none: break
  }
  return action == .resume || permissionRecovery.isActive
 }
 private func resumeAfterPermissions(_ completion:@escaping(Bool)->Void) {
  #if SIDETRAY_UX_FIXTURE
  if let action=fixtureResumeVisibility { action(completion); return }
  #endif
  applyVisibility(completion:completion)
 }
 @objc func checkMenuDataAccess() { checkMenuDataAccess(completion:nil) }
 func checkMenuDataAccess(completion:(()->Void)?) {
  guard menuManagementSupported else {
   menuDataAccess = .unsupported; menuDataReadable=false; permissionCheckRequested=false
   visibilityMessage=PlatformCompatibility.unsupportedMessage
   refreshSettingsUI(); completion?(); return
  }
  guard !checkingPermissions,!terminating else { completion?(); return }; checkingPermissions=true
  let recover = !startupRecoveryComplete || recoveryBlocked || visibilityPaused
  visibilityQueue.async {
   let access=self.menuSwitches.accessStatus()
   let available=access == .available
   var recoveryFailure:Error?
   if available && recover {
    do { try self.menuSwitches.restore() } catch { recoveryFailure=error }
   }
   DispatchQueue.main.async {
    self.checkingPermissions=false
    defer { completion?() }
    guard !self.terminating,!self.suspended else { return }
    self.menuDataAccess=access
    let changed=self.menuDataReadable != available
    self.menuDataReadable=available
    guard available else {
     if changed || self.permissionCheckRequested {
      self.visibilityMessage=access == .unsupported ? "This macOS version is not supported. SideTray will not change menu bar settings."
       : access == .permissionRequired
       ? (self.menuSwitches.hasRecoveryRecord ? "Restore Full Disk Access to recover your hidden icons." : "Full Disk Access is needed. Open Permissions to continue.")
       : "Menu bar settings could not be read. Choose Retry; changing permissions may not be necessary."
     }
     self.permissionCheckRequested=false
     self.updatePermissionRecovery()
     self.refreshSettingsUI()
     return
    }
    if let recoveryFailure {
     self.recoveryBlocked=true
     self.visibilityMessage=recoveryExplanation(recoveryFailure)
     self.permissionCheckRequested=false
     self.refreshSettingsUI()
     if !self.wakeRecovery.isActive && !self.setupReadiness.isActive { self.showSettings(destination:"permissions") }
     return
    }
    self.preserveInterruptedLayout()
    self.startupRecoveryComplete=true; self.recoveryBlocked=false
    if self.recoveryWatcher?.isRunning != true {
     let watcher=Process(); watcher.executableURL=Bundle.main.executableURL
     watcher.arguments=["--watch-visibility",String(ProcessInfo.processInfo.processIdentifier)]
     watcher.standardOutput=FileHandle.nullDevice; watcher.standardError=FileHandle.nullDevice
     do { try watcher.run(); self.recoveryWatcher=watcher }
     catch { self.visibilityMessage="Menu bar recovery could not start. Choose Retry."; self.refreshSettingsUI(); return }
    }
    UserDefaults.standard.set(true,forKey:"useMenuSwitches")
    let requested=self.permissionCheckRequested; self.permissionCheckRequested=false
    if requested { self.visibilityPaused=false }
    if self.wakeRecovery.isActive { self.refreshSettingsUI(); return }
    if self.setupPending { self.visibilityMessage=""; self.refreshSettingsUI(); return }
    if self.updatePermissionRecovery() { self.refreshSettingsUI(); return }
    if changed || requested {
     self.applyVisibility { ok in
      if ok { self.visibilityMessage=""; self.arrangeControl() }
      self.refreshSettingsUI()
     }
    } else { self.refreshSettingsUI() }
   }
  }
 }
 // A passive access check must not mark the menu layout healthy just
 // because the helper can start again. Retry uses the existing resume path.
 func preserveInterruptedLayout() {
  guard startupRecoveryComplete, recoveryBlocked || !recoveryHelperRunning,
        !setupPending, !wakeRecovery.isActive, !permissionCheckRequested,
        !permissionRecovery.isActive else { return }
  permissionRecovery.requireLayoutRetry()
  visibilityMessage="Menu bar recovery was interrupted. Choose Retry to restore your saved layout."
 }
 @objc func recheckPermissions() {
  awaitingMenuReturn=false
  logRecovery(.manualRetry)
  unhiddenApps.removeAll()
  wakeRecovery.cancel()
  if setupPending { setupReadiness.cancel(); setupPermissionsWereReady=false; probeSetupPermissions(); return }
  #if SIDETRAY_UX_FIXTURE
  fixtureCheckPermissions?(); return
  #else
  permissionRecovery.retry(); permissionCheckRequested=true; checkMenuDataAccess(); refreshSettingsUI()
  #endif
 }
 @objc func finishSetup() {
  guard accessReady,!setupReadiness.isActive,!placementBusy else { showSettings(destination:"permissions"); return }
  // Completing onboarding is durable even if the first layout needs recovery.
  setupReadiness.cancel()
  setupPending=false; UserDefaults.standard.set(true,forKey:"setupComplete")
  placementBusy=true; refreshSettingsUI()
  let completed:(Bool)->Void = { ok in
   self.placementBusy=false
   if ok {
    self.visibilityMessage=""
    #if SIDETRAY_UX_FIXTURE
    if self.fixtureInitialLayout == nil { self.arrangeControl(); self.settings?.orderOut(nil); self.toggle() }
    #else
    self.arrangeControl(); self.settings?.orderOut(nil); self.toggle()
    #endif
   } else {
    self.visibilityPaused=true
    if self.visibilityMessage.isEmpty { self.visibilityMessage="Setup is complete, but the menu bar could not be updated. Your choices are saved. Choose Retry in Permissions." }
    self.showSettings(destination:"permissions")
   }
   self.refreshSettingsUI()
  }
  #if SIDETRAY_UX_FIXTURE
  if let action=fixtureInitialLayout { action(completed); return }
  #endif
  applyVisibility(completion:completed)
 }
 @objc func openPermissions() {
  guard menuManagementSupported else { return }
  guard isInstalled else { showSettings(destination:"permissions"); return }
  openPrivacySettings("Privacy_Accessibility")
 }
 private func openPrivacySettings(_ pane:String) {
  #if SIDETRAY_UX_FIXTURE
  if let open=fixtureOpenSettings { open(pane); return }
  #endif
  #if !SIDETRAY_UX_FIXTURE || SIDETRAY_PERMISSION_JOURNEY
  if let url=URL(string:"x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?"+pane) { NSWorkspace.shared.open(url) }
  #endif
 }
 @objc func showPermissionApp() { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
}
