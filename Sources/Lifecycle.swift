import AppKit
import ApplicationServices

struct QuitRecoveryWarning {
 let buttons=["Keep SideTray Open","Quit Anyway"]
 let informativeText:String
 init(_ failure:Error) {
  informativeText=recoveryExplanation(failure)+" Quitting now may leave icons hidden until access is restored and SideTray is opened again."
 }
 func makeAlert() -> NSAlert {
  let alert=NSAlert(); alert.alertStyle = .warning
  alert.messageText="Some menu bar icons could not be restored"
  alert.informativeText=informativeText
  for title in buttons { alert.addButton(withTitle:title) }
  return alert
 }
}

extension Controller {
 func applicationDidBecomeActive(_ notification:Notification) {
  if setupPending { probeSetupPermissions() }
  else if !canManageVisibility || settings?.isVisible == true { checkMenuDataAccess() }
 }
 func handleSleep() {
  logRecovery(.sleep)
  setupReadiness.cancel()
  workspaceRefresh?.cancel(); lateDiscovery?.cancel(); discovery.invalidate()
  workspaceLayoutPending=false
  suspended=true; wakeRecovery.cancel(); pendingTrayOpen=false; controlArrangementPending=false
  stopMenuWatch(); dismissTray(); activation.cancel(); ordering.cancel(); restoreVisibility()
 }
 func handleWake() {
  guard suspended else { logRecovery(.wakeIgnored); return } // Duplicate wake notifications do not reset the budget.
  suspended=false
  guard menuManagementSupported,!terminating,!setupPending,isInstalled else { return }
  logRecovery(.wakeStarted)
  visibilityMessage="Waiting for the menu bar after wake…"
  wakeRecovery.startEvaluating(attempt:{ [weak self] token,done in
   self?.attemptWakeRecovery(token:token,completion:done)
  },finished:{ [weak self] ok in
   guard let self else { return }
   if ok {
    self.visibilityPaused=false; self.visibilityMessage=""
    if self.permissionRecovery.isActive { self.permissionRecovery.finished(success:true) }
    #if SIDETRAY_UX_FIXTURE
    if self.fixtureWakeAttempt == nil { self.arrangeControl() }
    #else
    self.arrangeControl()
    #endif
   } else if !self.controlAccessGranted || self.menuDataAccess == .permissionRequired {
    self.visibilityPaused=false; self.updatePermissionRecovery()
   } else {
    self.visibilityPaused=true
    self.visibilityMessage=self.wakeRecovery.readinessExpired
     ? "The menu bar did not become ready after waking. SideTray has paused. Use Retry to try again."
     : "SideTray could not restore the layout after waking and has stopped retrying. Use Retry to try again."
   }
   self.logRecovery(ok ? .wakeSucceeded : .wakeExhausted)
   NSLog("SideTray wake recovery: %@ after %d attempts",ok ? "restored" : "stopped",self.wakeRecovery.attempts)
   self.refreshSettingsUI()
  })
  refreshSettingsUI()
 }
 var externalMenuOpen:Bool {
  #if SIDETRAY_UX_FIXTURE
  if let value=fixtureExternalMenuOpen { return value }
  #endif
  return (CGWindowListCopyWindowInfo(.optionOnScreenOnly,kCGNullWindowID) as? [[String:Any]] ?? []).contains {
   $0[kCGWindowLayer as String] as? Int == 101 && $0[kCGWindowOwnerPID as String] as? Int != Int(ProcessInfo.processInfo.processIdentifier)
  }
 }
 var wakeMouseDown:Bool {
  #if SIDETRAY_UX_FIXTURE
  return fixtureMouseDown
  #else
  return NSEvent.pressedMouseButtons != 0
  #endif
 }
 func attemptWakeRecovery(token:Int,completion:@escaping(WakeRecovery.Result)->Void) {
  logRecovery(.attemptStarted,token:token)
  func blocked(_ event:RecoveryDiagnostics.Event) { logRecovery(event,token:token); completion(.deferred) }
  guard wakeRecovery.accepts(token),!suspended,!terminating,!setupPending else { blocked(.cancelled); return }
  guard !openingMenu else { blocked(.menuOpening); return }
  guard !placementBusy else { blocked(.placementBusy); return }
  guard !ordering.isMoving else { blocked(.orderingBusy); return }
  guard activeMenuBundle == nil else { blocked(.activeMenu); return }
  guard !wakeMouseDown else { blocked(.mouseDown); return }
  #if SIDETRAY_UX_FIXTURE
  if let attempt=fixtureWakeAttempt { attempt(token) { completion($0 ? .succeeded : .failed) }; return }
  #endif
  guard !checkingPermissions else { blocked(.checkingAccess); return }
  guard !externalMenuOpen else { blocked(.externalPopup); return }
  let slots=barSlots()
  guard slots.contains(where:{ $0.bundle == Bundle.main.bundleIdentifier }) else {
   logRecovery(.ownButtonMissing,token:token,metrics:[.slots:slots.count]); completion(.deferred); return
  }
  // Readiness skips consume the finite settling budget, not a layout attempt.
  checkMenuDataAccess(completion:{ [weak self] in
   guard let self else { completion(.deferred); return }
   guard self.wakeRecovery.accepts(token),!self.suspended,!self.terminating else { self.logRecovery(.cancelled,token:token); completion(.deferred); return }
   guard self.accessReady else {
    self.logRecovery(.accessNotReady,token:token,metrics:[.controlGranted:self.controlAccessGranted ? 1:0,.dataReadable:self.menuDataReadable ? 1:0,.startupRecovered:self.startupRecoveryComplete ? 1:0,.recoveryBlocked:self.recoveryBlocked ? 1:0,.helperRunning:self.recoveryHelperRunning ? 1:0]); completion(.deferred); return
   }
   guard !self.openingMenu else { blocked(.menuOpening); return }
   guard !self.placementBusy else { blocked(.placementBusy); return }
   guard !self.ordering.isMoving else { blocked(.orderingBusy); return }
   guard self.activeMenuBundle == nil else { blocked(.activeMenu); return }
   guard !wakeMouseDown else { blocked(.mouseDown); return }
   guard !self.externalMenuOpen else { blocked(.externalPopup); return }
   self.visibilityPaused=false; self.permissionRecovery.retry()
   self.logRecovery(.applyingLayout,token:token)
   self.applyVisibility(wakeToken:token) { ok in
    self.logRecovery(ok ? .layoutSucceeded : .layoutFailed,token:token)
    completion(ok ? .succeeded : .failed)
   }
  })
 }
 func displayChanged() {
  displayRevision += 1
  trayDisplay=nil; trayAnchor=nil
  discovery.invalidate()
  ordering.cancel()
  dismissTray()
  activation.cancel()
  arrangeControl()
 }
 func installLifecycle() {
  func observe(_ center:NotificationCenter,_ name:Notification.Name,_ action:@escaping()->Void) {
   observers.append((center,center.addObserver(forName:name,object:nil,queue:.main) { _ in action() }))
  }
  let workspace=NSWorkspace.shared.notificationCenter
  for name in [NSWorkspace.didLaunchApplicationNotification,NSWorkspace.didTerminateApplicationNotification] {
   let token=workspace.addObserver(forName:name,object:nil,queue:.main) { [weak self] notification in
    guard let self else { return }
    let app=notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    self.workspaceChanged(app?.bundleIdentifier)
    self.workspaceRefresh?.cancel()
    let refresh=DispatchWorkItem { [weak self] in
     guard let self,!self.suspended,!self.terminating else { return }
     self.refreshSettingsUI()
     self.workspaceLayoutPending=true
     self.discoverLateApps()
    }
    self.workspaceRefresh=refresh
    DispatchQueue.main.asyncAfter(deadline:.now()+0.35,execute:refresh)
    if name == NSWorkspace.didLaunchApplicationNotification {
     self.lateDiscovery?.cancel()
     let late=DispatchWorkItem { [weak self] in self?.discovery.invalidate(); self?.discoverLateApps() }
     self.lateDiscovery=late
     DispatchQueue.main.asyncAfter(deadline:.now()+7,execute:late)
    }
   }
   observers.append((workspace,token))
  }
  observe(workspace,NSWorkspace.didWakeNotification) { [weak self] in self?.handleWake() }
  observe(workspace,NSWorkspace.willSleepNotification) { [weak self] in self?.handleSleep() }
  observe(workspace,NSWorkspace.activeSpaceDidChangeNotification) { [weak self] in self?.dismissTray() }
  observe(NotificationCenter.default,NSApplication.didChangeScreenParametersNotification) { [weak self] in self?.displayChanged() }
  permissionTimer=Timer.scheduledTimer(withTimeInterval:3,repeats:true) { [weak self] _ in
   guard let self,self.menuManagementSupported else { return }
   self.scheduleControlArrangement()
   if let watcher=self.recoveryWatcher,!watcher.isRunning,!self.recoveryBlocked {
    self.recoveryBlocked=true; self.restoreVisibility()
    self.visibilityMessage="The recovery helper stopped. SideTray is restoring icons. Use Retry to restart it."
    self.refreshSettingsUI()
   }
   if self.setupPending {
    let control=self.controlAccessGranted
    if control != self.trusted { self.trusted=control; self.installGlobalMonitor() }
    self.probeSetupPermissions(); return
   }
   if !self.menuDataReadable && !self.recoveryBlocked && (self.setupPending || self.permissionRecovery.isActive || self.settings?.isVisible == true) { self.checkMenuDataAccess() }
   let next=self.controlAccessGranted
   if next != self.trusted {
    self.discovery.invalidate()
    self.trusted=next
    self.installGlobalMonitor()
    if !next {
     self.stopMenuWatch(); self.activation.cancel(); self.ordering.cancel(); self.restoreVisibility(); self.dismissTray()
     if self.settings?.isVisible == true { self.refreshSettingsUI() }
    } else if self.permissionRecovery.isActive {
     self.updatePermissionRecovery(); self.refreshSettingsUI()
    } else if self.canManageVisibility {
     self.applyVisibility { ok in
      if ok { self.visibilityMessage=""; self.arrangeControl() }
      if self.settings?.isVisible == true { self.refreshSettingsUI() }
     }
    } else { self.visibilityMessage=""; self.refreshSettingsUI() }
   }
   self.updatePermissionRecovery()
   self.advancePermissionSetup()
   self.discoverLateApps()
  }
  permissionTimer?.tolerance=0.4
 }
 func workspaceChanged(_ bundle:String?) {
  discovery.invalidate()
  // A relaunched process deserves a fresh settling window, even if its old
  // icon never vanished between two scans.
  if let bundle { unhiddenApps.remove(bundle) }
 }
 var canReconcileApps:Bool {
  canManageVisibility && !suspended && !terminating && !openingMenu && !placementBusy &&
  !discoveringApps && !ordering.isMoving && activeMenuBundle == nil &&
  !visibilityPipeline.isBusy && !statusMenuOpen && !panel.isVisible
 }
 func discoverLateApps() {
  guard canReconcileApps else { return }
  // A launch or exit while the tray is open still needs a preferences pass.
  // A scan of visible buttons alone cannot find an app hidden by macOS.
  if workspaceLayoutPending {
   workspaceLayoutPending=false
   reconcileLayout()
  } else if discovery.fallbackDue() {
   reconcileSlots(barSlots())
  }
 }
 func reconcileSlots(_ slots:[BarSlot]) {
  let present=Set(slots.map(\.bundle))
  let latePinned=discovery.observePinned(present.intersection(effectiveVisible))
  let oldExceptions=unhiddenApps
  unhiddenApps.formIntersection(present)
  let exempt=effectiveVisible.union(unhiddenApps)
  let unexpected=slots.contains { !$0.bundle.hasPrefix("com.apple.") && $0.bundle != Bundle.main.bundleIdentifier && !exempt.contains($0.bundle) }
  guard unexpected else {
   if latePinned { arrangeControl() }
   if oldExceptions != unhiddenApps || latePinned { refreshSettingsUI() }
   return
  }
  rememberMenuApps(slots)
  reconcileLayout()
 }
 private func reconcileLayout() {
  #if SIDETRAY_UX_FIXTURE
  if let reconcile=fixtureReconcileLayout { reconcile(); return }
  #endif
  discoveringApps=true
  applyVisibility { ok in
   self.discoveringApps=false
   if ok { self.arrangeControl() }
   if self.settings?.isVisible == true { self.refreshSettingsUI() }
  }
 }
 func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
  // No backend has run on this OS. Preserve any older journal for a compatible update.
  guard menuManagementSupported else { return .terminateNow }
  guard !terminating else { return .terminateLater }
  terminating=true; suspended=true; pendingTrayOpen=false; controlArrangementPending=false; wakeRecovery.cancel(); setupReadiness.cancel()
  stopMenuWatch(); dismissTray(); activation.cancel(); ordering.cancel()
  visibilityQueue.async {
   var failure:Error?
   do { try self.menuSwitches.restore() } catch { failure=error }
   DispatchQueue.main.async {
    if let failure {
     self.recoveryBlocked=true
     self.visibilityMessage=recoveryExplanation(failure)
     if self.updates.installing {
      self.terminating=false; self.suspended=false
      sender.reply(toApplicationShouldTerminate:false)
      self.showSettings(destination:"permissions"); return
     }
     let alert=QuitRecoveryWarning(failure).makeAlert()
     NSApp.activate(ignoringOtherApps:true)
     if alert.runModal() == .alertFirstButtonReturn {
      self.terminating=false; self.suspended=false
      sender.reply(toApplicationShouldTerminate:false)
      self.showSettings(destination:"permissions"); return
     }
    }
    if self.updates.installing,let watcher=self.recoveryWatcher,watcher.isRunning {
     watcher.terminate()
     self.visibilityQueue.async {
      let deadline=Date().addingTimeInterval(3)
      while watcher.isRunning && Date() < deadline { usleep(20_000) }
      DispatchQueue.main.async {
       if watcher.isRunning {
        self.terminating=false; self.suspended=false; self.recoveryBlocked=true
        self.visibilityMessage="The recovery helper is still stopping. Try the update again in a moment."
        sender.reply(toApplicationShouldTerminate:false)
       } else { sender.reply(toApplicationShouldTerminate:true) }
      }
     }
    } else { sender.reply(toApplicationShouldTerminate:true) }
   }
  }
  return .terminateLater
 }
 func applicationWillTerminate(_ notification: Notification) { wakeRecovery.cancel(); setupReadiness.cancel(); suspended=true; stopMenuWatch(); permissionTimer?.invalidate();
  activation.cancel(); ordering.cancel(); shortcut.unregister(); for (center,token) in observers { center.removeObserver(token) }; STRestoreVisibility(); if let monitor { NSEvent.removeMonitor(monitor) }; if let localMonitor { NSEvent.removeMonitor(localMonitor) } }
}
