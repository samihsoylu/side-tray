import AppKit
import ApplicationServices

/// One timer only while a verified update is waiting. The deadline is global,
/// so a relaunch or replacement download cannot interrupt the user twice.
final class UpdateReminder {
 static let interval:TimeInterval=24*60*60
 private let key="SideTrayNextUpdateReminder"
 private let defaults:UserDefaults
 private let now:()->Date
 private let candidate:()->UpdateCandidate?
 private let canInterrupt:()->Bool
 private let present:(UpdateCandidate)->Bool
 private let install:(UpdateCandidate)->Void
 private var timer:Timer?
 #if SIDETRAY_UX_FIXTURE
 var scheduled:Bool { timer?.isValid == true }
 #endif
 private(set) var presenting=false

 init(defaults:UserDefaults = .standard, now:@escaping ()->Date=Date.init,
      candidate:@escaping ()->UpdateCandidate?, canInterrupt:@escaping ()->Bool,
      present:@escaping (UpdateCandidate)->Bool, install:@escaping (UpdateCandidate)->Void) {
  self.defaults=defaults; self.now=now; self.candidate=candidate
  self.canInterrupt=canInterrupt; self.present=present; self.install=install
 }
 deinit { timer?.invalidate() }

 private var remaining:TimeInterval {
  (defaults.object(forKey:key) as? Date)?.timeIntervalSince(now()) ?? 0
 }
 func refresh(minimumDelay:TimeInterval=5) {
  timer?.invalidate(); timer=nil
  guard !presenting,candidate() != nil else { return }
  // Always leave the updater callback and let launch or wake settle first.
  timer=Timer.scheduledTimer(withTimeInterval:max(minimumDelay,remaining),repeats:false) { [weak self] _ in
   self?.check()
  }
 }
 func check() {
  timer?.invalidate(); timer=nil
  guard !presenting,let ready=candidate() else { return }
  guard remaining <= 0 else { refresh(); return }
  guard canInterrupt() else { refresh(minimumDelay:30); return }
  guard candidate() == ready else { refresh(); return }
  presenting=true
  // Record before entering the nested AppKit run loop, even if the app quits.
  defaults.set(now().addingTimeInterval(Self.interval),forKey:key)
  let approved=present(ready)
  presenting=false
  if !approved {
   defaults.set(now().addingTimeInterval(Self.interval),forKey:key)
  } else if candidate() == ready {
   install(ready)
  }
  refresh()
 }
}

struct UpdatePrompt {
 let title:String
 let notes:String
 init(_ update:UpdateCandidate) {
  title="SideTray \(update.version) is ready to install"
  notes=update.summary ?? "SideTray will quit briefly and reopen with your saved settings."
 }
 func makeAlert() -> NSAlert {
  let alert=NSAlert()
  alert.alertStyle = .informational
  alert.icon=Controller.bundledIcon
  alert.messageText=title
  alert.informativeText=notes
  // The dialog may appear while the user is typing in another app.
  let later=alert.addButton(withTitle:"Remind Me Later")
  later.keyEquivalent="\r"
  let install=alert.addButton(withTitle:"Install and Relaunch")
  install.keyEquivalent=""
  return alert
 }
 func run() -> Bool {
  let alert=makeAlert()
  let previous=NSWorkspace.shared.frontmostApplication
  let monitor=NSEvent.addLocalMonitorForEvents(matching:.keyDown) { event in
   if NSApp.modalWindow === alert.window && [36,53,76].contains(event.keyCode) {
    NSApp.abortModal()
    return nil
   }
   return event
  }
  defer { if let monitor { NSEvent.removeMonitor(monitor) } }
  NSApp.activate(ignoringOtherApps:true)
  let approved=alert.runModal() == .alertSecondButtonReturn
  if !approved,NSApp.isActive,let previous,previous.processIdentifier != getpid() {
   previous.activate(options:[])
  }
  return approved
 }
}

extension Controller {
 var canPresentUpdate:Bool {
  guard !setupPending,!suspended,!terminating,!wakeRecovery.isActive,!checkingPermissions,
        !openingMenu,!statusMenuOpen,!pendingTrayOpen,activeMenuBundle == nil,
        panel?.isVisible != true,settingsUI?.recorder.recording != true,
        !placementBusy,!ordering.isMoving,!wakeMouseDown,NSApp.modalWindow == nil,
        !(permissionRecovery.isActive && settings?.isVisible == true && settingsTab == "permissions"),
        !externalMenuOpen else { return false }
  #if SIDETRAY_UX_FIXTURE
  return true
  #else
  return !UpdatePresentationContext.isBusy()
  #endif
 }
}

enum UpdatePresentationContext {
 // Inspect only system status items. The sharing indicator is a best-effort
 // signal. No screen pixels, event history or app/window titles are needed.
 static func sharingIndicator(_ value:String) -> Bool {
  let text=value.lowercased().filter { $0.isLetter }
  return ["screensharing","screenshare","sharingscreen","sharingyourscreen",
          "screenrecording","videoconference","stopsharing","schermdeling",
          "schermdelen","schermopname"].contains { text.contains($0) }
 }

 static func isPresentation(_ options:NSApplication.PresentationOptions) -> Bool {
  !options.intersection([.fullScreen,.hideMenuBar,.disableProcessSwitching]).isEmpty
 }
 static func isBusy() -> Bool {
  guard !isPresentation(NSApp.currentSystemPresentationOptions),
        let session=CGSessionCopyCurrentDictionary() as? [String:Any],
        session[kCGSessionOnConsoleKey as String] as? Bool == true,
        session["CGSSessionScreenIsLocked"] as? Bool != true,
        let front=NSWorkspace.shared.frontmostApplication,front.bundleIdentifier != "com.apple.loginwindow",
        !NSScreen.screens.isEmpty,CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return true }
  guard AXIsProcessTrusted() else { return false }
  let root=AXUIElementCreateApplication(front.processIdentifier)
  AXUIElementSetMessagingTimeout(root,0.1)
  if let focused=attribute(root,kAXFocusedWindowAttribute),CFGetTypeID(focused)==AXUIElementGetTypeID(),
     attribute(focused as! AXUIElement,"AXFullScreen") as? Bool == true { return true }

  let system:Set<String>=["com.apple.controlcenter","com.apple.systemuiserver"]
  var indicators=[AXUIElement]()
  for id in system {
   for app in NSRunningApplication.runningApplications(withBundleIdentifier:id) {
    let source=AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(source,0.1)
    if let extras=attribute(source,kAXExtrasMenuBarAttribute),CFGetTypeID(extras)==AXUIElementGetTypeID() {
     indicators += children(extras as! AXUIElement)
    }
   }
  }
  if PlatformCompatibility.currentBackend == .controlCenter27 {
   indicators += barSlots().filter { system.contains($0.bundle.lowercased()) }.map(\.element)
  }
  for item in indicators {
   for key in [kAXIdentifierAttribute,kAXDescriptionAttribute,kAXTitleAttribute] {
    if let label=attribute(item,key) as? String,sharingIndicator(label) { return true }
   }
  }
  return false
 }
}
