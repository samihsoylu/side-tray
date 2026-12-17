import AppKit
import ApplicationServices


extension Controller {
 func allowedBundles(reveal:String?=nil) -> [String] {
  var allowed=placement.visible
  allowed.formUnion(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier).filter { $0.hasPrefix("com.apple.") })
  // Include ourselves explicitly: NSWorkspace may not yet list us during launch.
  if let own=Bundle.main.bundleIdentifier { allowed.insert(own) }
  allowed.insert("io.sidetray.prototype")
  if let reveal { allowed.insert(reveal) }
  for app in NSWorkspace.shared.runningApplications {
   if let bundle=app.bundleIdentifier,allowed.contains(bundle),let identifier=menuSigningIdentifier(app) { allowed.insert(identifier) }
  }
  return allowed.sorted()
 }
 func applyVisibility(reveal:String?=nil,wakeToken:Int?=nil,completion:@escaping(Bool)->Void={_ in}) {
  visibilityPipeline.submit { finish in
   self.applyVisibilityNow(reveal:reveal,wakeToken:wakeToken) { ok in
    completion(ok)
    finish()
    self.flushPendingTrayOpen(); self.scheduleControlArrangement()
   }
  }
 }
 private func applyVisibilityNow(reveal:String?,wakeToken:Int?,completion:@escaping(Bool)->Void) {
  guard menuManagementSupported else { completion(false); return }
  if let token=wakeToken {
   guard wakeRecovery.accepts(token) else { completion(false); return }
  } else if wakeRecovery.isActive { completion(false); return }
  guard !visibilityPaused,!setupPending,permissionRecovery.state != .needsAttention else { completion(false); return }
  guard startupRecoveryComplete,!recoveryBlocked else {
   visibilityMessage="Recovery must finish before SideTray can hide icons. Open Permissions and use Retry."
   completion(false); return
  }
  guard !suspended,AXIsProcessTrusted() else {
   visibilityMessage=suspended ? "Menu bar visibility is temporarily suspended." : "Control access is needed before placement can be applied."
   restoreVisibility(); completion(false); return
  }
  guard isInstalled else {
   visibilityMessage="Move SideTray to Applications, then open it there to manage your menu bar."
   STRestoreVisibility(); completion(false); return
  }
  if useMenuSwitches {
   STRestoreVisibility()
   guard recoveryWatcher?.isRunning == true else {
    visibilityMessage="Menu bar recovery is not running. Check settings access in Permissions before changing placement."
    completion(false); return
   }
   var visible=placement.visible; visible.insert(Bundle.main.bundleIdentifier ?? "io.sidetray.prototype")
   if let reveal { visible.insert(reveal) }
   if reveal == nil { workspaceLayoutPending=false } // This snapshot includes prior workspace events.
   let slots=barSlots()
   // Remember an app before hiding its only discoverable native button.
   rememberMenuApps(slots)
   let known=Set(placement.names.keys).union(slots.map(\.bundle))
   let aliases=menuPreferenceAliases(NSWorkspace.shared.runningApplications)
   visibilityQueue.async {
    do {
     let plan=try self.menuSwitches.applyVisible(visible,known:known,aliases:aliases)
     DispatchQueue.main.async {
      self.verifyMenuBarUpdate(plan:plan,wakeToken:wakeToken) { result in
       if let token=wakeToken,!self.wakeRecovery.accepts(token) { completion(false); return }
       let ok=result == .verified
       if !ok { self.pauseAfterVisibilityFailure(missingButton:result == .missingButton && wakeToken == nil) }
       completion(ok)
      }
     }
    } catch {
     var restoreFailure:Error?
     do { try self.menuSwitches.restore() } catch { restoreFailure=error }
     DispatchQueue.main.async {
      self.logRecovery(.preferenceWriteFailed,token:wakeToken ?? 0)
      if restoreFailure != nil { self.logRecovery(.restorationFailed,token:wakeToken ?? 0) }
      self.menuDataReadable=false
      self.menuDataAccess=MenuDataAccess.failure(error)
      self.recoveryBlocked=true
      self.visibilityMessage=restoreFailure.map(recoveryExplanation) ?? "Menu bar settings could not be updated. Your original settings were restored. Choose Retry to try again."
      completion(false)
     }
    }
   }
   return
  }
  if hiddenBundles.isEmpty { STRestoreVisibility(); completion(true); return }
  let started=STSetVisibleBundles(allowedBundles(reveal:reveal)) { error in
   if let error,(error as NSError).code != NSUserCancelledError { self.visibilityMessage="Visibility could not be updated. Your icons have been restored."; NSLog("Visibility failure: %@",error.localizedDescription); STRestoreVisibility() }
   completion(error == nil)
  }
  if !started { visibilityMessage="This macOS version does not support hiding."; STRestoreVisibility(); completion(false) }
 }
 enum Verification { case verified, missingButton, failed }
 func verifyMenuBarUpdate(plan:MenuLayoutPlan,wakeToken:Int?=nil,completion:@escaping(Verification)->Void) {
  let own=Bundle.main.bundleIdentifier ?? "io.sidetray.prototype"
  // The actual menu action waits for its own live button. A saved preference
  // cannot make another running app provide a status item on demand.
  var deadline=Date().addingTimeInterval(2)
  var refreshed=false
  func poll() {
   if let token=wakeToken,!self.wakeRecovery.accepts(token) { completion(.failed); return }
   guard !self.suspended,AXIsProcessTrusted() else { completion(.failed); return }
   let slots=barSlots(); let present=Set(slots.map(\.bundle))
   let result=plan.verify(present:present,own:own)
   let settled=Date() >= deadline
   // An already isolated icon must not impose the full settling delay on
   // every unrelated menu click. Explicit Retry clears the exception.
   let isolated=result.isLocal && result.unhidden.isSubset(of:self.unhiddenApps)
   if result == .ready || isolated || (settled && result.isLocal) {
    self.sharedVisible=plan.sharedVisible
    self.discovery.observePinned(present.intersection(self.effectiveVisible))
    self.unhiddenApps=result.unhidden
    self.logRecovery(result.isLocal ? .partialLayout : .visibilityVerified,token:wakeToken ?? 0,
                     metrics:[.slots:slots.count,.unexpectedVisible:result.unhidden.count])
    completion(.verified); return
   }
   if !settled { DispatchQueue.main.asyncAfter(deadline:.now()+0.15,execute:poll); return }
   // Only wider failures can warrant a bounded refresh. Missing app icons
   // never justify restarting the system service.
   self.logRecovery(.visibilityVerificationFailed,token:wakeToken ?? 0,metrics:[.slots:slots.count,.missingShown:present.contains(own) ? 0:1,.unexpectedVisible:result.unhidden.count])
   let popupOpen=self.externalMenuOpen
   if !refreshed,!self.wakeRecovery.isActive,!self.openingMenu,self.activeMenuBundle == nil,!self.ordering.isMoving,
      NSEvent.pressedMouseButtons == 0,!popupOpen,present.contains(own),
      self.lastMenuBarRefresh.map({ Date().timeIntervalSince($0)>=60 }) ?? true,
      let agent=NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.MenuBarAgent").first,
      agent.bundleURL?.path == "/System/Library/CoreServices/MenuBarAgent.app",agent.processIdentifier>1 {
    refreshed=true; self.lastMenuBarRefresh=Date()
    guard kill(agent.processIdentifier,SIGTERM) == 0 else { completion(.failed); return }
    self.visibilityMessage="Refreshing the menu bar…"
    deadline=Date().addingTimeInterval(3)
    DispatchQueue.main.asyncAfter(deadline:.now()+0.2,execute:poll)
   } else { completion(present.contains(own) ? .failed : .missingButton) }
  }
  poll()
 }
 func pauseAfterVisibilityFailure(missingButton:Bool=false) {
  // Sleep and permission loss are handled by their own automatic recovery.
  guard !suspended,controlAccessGranted else { restoreVisibility(); return }
  logRecovery(.paused)
  visibilityPaused=true // Set before restoration or queued transactions can run.
  restoreVisibility()
  if missingButton { waitForMenuReturn() }
  visibilityMessage="SideTray paused after the menu bar did not update. Original icon settings are being restored. Choose Retry to try again."
  refreshSettingsUI()
 }
 func restoreVisibility() {
  guard menuManagementSupported else { return }
  #if SIDETRAY_UX_FIXTURE
  if let restore=fixtureRestoreVisibility { restore(); return }
  #endif
  STRestoreVisibility()
  guard useMenuSwitches else { return }
  // Serialize recovery after previously queued writes. The suspended/trust
  // guards prevent new writes while sleep or permission loss is being handled.
  visibilityQueue.async {
   do { try self.menuSwitches.restore() }
   catch {
    DispatchQueue.main.async {
     self.recoveryBlocked=true
     self.visibilityMessage=recoveryExplanation(error)
    }
   }
  }
 }
 func arrangeControl() {
  controlArrangementPending=true
  scheduleControlArrangement()
 }
 var canArrangeControl:Bool {
  canManageVisibility && !suspended && !terminating && !openingMenu && activeMenuBundle == nil &&
  !statusMenuOpen && panel?.isVisible != true && settings?.isVisible != true &&
  !ordering.isMoving && !visibilityPipeline.isBusy && !placementBusy && !checkingPermissions && !wakeMouseDown && !externalMenuOpen
 }
 func scheduleControlArrangement() {
  guard controlArrangementPending,!controlArrangementScheduled,canArrangeControl else { return }
  controlArrangementScheduled=true
  let work:()->Void = { [weak self] in
   guard let self else { return }
   self.controlArrangementScheduled=false
   // Recheck after the delay: a click may have opened the tray in the meantime.
   guard self.controlArrangementPending,self.canArrangeControl else { return }
   self.controlArrangementPending=false
   let finished:(Bool)->Void = { ok in
    if !ok { self.visibilityMessage="SideTray’s button could not be positioned. If the menu bar is full, uncheck an app above." }
    else if self.visibilityMessage.hasPrefix("SideTray’s button could not") { self.visibilityMessage="" }
    self.flushPendingTrayOpen()
   }
   #if SIDETRAY_UX_FIXTURE
   if let arrange=self.fixtureArrangeControl { arrange(finished); return }
   #endif
   self.ordering.arrange(visible:self.effectiveVisible,completion:finished)
  }
  #if SIDETRAY_UX_FIXTURE
  if let schedule=fixtureScheduleArrangement { schedule(work); return }
  #endif
  DispatchQueue.main.asyncAfter(deadline:.now()+0.4,execute:work)
 }
}
