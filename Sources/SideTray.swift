import AppKit
import ApplicationServices
import ServiceManagement
import Darwin

final class Controller: NSObject, NSApplicationDelegate {
 // Our own artwork is already in the bundle. Settings and the drag source
 // should never wait for the system icon service to look up this process.
 static let bundledIcon=Bundle.main.url(forResource:"SideTray",withExtension:"icns").flatMap { NSImage(contentsOf:$0) }
 var status: NSStatusItem!
 var panel: TrayPanel!
 var displayRevision=0
 var trayAnchor:CGRect?
 var trayDisplay:CGDirectDisplayID?
 var current=[Entry]()
 var monitor: Any?
 var localMonitor: Any?
 var settings: NSWindow?
 let updates=Updates()
 lazy var updateReminder=UpdateReminder(
  candidate:{ [weak self] in
   guard let self,!self.terminating,self.updates.supportedInstallation,self.updates.automatic,
         !self.updates.busy,!self.updates.installing else { return nil }
   return self.updates.candidate
  },
  canInterrupt:{ [weak self] in self?.canPresentUpdate == true },
  present:{ UpdatePrompt($0).run() },
  install:{ [weak self] in self?.installApprovedUpdate($0) }
 )
 #if SIDETRAY_UX_FIXTURE && !SIDETRAY_PERMISSION_JOURNEY
 let placement:PlacementStore = {
  let domain="io.sidetray.test.layout"
  let defaults=UserDefaults(suiteName:domain)!
  defaults.removePersistentDomain(forName:domain)
  return PlacementStore(defaults:defaults)
 }()
 var fixtureAppIcons=[String:String]()
 #else
 let placement=PlacementStore()
 #endif
 let discovery=DiscoveryPolicy()
 var workspaceRefresh:DispatchWorkItem?
 var workspaceLayoutPending=false
 var lateDiscovery:DispatchWorkItem?
 var setupPending=SetupProgress.needsSetup()
 var permissionRecovery=PermissionRecovery()
 var settingsUI:SettingsUI?
 var checkingPermissions=false
 var permissionCheckRequested=false
 var trayErrorBundle:String?
 var visibilityMessage="" { didSet { settingsUI?.updateMessage() } }
 var pendingTrayOpen=false
 var controlArrangementPending=false
 var controlArrangementScheduled=false
 var statusMenuOpen=false
 var openingMenu=false
 var listBundles=[String]()
 var placementBusy=false
 var discoveringApps=false
 let shortcut=TrayShortcut()
 let activation=MenuActivation()
 let ordering=MenuBarOrdering()
 let menuSwitches=MenuSwitches()
 let visibilityPipeline=VisibilityPipeline()
 let visibilityQueue=DispatchQueue(label:"io.sidetray.menu-settings",qos:.userInitiated)
 var useMenuSwitches=true
 var menuDataReadable=false
 var menuDataAccess:MenuDataAccess = .checking
 var startupRecoveryComplete=false
 var recoveryBlocked=false
 var visibilityPaused=false
 var sharedVisible=Set<String>()
 var unhiddenApps=Set<String>()
 var effectiveVisible:Set<String> { placement.visible.union(sharedVisible) }
 var wakeRecovery=WakeRecovery()
 var awaitingMenuReturn=false
 var nextReturnProbe:TimeInterval=0
 var returnMisses=0
 var setupReadiness=WakeRecovery(delays:[0.3,2,5])
 var setupPermissionsWereReady=false
 var terminating=false
 var recoveryWatcher:Process?
 var lastMenuBarRefresh:Date?
 var observers=[(NotificationCenter,NSObjectProtocol)]()
 var permissionTimer:Timer?
 var trusted=false
 var suspended=false
 var activeMenuBundle:String?
 var menuWatcher:Timer?
 var settingsTab="apps"
 var hiddenBundles:Set<String> {
  Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
   .union(placement.names.keys)
   .subtracting(placement.visible)
   .filter { !$0.hasPrefix("com.apple.") && $0 != Bundle.main.bundleIdentifier }
 }
 #if SIDETRAY_UX_FIXTURE
 // Test snapshots never grant OS access or run native visibility operations.
 var fixtureMouseDown=false
 var fixtureReconcileLayout:(()->Void)?
 var fixtureWakeAttempt:((Int,@escaping(Bool)->Void)->Void)?
 var fixtureRestoreVisibility:(()->Void)?
 var fixtureReadinessCheck:((@escaping()->Void)->Void)?
 var fixtureInitialLayout:((@escaping(Bool)->Void)->Void)?
 var fixtureShowTray:(()->Void)?
 var fixtureArrangeControl:((@escaping(Bool)->Void)->Void)?
 var fixtureScheduleArrangement:((@escaping()->Void)->Void)?
 var fixtureExternalMenuOpen:Bool?
 var fixtureOpenSettings:((String)->Void)?
 var fixtureCheckPermissions:(()->Void)?
 var fixtureOSMajor:Int?
 var fixtureControlAccess:Bool?
 var fixtureInstalled:Bool?
 var fixtureHelperRunning:Bool?
 var fixtureResumeVisibility:((@escaping(Bool)->Void)->Void)?
 #endif
 var controlAccessGranted:Bool {
  #if SIDETRAY_UX_FIXTURE
  if let value=fixtureControlAccess { return value }
  #endif
  #if SIDETRAY_UX_FIXTURE && !SIDETRAY_PERMISSION_JOURNEY
  return false
  #else
  return AXIsProcessTrusted()
  #endif
 }
 var isInstalled:Bool {
  #if SIDETRAY_UX_FIXTURE
  if let value=fixtureInstalled { return value }
  #endif
  return Bundle.main.bundleURL.resolvingSymlinksInPath().path.hasPrefix("/Applications/")
 }
 var recoveryHelperRunning:Bool {
  #if SIDETRAY_UX_FIXTURE
  if let value=fixtureHelperRunning { return value }
  #endif
  return recoveryWatcher?.isRunning == true
 }
 #if SIDETRAY_UX_FIXTURE
 var fixtureInstall:((UpdateCandidate)->Void)?
 var fixtureMenuPresent:Bool?
 var fixtureRecoveryEvent:((RecoveryDiagnostics.Event)->Void)?
 #endif
 private lazy var recoveryLog=RecoveryDiagnostics(directory:MenuSwitches.supportDirectory.appendingPathComponent("Diagnostics"))
 func logRecovery(_ event:RecoveryDiagnostics.Event,token:Int?=nil,metrics:[RecoveryDiagnostics.Metric:Int]=[:]) {
  #if SIDETRAY_UX_FIXTURE
  fixtureRecoveryEvent?(event) // Presentation fixtures never write production diagnostics.
  #else
  var values=metrics; values[.deferrals]=wakeRecovery.deferrals
  recoveryLog.record(event,attempt:wakeRecovery.attempts,token:token ?? wakeRecovery.diagnosticCycle,metrics:values)
  #endif
 }
 var menuManagementSupported:Bool {
  #if SIDETRAY_UX_FIXTURE
  if let major=fixtureOSMajor { return PlatformCompatibility.backend(for:major) != nil }
  #endif
  return PlatformCompatibility.currentBackend != nil
 }
 var accessReady:Bool { menuManagementSupported && controlAccessGranted && isInstalled && menuDataReadable && startupRecoveryComplete && !recoveryBlocked && recoveryHelperRunning }
 var canManageVisibility:Bool { accessReady && !visibilityPaused && !wakeRecovery.isActive && !setupPending && !permissionRecovery.isActive }
 func observeUpdates() {
  updates.changed={ [weak self] in
   guard let self else { return }
   self.settingsUI?.updateUpdates()
   self.status?.button?.toolTip=self.updateToolTip
   self.updateReminder.refresh()
  }
 }
 func applicationDidFinishLaunching(_ notification: Notification) {
  if let icon=Self.bundledIcon {
   NSApp.applicationIconImage=icon
  }
  observeUpdates()
  #if !SIDETRAY_FIRST_RUN_TEST
  updates.start()
  #endif
  trusted=controlAccessGranted
  if let issue=menuSwitches.recoveryIssue { visibilityMessage=issue }
  if !UserDefaults.standard.bool(forKey:"didRemoveExperimentalPosition") {
   UserDefaults.standard.removeObject(forKey:"NSStatusItem Preferred Position SideTray.StatusItem")
   UserDefaults.standard.set(true,forKey:"didRemoveExperimentalPosition")
  }
  status=NSStatusBar.system.statusItem(withLength:28)
  status.autosaveName="SideTray.StatusItem"
  status.isVisible=true
  // A text ellipsis follows a font baseline and sits above the menu-row center.
  // Use a symmetric template canvas so AppKit centers the dots as an icon.
  let dots=NSImage(size:NSSize(width:18,height:18),flipped:false) { _ in
   NSColor.black.setFill()
   for x:CGFloat in [3,9,15] { NSBezierPath(ovalIn:NSRect(x:x-1.5,y:7.5,width:3,height:3)).fill() }
   return true
  }
  dots.isTemplate=true
  status.button?.title=""
  status.button?.image=dots
  status.button?.imagePosition = .imageOnly
  status.button?.imageScaling = .scaleNone
  status.button?.setAccessibilityLabel("SideTray")
  status.button?.toolTip=updateToolTip
  status.button?.sendAction(on:[.leftMouseUp,.rightMouseUp])
  status.button?.target=self; status.button?.action=#selector(statusClicked)
  panel=TrayPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
  panel.level = .popUpMenu; panel.isOpaque=false; panel.backgroundColor = .clear
  panel.hasShadow=true; panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary]
  localMonitor=NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown,.keyDown]) { [weak self] event in
   guard let self else { return event }
   if event.type == .keyDown,let recorder=event.window?.firstResponder as? ShortcutRecorder,recorder.recording { return event }
   if event.type == .keyDown && event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "," { self.showSettings(); return nil }
   if event.type == .keyDown && event.window === self.panel && self.panel.handleKey(event) { return nil }
   if event.type == .keyDown && event.keyCode == 53 && self.activeMenuBundle != nil { self.closeActiveMenu(); return nil }
   if (self.panel.isVisible || self.pendingTrayOpen) && event.type == .keyDown && event.keyCode == 53 { self.dismissTray(); return nil }
   if event.type != .keyDown && event.window !== self.panel && event.window !== self.status.button?.window { self.dismissTray() }
   return event
  }
  installGlobalMonitor()
  installAppMenu()
  shortcut.action={ [weak self] in
   self?.toggle()
  }
  registerShortcut()
  installLifecycle()
  #if SIDETRAY_FIRST_RUN_TEST
  Timer.scheduledTimer(withTimeInterval:1,repeats:true) { [weak self] _ in
   guard let self else { return }
   let evidence:[String:Any] = ["pid":ProcessInfo.processInfo.processIdentifier,"setupPending":self.setupPending,
    "setupComplete":UserDefaults.standard.bool(forKey:"setupComplete"),"controlGranted":self.controlAccessGranted,
    "dataGranted":self.menuDataReadable,"helperRunning":self.recoveryHelperRunning,"helperPID":self.recoveryWatcher?.processIdentifier ?? 0,
    "accessReady":self.accessReady,"paused":self.visibilityPaused,"message":self.visibilityMessage,"title":self.settings?.title ?? "",
    "checkedAt":ISO8601DateFormatter().string(from:Date())]
   let dir=FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("io.sidetray.test.firstrun")
   try? FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
   if let data=try? JSONSerialization.data(withJSONObject:evidence,options:.sortedKeys) { try? data.write(to:dir.appendingPathComponent("status.json"),options:.atomic) }
  }
  #endif
  if setupPending { probeSetupPermissions() } else { checkMenuDataAccess() }
  if setupPending || !isInstalled { showSettings(destination:"permissions") }
  else { updatePermissionRecovery() }
 }
 @objc func changeVisibility(_ sender:NSButton) {
  guard accessReady,!visibilityPaused,!wakeRecovery.isActive,!placementBusy,!openingMenu,listBundles.indices.contains(sender.tag) else { refreshSettingsUI(); return }
  let bundle=listBundles[sender.tag]
  placementBusy=true
  let previous=placement.visible
  var next=previous
  if sender.state == .on { next.insert(bundle) } else { next.remove(bundle) }
  placement.commit(next)
  if setupPending { placementBusy=false; refreshSettingsUI(); return }
  visibilityMessage="Updating app placement…"; refreshSettingsUI()
  applyVisibility { ok in
   self.placementBusy=false
   if !ok { self.placement.commit(previous) }
   else { self.visibilityMessage=""; self.arrangeControl() }
   self.refreshSettingsUI(); self.settingsUI?.restoreFocus(bundle)
  }
 }
 @objc func openSettingsAction() { showSettings() }
 func registerShortcut() {
  _ = shortcut.register(ShortcutChoice.load())
  settingsUI?.updateShortcut()
 }
 @objc func checkUpdates() { showSettings(destination:"general"); updates.check() }
 var updateToolTip:String {
  if updates.installing { return "SideTray — installing update" }
  return updates.candidate == nil ? "SideTray — click to open, right-click for options" : "SideTray — update ready, right-click to install"
 }
 @objc func installFromMenu(_ sender:NSMenuItem) {
  guard let approved=sender.representedObject as? UpdateCandidate else { return }
  installApprovedUpdate(approved)
 }
 func installApprovedUpdate(_ approved:UpdateCandidate) {
  guard updates.candidate == approved,!updates.busy,!updates.installing else { return }
  #if SIDETRAY_UX_FIXTURE
  fixtureInstall?(approved)
  #else
  updates.install()
  #endif
 }
 func commandMenu() -> NSMenu {
  let menu=NSMenu()
  menu.delegate=self
  menuNeedsUpdate(menu)
  return menu
 }
 func installAppMenu() {
  let main=NSMenu(); let item=NSMenuItem(); item.submenu=commandMenu(); main.addItem(item); NSApp.mainMenu=main
 }
 func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool) -> Bool { showSettings(); return true }
 @objc func openStrip() { toggle() }
 @objc func refreshSettings() { discovery.invalidate(); refreshSettingsUI() }
 @objc func changeLogin(_ sender:NSButton) {
  do {
   if sender.state == .on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
   if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
  } catch {
   let alert=NSAlert(); alert.messageText="Launch at login could not be changed"; alert.informativeText=error.localizedDescription; alert.runModal()
  }
  refreshSettingsUI()
 }
}
extension Controller:NSMenuDelegate {
 // The app menu persists across downloads. Refresh it on opening, just
 // like the menu created by a right-click on the status item.
 func menuNeedsUpdate(_ menu:NSMenu) {
  menu.removeAllItems()
  menu.addItem(withTitle:"Settings…",action:#selector(openSettingsAction),keyEquivalent:",").target=self
  if let candidate=updates.candidate {
   menu.addItem(withTitle:"Update Details…",action:#selector(checkUpdates),keyEquivalent:"").target=self
   if !updates.busy && !updates.installing {
    let install=menu.addItem(withTitle:"Install and Relaunch",action:#selector(installFromMenu(_:)),keyEquivalent:"")
    install.target=self
    install.representedObject=candidate
   }
  } else {
   menu.addItem(withTitle:"Check for Updates…",action:#selector(checkUpdates),keyEquivalent:"").target=self
  }
  menu.addItem(withTitle:"About SideTray",action:#selector(openAbout),keyEquivalent:"").target=self
  menu.addItem(.separator())
  menu.addItem(withTitle:"Quit SideTray",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q").target=NSApp
 }
}

#if !SIDETRAY_UX_FIXTURE
@main struct SideTrayApp {
 static func main() {
  if let index=CommandLine.arguments.firstIndex(of:"--watch-visibility"),CommandLine.arguments.indices.contains(index+1),let pid=Int32(CommandLine.arguments[index+1]),pid>1 {
   exit(MenuSwitches.watchExit(of:pid) ? EXIT_SUCCESS : EXIT_FAILURE)
  }
  if CommandLine.arguments.contains("--diagnostics") {
   print("bundle=\(Bundle.main.bundleIdentifier ?? "unavailable")")
   print("trusted=\(AXIsProcessTrusted())")
   print("nativeBackend=\(NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.MenuBarAgent").isEmpty ? "unavailable" : "present")")
   return
  }
  let app=NSApplication.shared
  guard let ownership=SideTrayInstanceLock(directory:MenuSwitches.supportDirectory,wait:5) else {
   let alert=NSAlert(); alert.messageText="SideTray is already running or finishing recovery"
   alert.informativeText="Wait a moment, then open the installed copy again."; alert.runModal(); return
  }
  let controller=Controller()
  app.setActivationPolicy(.accessory); app.delegate=controller
  withExtendedLifetime(ownership) { app.run() }
 }
}

#endif
