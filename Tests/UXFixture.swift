import AppKit
import ApplicationServices
import Darwin

private struct FixtureFailure: Error { let message: String }
private func check(_ condition: @autoclosure () -> Bool, _ message: String = "Check failed", line: UInt = #line) throws {
 if !condition() { throw FixtureFailure(message: "line \(line): \(message)") }
}

// Only render explicitly selected fixture views. Never capture the desktop.
private func renderPreview(_ view:NSView, name:String) throws {
 guard let directory=ProcessInfo.processInfo.environment["SIDETRAY_PREVIEWS"] else { return }
 let url=URL(fileURLWithPath:directory,isDirectory:true)
 try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
 view.layoutSubtreeIfNeeded()
 view.window?.displayIfNeeded()
 guard let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds) else {
  throw FixtureFailure(message:"Could not render "+name)
 }
 view.cacheDisplay(in:view.bounds,to:rep)
 guard let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:rep.pixelsWide,pixelsHigh:rep.pixelsHigh,
  bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),
  let context=NSGraphicsContext(bitmapImageRep:bitmap) else { throw FixtureFailure(message:"No preview context") }
 let bounds=NSRect(x:0,y:0,width:rep.pixelsWide,height:rep.pixelsHigh)
 NSGraphicsContext.saveGraphicsState()
 NSGraphicsContext.current=context
 view.effectiveAppearance.performAsCurrentDrawingAppearance {
  NSColor.windowBackgroundColor.setFill()
  bounds.fill()
  _ = rep.draw(in:bounds,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:false,hints:nil)
 }
 NSGraphicsContext.restoreGraphicsState()
 guard let png=bitmap.representation(using:.png,properties:[:]) else {
  throw FixtureFailure(message:"Could not encode "+name)
 }
 try png.write(to:url.appendingPathComponent(name+".png"))
}

private final class PermissionDragTarget:NSView {
 let result=NSTextField(labelWithString:"Drop the app icon here")
 override init(frame:NSRect) {
  super.init(frame:frame); registerForDraggedTypes([.fileURL])
  wantsLayer=true; layer?.backgroundColor=NSColor.controlBackgroundColor.cgColor
  result.frame=NSRect(x:12,y:45,width:280,height:24); addSubview(result)
 }
 required init?(coder:NSCoder) { fatalError("init(coder:) is unused") }
 override func draggingEntered(_ sender:NSDraggingInfo)->NSDragOperation { .copy }
 override func performDragOperation(_ sender:NSDraggingInfo)->Bool {
  let urls=sender.draggingPasteboard.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL]
  let valid=urls == [Bundle.main.bundleURL]
  result.stringValue=valid ? "PASS: exact current app URL received" : "FAIL: incorrect drag payload"
  return valid
 }
}

// Isolated bundle/preferences; never starts Controller's lifecycle, status item,
// permission requests, recovery watcher or native visibility mutations.
final class UXFixture:NSObject {
 let owner=Controller()
 var controls:NSWindow!
 var dragWindow:NSWindow?
 override init() {
  super.init()
  owner.fixtureOSMajor=27 // Controller regression cases model the supported backend on any host.
  owner.setupPending=true
  owner.panel=TrayPanel(contentRect:NSRect(x:850,y:650,width:330,height:33),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
  controls=NSWindow(contentRect:NSRect(x:100,y:200,width:240,height:260),styleMask:[.titled,.closable],backing:.buffered,defer:false)
  controls.title="SideTray UX Test"
  let stack=NSStackView(); stack.orientation = .vertical; stack.spacing=12
  for (title,action) in [("Show Setup",#selector(setup)),("Show Access Recovery",#selector(accessRecovery)),("Show Failure",#selector(failure)),("Show Empty State",#selector(empty)),("Show Overflow",#selector(overflow)),("Test Permission Drag",#selector(testPermissionDrag)),("Quit Fixture",#selector(quit))] {
   stack.addArrangedSubview(NSButton(title:title,target:self,action:action))
  }
  stack.frame=NSRect(x:10,y:10,width:220,height:240); controls.contentView=stack
 }
 @objc func testPermissionDrag() {
  let window=NSWindow(contentRect:NSRect(x:100,y:200,width:500,height:180),styleMask:[.titled,.closable],backing:.buffered,defer:false)
  window.title="SideTray Permission Drag Test"; window.isReleasedWhenClosed=false
  let icon=PermissionAppIcon(frame:NSRect(x:30,y:60,width:64,height:64))
  icon.image=Controller.bundledIcon; icon.imageScaling = .scaleProportionallyDown
  window.contentView?.addSubview(icon)
  window.contentView?.addSubview(PermissionDragTarget(frame:NSRect(x:155,y:30,width:320,height:120)))
  dragWindow=window; window.makeKeyAndOrderFront(nil)
 }
 @objc func setup() { owner.setupPending=true; owner.permissionRecovery=PermissionRecovery(); owner.fixtureInstalled=true; owner.fixtureControlAccess=false; owner.menuDataAccess = .permissionRequired; owner.showSettings(destination:"permissions") }
 @objc func accessRecovery() {
  owner.setupPending=false; owner.fixtureInstalled=true; owner.fixtureControlAccess=false
  owner.menuDataReadable=false; owner.menuDataAccess = .permissionRequired
  owner.permissionRecovery=PermissionRecovery()
  owner.updatePermissionRecovery()
 }
 @objc func failure() { owner.showMenuFailure("test.example") }
 @objc func empty() {
  owner.current=[]; owner.renderTray(frame:NSRect(x:850,y:650,width:330,height:33))
 }
 @objc func overflow() {
  let sample=Entry(app:NSRunningApplication.current,element:AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier),frame:nil)
  owner.current=Array(repeating:sample,count:30)
  owner.renderTray(frame:NSRect(x:850,y:650,width:330,height:33))
  // Sample icons exercise layout only; do not invoke native menus or placement.
  for button in owner.panel.keyboardItems { button.target=nil; button.action=nil; button.menu=nil }
 }
 private var clicks=0
 private var selectedTag:Int?
 @objc func recordSelection(_ button:NSButton) { selectedTag=button.tag }
 @objc func recordClick() { clicks += 1 }
 @objc func quit() { NSApp.terminate(nil) }
 func testUpdateReminder(_ candidate:UpdateCandidate) throws {
  let domain="io.sidetray.test.reminder.\(UUID().uuidString)"
  let defaults=UserDefaults(suiteName:domain)!
  defer { defaults.removePersistentDomain(forName:domain) }
  var clock=Date()
  var waiting:UpdateCandidate?
  var safe=false, enabled=true, approves=false
  var presented=0,installed=0
  var onShow:(()->Void)?
  func makeReminder()->UpdateReminder {
   UpdateReminder(defaults:defaults,now:{ clock },candidate:{ enabled ? waiting : nil },
    canInterrupt:{ safe },present:{ _ in
     presented += 1
     onShow?()
     clock.addTimeInterval(60)
     return approves
    },install:{ _ in installed += 1 })
  }
  var reminder=makeReminder()
  reminder.check()
  waiting=candidate
  reminder.check()
  enabled=false; safe=true
  reminder.check()
  try check(presented == 0,"No candidate, busy presentation or opt-out cannot prompt")
  enabled=true
  onShow={ reminder.check() }
  reminder.refresh(minimumDelay:0.01)
  let deadline=Date().addingTimeInterval(2)
  while presented == 0 && Date()<deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.02)) }
  onShow=nil
  try check(presented == 1 && installed == 0,"A nested callback cannot present twice")
  let newer=try UpdateCandidate(build:"25",version:"0.2.20",url:candidate.url,length:20,
    signature:candidate.signature.base64EncodedString(),repository:Updates.repository)
  waiting=newer
  reminder=makeReminder()
  clock.addTimeInterval(86399)
  reminder.check()
  try check(presented == 1,"Global deadline must survive relaunch and new downloads")
  clock.addTimeInterval(1)
  approves=true
  onShow={ waiting=candidate }
  reminder.check()
  try check(presented == 2 && installed == 0,"Never install a different build after a modal")
  onShow=nil; clock.addTimeInterval(86400)
  reminder.check(); reminder.check()
  try check(presented == 3 && installed == 1,"Only explicit consent installs once")
  try check(UpdatePresentationContext.isPresentation([.fullScreen]))
  try check(!UpdatePresentationContext.isPresentation([.autoHideMenuBar]))
  try check(UpdatePresentationContext.sharingIndicator("com.apple.menuextra.VideoConference"))
  try check(UpdatePresentationContext.sharingIndicator("Screen Sharing"))
  try check(!UpdatePresentationContext.sharingIndicator("Control Center"))
  try check(UpdatePrompt(newer).notes.contains("reopen"))
  print("PASS: verified-candidate gate, presentation deferral, opt-out, nested callbacks, persistent 24-hour limit and stale approval")
  guard ProcessInfo.processInfo.environment["SIDETRAY_HOSTED_RUNNER"] != "macos-26-intel" else {
   print("SKIP: native NSAlert loading on hosted Intel")
   return
  }
  let prompt=UpdatePrompt(candidate)
  let alert=prompt.makeAlert()
  try check(alert.buttons.map(\.title) == ["Remind Me Later","Install and Relaunch"])
  try check(alert.messageText.contains(candidate.version) && alert.informativeText == candidate.summary)
  try check(alert.buttons[0].keyEquivalent == "\r" && alert.buttons[1].keyEquivalent.isEmpty)
  alert.layout()
  try renderPreview(alert.window.contentView!,name:"update-ready")
  // The actual modal loop and input tests run locally in the isolated app.
  guard ProcessInfo.processInfo.environment["SIDETRAY_HOSTED_RUNNER"] == nil else { return }
  for action in ["Remind Me Later","Install and Relaunch","escape","return"] {
   var delivered=false
   let input=Timer(timeInterval:0.15,repeats:false) { _ in
    guard let window=NSApp.modalWindow,let content=window.contentView else { return }
    func controls(_ root:NSView) -> [NSView] { [root]+root.subviews.flatMap { controls($0) } }
    if let button=controls(content).compactMap({$0 as? NSButton}).first(where:{$0.title==action}) {
     delivered=button.visibleRect.height>0 && button.isEnabled
     button.performClick(nil)
    } else if action=="escape" || action=="return" {
     let key=action=="escape" ? "\u{1b}" : "\r"
     let event=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,characters:key,charactersIgnoringModifiers:key,isARepeat:false,keyCode:action=="escape" ? 53:36)!
     delivered=true
     NSApp.postEvent(event,atStart:true)
    }
   }
   let timeout=Timer(timeInterval:3,repeats:false) { _ in delivered=false; NSApp.abortModal() }
   RunLoop.main.add(input,forMode:.modalPanel); RunLoop.main.add(timeout,forMode:.modalPanel)
   let result=prompt.run()
   input.invalidate(); timeout.invalidate()
   try check(delivered && result == (action == "Install and Relaunch"),"Modal input failed: "+action)
  }
  print("PASS: native modal clicks, Return and Escape defer, only Install and Relaunch approves")
 }
 func selfTest() throws {
  // Check real ordering logic against fake AX frames without posting input.
  func slot(_ id:String,_ pid:pid_t,_ x:CGFloat) -> BarSlot {
   BarSlot(bundle:id,pid:pid,frame:CGRect(x:x,y:0,width:28,height:24),element:AXUIElementCreateApplication(pid))
  }
  let separator=slot("tray",1,100)
  func misplaced(_ apps:[BarSlot]) -> String? {
   MenuBarOrdering.misplaced(slots:[separator]+apps,separator:separator,
    display:CGRect(x:0,y:0,width:900,height:600),visible:["tray","pinned","shared"])?.bundle
  }
  try check(misplaced([]) == nil,"Never drag against our own separator")
  try check(misplaced([slot("pinned",2,140)]) == nil,"Leave correct order intact")
  try check(misplaced([slot("pinned",2,65)]) == "pinned","Move before the pinned icon")
  try check(misplaced([slot("pinned",2,65),slot("shared",3,30)]) == "shared","Account for visible helpers")
  try check(misplaced([slot("shared",3,-90)]) == nil,"Stay on the selected screen")
  print("PASS: separator exclusion, correct order, misplaced icon and shared helper")
  let first=TrayShortcut(), second=TrayShortcut()
  defer { first.unregister(); second.unregister(); owner.settings?.orderOut(nil); owner.panel.orderOut(nil) }
  let choice=ShortcutChoice(keyCode:40,modifiers:ShortcutChoice.command|ShortcutChoice.control|ShortcutChoice.shift)
  try check(first.register(choice),"Test combination already occupied")
  try check(!second.register(choice)); try check(second.error != nil)
  first.unregister()
  try check(second.register(choice)); try check(second.error == nil)
  try check(!second.register(nil)); try check(second.error == nil)
  owner.showSettings(destination:"general")
  let original=owner.settings?.contentView
  owner.showSettings(destination:"permissions")
  try check(owner.settingsTab == "permissions")
  owner.refreshSettingsUI()
  try check(owner.settings?.contentView === original)
  func views(_ root:NSView) -> [NSView] { [root]+root.subviews.flatMap { views($0) } }
  func visibleButtons() -> [String] {
   views(owner.settings!.contentView!).compactMap { view in
    guard let button=view as? NSButton,!button.isHiddenOrHasHiddenAncestor else { return nil }
    return button.title
   }
  }
  func visibleText() -> String {
   views(owner.settings!.contentView!).compactMap { view in
    guard let field=view as? NSTextField,!field.isHiddenOrHasHiddenAncestor else { return nil }
    return field.stringValue
   }.joined(separator:"\n")
  }
  owner.fixtureInstalled=true; owner.fixtureControlAccess=true; owner.fixtureHelperRunning=true
  owner.setupPending=false; owner.menuDataReadable=true; owner.menuDataAccess = .available; owner.startupRecoveryComplete=true
  owner.refreshSettingsUI()
  try check(!visibleButtons().contains("Check Permissions") && !visibleButtons().contains("Retry"),"Healthy grants need no repair")
  try renderPreview(owner.settings!.contentView!,name:"permissions-ready")
  func clickButton(_ title:String) throws {
   guard let button=views(owner.settings!.contentView!).compactMap({$0 as? NSButton}).first(where:{$0.title==title && !$0.isHiddenOrHasHiddenAncestor && $0.isEnabled}) else { throw FixtureFailure(message:"No enabled button "+title) }
   try check(button.visibleRect.height>0 && button.visibleRect.width>0,"Button clipped: "+title)
   button.performClick(nil)
  }
  let top=owner.settings!.frame.maxY
  try clickButton("Permission details")
  try check(visibleButtons().contains("Open System Settings…"))
  try renderPreview(owner.settings!.contentView!,name:"permissions-expanded")
  try clickButton("Permission details")
  owner.showSettings(destination:"general")
  try renderPreview(owner.settings!.contentView!,name:"general")
  try check(visibleButtons().contains("Check for Updates…"))
  owner.observeUpdates()
  let originalAuto=UserDefaults.standard.object(forKey:"SideTrayAutomaticUpdateChecks")
  owner.updates.automatic=true; owner.refreshSettingsUI()
  try clickButton("Download updates automatically")
  try check(!owner.updates.automatic && visibleText().contains("manually"))
  try clickButton("Download updates automatically")
  try check(owner.updates.automatic)
  let menu=owner.commandMenu()
  try check(menu.item(withTitle:"Install and Relaunch") == nil)
  var installs=[UpdateCandidate]()
  owner.fixtureInstall={ installs.append($0) }
  let candidate=try UpdateCandidate(build:"24",version:"0.2.19",url:URL(string:"https://github.com/samihsoylu/side-tray/releases/download/test/sample.dmg")!,length:20,signature:Data(repeating:1,count:64).base64EncodedString(),repository:Updates.repository,summary:"• Restore the layout after login.\n• Keep menu bar settings together.")
  try testUpdateReminder(candidate)
  owner.updates.automatic=false
  owner.updates.fixtureUpdate(candidate)
  try check(!owner.updateReminder.scheduled)
  owner.updates.automatic=true
  try check(owner.updateReminder.scheduled)
  owner.fixtureExternalMenuOpen=true; owner.updateReminder.check()
  try check(owner.updateReminder.scheduled && installs.isEmpty)
  owner.fixtureExternalMenuOpen=nil
  owner.updates.automatic=false
  try check(!owner.updateReminder.scheduled)
  if let originalAuto { UserDefaults.standard.set(originalAuto,forKey:"SideTrayAutomaticUpdateChecks") }
  else { UserDefaults.standard.removeObject(forKey:"SideTrayAutomaticUpdateChecks") }
  owner.menuNeedsUpdate(menu)
  try check(installs.isEmpty && menu.item(withTitle:"Update Details…") != nil)
  guard let install=menu.item(withTitle:"Install and Relaunch") else { throw FixtureFailure(message:"Missing quick update") }
  try check(install.keyEquivalent.isEmpty && owner.updateToolTip.contains("right-click"))
  owner.checkUpdates()
  try check(installs.isEmpty && visibleButtons().contains("Install and Relaunch"))
  menu.performActionForItem(at:menu.index(of:install))
  try check(installs == [candidate])
  owner.updates.fixtureUpdate(nil)
  try check(!owner.updateReminder.scheduled)
  owner.installFromMenu(install)
  owner.menuNeedsUpdate(menu); owner.refreshSettingsUI()
  try check(installs.count == 1 && menu.item(withTitle:"Install and Relaunch") == nil)
  owner.fixtureInstall=nil
  print("PASS: optional automatic downloads, quiet update details, explicit menu install and stale item guard")
  owner.settingsUI!.recorder.performClick(nil)
  try check(owner.settingsUI!.recorder.recording)
  owner.showSettings(destination:"apps")
  try check(!owner.settingsUI!.recorder.recording && abs(owner.settings!.frame.maxY-top)<1,"Tab changes cancel recording and preserve the window top")
  let samples=[("Cloud Drive","cloud"),("Focus","moon"),("Mail","envelope"),("Notes","note.text"),("Screen Share","rectangle.on.rectangle"),("Timer","timer")]
  for (index,sample) in samples.enumerated() {
   let id="fixture.sample.\(index)"
   owner.placement.remember(sample.0,for:id)
   owner.fixtureAppIcons[id]=sample.1
  }
  owner.placement.commit(["fixture.sample.1","fixture.sample.4"])
  owner.refreshSettingsUI()
  try renderPreview(owner.settings!.contentView!,name:"apps")
  for index in 0..<18 { owner.placement.remember("Work app \(index)",for:"fixture.long.\(index)") }
  owner.refreshSettingsUI()
  let lastRow=views(owner.settings!.contentView!).compactMap{$0 as? NSButton}.first{$0.title == "Work app 17"}
  try check(lastRow != nil,"Long list must contain its last row")
  owner.settings!.contentView!.layoutSubtreeIfNeeded()
  lastRow!.scrollToVisible(lastRow!.bounds)
  try check(lastRow!.visibleRect.height>0,"Last row must be reachable")
  for index in 0..<18 { owner.placement.forget("fixture.long.\(index)") }
  owner.unhiddenApps=["fixture.sample.0"]; owner.refreshSettingsUI()
  try check(visibleButtons().contains("Restore Layout") && visibleText().contains("One app stayed"),"Partial failure should allow retry")
  try renderPreview(owner.settings!.contentView!,name:"partial-retry")
  try clickButton("Restore Layout")
  try check(owner.unhiddenApps.isEmpty,"Explicit Retry must recheck the isolated icon")

  owner.fixtureHelperRunning=false; owner.recoveryBlocked=true
  owner.preserveInterruptedLayout()
  owner.fixtureHelperRunning=true; owner.recoveryBlocked=false
  var resumes=0
  owner.fixtureResumeVisibility={ done in resumes += 1; done(resumes > 1) }
  for _ in 0..<4 { owner.updatePermissionRecovery() }
  owner.refreshSettingsUI()
  try check(resumes == 0 && !owner.canManageVisibility && visibleButtons().contains("Restore Layout"),"Restarting the helper must retain Retry until the layout is restored")
  owner.permissionRecovery.retry()
  for _ in 0..<4 { owner.updatePermissionRecovery() }
  try check(resumes == 1 && visibleButtons().contains("Restore Layout") && !owner.canManageVisibility,"A failed retry must not loop")
  owner.permissionRecovery.retry(); owner.updatePermissionRecovery()
  try check(resumes == 2 && owner.canManageVisibility && !visibleButtons().contains("Restore Layout"),"Successful resume restores the healthy state")
  owner.fixtureResumeVisibility=nil; owner.permissionRecovery=PermissionRecovery()
  print("PASS: helper restart with unchanged grants preserves Retry and bounds failed resume")
  var restorations=0
  owner.fixtureRestoreVisibility={ restorations += 1 }
  owner.pauseAfterVisibilityFailure()
  try check(restorations == 1 && !owner.canManageVisibility,"Failed visibility must restore once and disable automatic management")
  var rejected=0
  for _ in 0..<20 { owner.applyVisibility { ok in if !ok { rejected += 1 } } }
  owner.updatePermissionRecovery(); owner.refreshSettingsUI()
  try check(rejected == 20 && restorations == 1 && owner.visibilityPaused,"Queued/discovery attempts must not restart a failed layout")
  owner.toggle()
  try check(owner.settingsTab == "apps" && visibleButtons().contains("Restore Layout"))
  try renderPreview(owner.settings!.contentView!,name:"paused")
  owner.settings!.appearance=NSAppearance(named:.darkAqua)
  try renderPreview(owner.settings!.contentView!,name:"paused-dark")
  owner.settings!.appearance=nil
  try check(visibleText().contains("Layout paused") && !visibleText().contains("SideTray is ready"),"Paused UI must not claim readiness or missing permission")
  for index in 0..<6 { owner.placement.forget("fixture.sample.\(index)") }
  owner.visibilityPaused=false; owner.fixtureControlAccess=false
  owner.pauseAfterVisibilityFailure()
  try check(!owner.visibilityPaused && restorations == 2,"Permission loss must retain its own automatic recovery")
  owner.fixtureControlAccess=true; owner.suspended=true
  owner.pauseAfterVisibilityFailure()
  try check(!owner.visibilityPaused && restorations == 3,"Sleep must not latch a visibility failure")
  owner.suspended=false; owner.fixtureRestoreVisibility=nil; owner.menuDataReadable=false
  print("PASS: failed visibility restores once, blocks repeated attempts and shows accurate paused status")
  // Drive real lifecycle handlers with a fake clock; no sleep or native writes.
  var wakeTasks=[()->Void](), wakeDelays=[TimeInterval](), wakeAttempts=0
  owner.wakeRecovery=WakeRecovery(schedule:{ delay,work in wakeDelays.append(delay); wakeTasks.append(work) })
  owner.fixtureInstalled=true; owner.fixtureControlAccess=true; owner.fixtureHelperRunning=true
  owner.menuDataReadable=true; owner.menuDataAccess = .available; owner.setupPending=false
  owner.fixtureRestoreVisibility={ restorations += 1 }
  owner.fixtureWakeAttempt={ _,done in wakeAttempts += 1; self.owner.pauseAfterVisibilityFailure(); done(false) }
  owner.handleSleep(); owner.handleWake(); owner.handleWake()
  try check(wakeTasks.count == 1 && wakeAttempts == 0 && !owner.canManageVisibility,"Wake must settle and coalesce duplicate notifications")
  owner.fixtureControlAccess=false; owner.menuDataAccess = .permissionRequired
  try check(!owner.updatePermissionRecovery() && !owner.permissionRecovery.isActive,"Transient wake access failures must not start onboarding before retries finish")
  owner.fixtureControlAccess=true; owner.menuDataAccess = .available
  var ordinaryResult:Bool?
  owner.applyVisibility { ordinaryResult=$0 }
  try check(ordinaryResult == false,"App-change transactions must not bypass wake delays")
  owner.refreshSettingsUI()
  try check(visibleText().contains("Restoring your menu bar…"),"Wake UI must describe automatic recovery")
  wakeTasks.removeFirst()(); wakeTasks.removeFirst()(); wakeTasks.removeFirst()()
  try check(wakeAttempts == 3 && wakeTasks.isEmpty && owner.visibilityPaused && !owner.canManageVisibility,"Exhaustion must preserve the anti-flicker pause")
  try check(wakeDelays == [2,5,15])
  owner.fixtureWakeAttempt={ _,done in wakeAttempts += 1; done(true) }
  owner.handleSleep(); owner.handleWake(); wakeTasks.removeFirst()()
  try check(!owner.visibilityPaused && owner.canManageVisibility && wakeTasks.isEmpty,"A later wake must recover a previously paused layout")
  owner.handleSleep(); owner.handleWake(); owner.handleSleep(); wakeTasks.removeFirst()()
  try check(wakeAttempts == 4 && !owner.wakeRecovery.isActive,"Sleeping again cancels delayed writes")
  owner.handleWake(); owner.recheckPermissions(); wakeTasks.removeFirst()()
  try check(wakeAttempts == 4 && !owner.wakeRecovery.isActive,"Explicit retry cancels the wake scheduler")
  var heldWakeToken:Int?, heldWakeCompletion:((Bool)->Void)?
  owner.fixtureWakeAttempt={ token,done in heldWakeToken=token; heldWakeCompletion=done }
  owner.handleSleep(); owner.handleWake(); wakeTasks.removeFirst()()
  var releasePipeline:(()->Void)?, staleResult:Bool?
  owner.visibilityPipeline.submit { releasePipeline=$0 }
  owner.applyVisibility(wakeToken:heldWakeToken!) { staleResult=$0 }
  owner.handleSleep(); releasePipeline?(); heldWakeCompletion?(true)
  try check(staleResult == false && !owner.wakeRecovery.isActive && owner.suspended,"Queued work and completions from the previous wake must be ignored")
  var recoveryEvents=[RecoveryDiagnostics.Event]()
  owner.fixtureRecoveryEvent={ recoveryEvents.append($0) }
  owner.wakeRecovery=WakeRecovery(maxDeferrals:6,schedule:{ delay,work in wakeTasks.append(work) })
  owner.suspended=true; owner.openingMenu=true
  owner.handleWake()
  for _ in 0..<4 { wakeTasks.removeFirst()() }
  try check(owner.wakeRecovery.attempts == 0 && owner.wakeRecovery.deferrals == 4 && owner.wakeRecovery.isActive,"An open menu must not consume the real layout budget")
  try check(recoveryEvents.filter { $0 == .menuOpening }.count == 4,"Each readiness skip records its reason")
  owner.openingMenu=false; owner.fixtureMouseDown=true
  wakeTasks.removeFirst()()
  try check(recoveryEvents.contains(.mouseDown) && owner.wakeRecovery.attempts == 0,"Pressed mouse must defer wake")
  owner.fixtureMouseDown=false; owner.fixtureWakeAttempt={ _,done in done(true) }
  wakeTasks.removeFirst()()
  try check(owner.wakeRecovery.state == .succeeded && recoveryEvents.contains(.wakeSucceeded),"Recovery succeeds after the user closes the menu")
  // Test session return without invoking real AX, permission checks or writes.
  owner.fixtureExternalMenuOpen=false; owner.fixtureMenuPresent=false
  owner.wakeRecovery=WakeRecovery(schedule:{ _,work in wakeTasks.append(work) })
  owner.fixtureWakeAttempt=nil
  owner.handleSleep(); owner.handleWake()
  for _ in 0..<30 { wakeTasks.removeFirst()() }
  try renderPreview(owner.settings!.contentView!,name:"waiting")
  try check(visibleText().contains("Waiting for the menu bar") && visibleButtons().contains("Restore Layout"))
  try check(owner.awaitingMenuReturn && owner.wakeRecovery.attempts == 0 && wakeTasks.isEmpty,"No layout was attempted while the status item was missing")
  // One good sample must not use up the return attempt if the button
  // disappears again before the scheduled confirmation.
  owner.fixtureMenuPresent=true; owner.checkMenuReturn(force:true)
  owner.fixtureMenuPresent=false
  for _ in 0..<30 {
   try check(wakeTasks.count == 1)
   wakeTasks.removeFirst()()
  }
  try check(owner.awaitingMenuReturn && owner.wakeRecovery.attempts == 0 && wakeTasks.isEmpty)
  for error in [MenuDataAccess.unavailable,.permissionRequired] {
   owner.recordAccess(error); owner.visibilityMessage="Separate recovery warning"
   owner.showSettings(destination:"permissions")
   try check(visibleButtons().contains(error == .unavailable ? "Retry" : "Request Access…"))
   try check(owner.recordAccess(.available))
   owner.refreshSettingsUI()
   try check(visibleText().contains("Permissions granted") && !visibleButtons().contains("Retry") && !visibleButtons().contains("Request Access…"))
   try check(!visibleText().contains("Choose Retry") && !visibleText().contains("needs Full Disk Access"))
   owner.showSettings(destination:"apps")
   try check(visibleText().contains("Separate recovery warning") && owner.visibilityPaused)
   try check(!visibleText().contains("Choose Retry") && !visibleText().contains("needs Full Disk Access"))
   owner.visibilityMessage=""
  }
  var returns=0
  owner.fixtureWakeAttempt={ _,done in returns += 1; done(true) }
  for n in 0..<15 { owner.checkMenuReturn(now:Double(n)) }
  try check(owner.returnMisses == 4 && wakeTasks.isEmpty,"Read-only probes back off")
  owner.fixtureMenuPresent=true; owner.fixtureMouseDown=true
  owner.checkMenuReturn(force:true)
  owner.fixtureMouseDown=false; owner.fixtureExternalMenuOpen=true; owner.checkMenuReturn(force:true)
  owner.fixtureExternalMenuOpen=false; owner.fixtureControlAccess=false; owner.checkMenuReturn(force:true)
  owner.fixtureControlAccess=true; owner.recoveryBlocked=true; owner.checkMenuReturn(force:true)
  owner.recoveryBlocked=false; owner.checkMenuReturn(now:16)
  try check(wakeTasks.isEmpty,"No retries during interaction, blocked access or cooldown")
  for _ in 0..<5 { owner.checkMenuReturn(force:true) }
  try check(wakeTasks.count == 1 && owner.wakeRecovery.isActive)
  wakeTasks.removeFirst()()
  try check(returns == 1 && owner.canManageVisibility && !owner.awaitingMenuReturn)
  try check(!visibleButtons().contains("Restore Layout") && visibleText().contains("Checked apps stay visible"))
  owner.pauseAfterVisibilityFailure(missingButton:true)
  owner.fixtureWakeAttempt={ _,done in returns += 1; done(false) }
  owner.checkMenuReturn()
  wakeTasks.removeFirst()()
  for _ in 0..<20 { owner.checkMenuReturn(force:true) }
  try check(returns == 2 && owner.visibilityPaused && wakeTasks.isEmpty,"Failed automatic return must stop after one layout attempt")
  owner.pauseAfterVisibilityFailure(missingButton:true)
  owner.checkMenuReturn(); owner.handleSleep(); wakeTasks.removeFirst()()
  try check(returns == 2 && !owner.wakeRecovery.isActive && !owner.awaitingMenuReturn,"Sleep cancelled the pending retry")
  owner.suspended=false; owner.pauseAfterVisibilityFailure(missingButton:true)
  owner.recheckPermissions(); owner.checkMenuReturn(force:true)
  try check(wakeTasks.isEmpty && !owner.awaitingMenuReturn,"Manual recovery supersedes automatic return")
  owner.fixtureMenuPresent=nil; owner.fixtureExternalMenuOpen=nil
  print("PASS: delayed menu return, coalescing, interaction guards, single retry, backoff and cancellation")
  owner.fixtureRecoveryEvent=nil
  owner.fixtureWakeAttempt=nil; owner.fixtureRestoreVisibility=nil
  owner.wakeRecovery=WakeRecovery(); owner.visibilityPaused=false; owner.suspended=false; owner.menuDataReadable=false
  print("PASS: controller wake delay, blocked competing updates, bounded failure, next-cycle recovery, sleep/manual cancellation and recovery UI")
  // Early clicks wait for real startup/layout completion without reopening onboarding.
  owner.setupPending=false; owner.fixtureInstalled=true; owner.fixtureControlAccess=true
  owner.fixtureHelperRunning=true; owner.startupRecoveryComplete=true; owner.recoveryBlocked=false
  owner.menuDataReadable=true; owner.menuDataAccess = .available
  owner.permissionRecovery=PermissionRecovery(); owner.settings?.orderOut(nil)
  owner.fixtureExternalMenuOpen=false
  var openedTrays=0
  owner.fixtureShowTray={ openedTrays += 1; self.owner.renderTray(frame:NSRect(x:850,y:650,width:330,height:33)) }
  owner.checkingPermissions=true
  owner.toggle()
  try check(owner.pendingTrayOpen && owner.settings?.isVisible == false && openedTrays == 0,"Early click must wait without opening Settings")
  owner.toggle(); owner.checkingPermissions=false; owner.flushPendingTrayOpen()
  try check(!owner.pendingTrayOpen && openedTrays == 0,"A second click cancels the queued open")
  owner.checkingPermissions=true; owner.toggle(); owner.dismissTray()
  owner.checkingPermissions=false; owner.flushPendingTrayOpen()
  try check(openedTrays == 0,"Dismissal cancels a pending open before startup completes")
  owner.checkingPermissions=true; owner.toggle(); owner.checkingPermissions=false
  owner.flushPendingTrayOpen(); owner.flushPendingTrayOpen()
  try check(openedTrays == 1 && owner.panel.isVisible && owner.settings?.isVisible == false,"Successful readiness opens the requested tray exactly once")
  owner.dismissTray()
  var releaseLayout:(()->Void)?
  owner.visibilityPipeline.submit { releaseLayout=$0 }
  owner.toggle(); owner.flushPendingTrayOpen()
  try check(owner.pendingTrayOpen && openedTrays == 1,"An initial layout in flight must delay opening")
  releaseLayout?(); owner.flushPendingTrayOpen()
  try check(openedTrays == 2,"A completed layout releases the pending open")
  owner.dismissTray()
  owner.checkingPermissions=true; owner.toggle(); owner.checkingPermissions=false; owner.fixtureControlAccess=false
  owner.flushPendingTrayOpen()
  try check(!owner.pendingTrayOpen && owner.settings?.isVisible == true && owner.settingsTab == "permissions" && !owner.setupPending,"Actual permission failure still routes to recovery without resetting setup")
  owner.fixtureControlAccess=true; owner.settings?.orderOut(nil)
  var arrangeTasks=[()->Void](), arrangements=0
  owner.fixtureScheduleArrangement={ arrangeTasks.append($0) }
  owner.fixtureArrangeControl={ done in arrangements += 1; done(true) }
  owner.arrangeControl(); owner.arrangeControl()
  try check(arrangeTasks.count == 1,"Duplicate positioning requests coalesce")
  owner.toggle(); arrangeTasks.removeFirst()()
  try check(arrangements == 0 && owner.controlArrangementPending && owner.panel.isVisible,"A tray opened during the positioning delay must not move")
  owner.dismissTray(); try check(arrangeTasks.count == 1,"Closing the tray schedules deferred positioning")
  owner.fixtureExternalMenuOpen=true; arrangeTasks.removeFirst()()
  try check(arrangements == 0 && owner.controlArrangementPending,"Native menus also defer positioning")
  owner.fixtureExternalMenuOpen=false; owner.scheduleControlArrangement(); arrangeTasks.removeFirst()()
  try check(arrangements == 1 && !owner.controlArrangementPending,"Deferred positioning runs once after interaction ends")
  owner.arrangeControl(); owner.showSettings(destination:"general"); arrangeTasks.removeFirst()()
  try check(arrangements == 1 && owner.controlArrangementPending,"Settings blocks delayed positioning too")
  owner.settings?.orderOut(nil); owner.scheduleControlArrangement(); arrangeTasks.removeFirst()()
  try check(arrangements == 2,"Closing Settings permits the pending positioning")
  owner.fixtureArrangeControl={ done in arrangements += 1; done(false) }
  owner.arrangeControl(); arrangeTasks.removeFirst()(); owner.scheduleControlArrangement()
  try check(arrangements == 3 && arrangeTasks.isEmpty && !owner.controlArrangementPending,"Failed positioning must not repeat automatically")
  var reconciliations=0
  owner.fixtureReconcileLayout={ reconciliations += 1 }
  owner.toggle()
  owner.unhiddenApps=["relaunch","unrelated"]
  owner.workspaceChanged("relaunch")
  try check(owner.unhiddenApps == ["unrelated"],"Rapid relaunch must clear only the old process exception")
  owner.unhiddenApps=[]
  owner.workspaceLayoutPending=true
  owner.discoverLateApps()
  try check(owner.workspaceLayoutPending && reconciliations == 0,"Keep a launch pending while the tray is open")
  owner.dismissTray()
  owner.discoverLateApps()
  try check(!owner.workspaceLayoutPending && reconciliations == 1,"Apply the deferred preferences even when no icon is visible")
  owner.sharedVisible=["pinned"]
  owner.reconcileSlots([])
  owner.fixtureMouseDown=true
  owner.reconcileSlots([slot("pinned",2,65)])
  try check(owner.controlArrangementPending && arrangeTasks.isEmpty,"Mouse down must defer pending ordering")
  owner.fixtureMouseDown=false
  owner.scheduleControlArrangement()
  try check(arrangeTasks.count == 1 && reconciliations == 1,"Late pinned buttons need ordering without rewriting preferences")
  arrangeTasks.removeFirst()()
  owner.reconcileSlots([slot("pinned",2,65)])
  try check(arrangeTasks.isEmpty,"No drag loop after a failed late placement")
  owner.sharedVisible=[]; owner.fixtureReconcileLayout=nil
  print("PASS: pending workspace refresh and one positioning attempt per late pinned icon")
  owner.visibilityMessage=""; owner.fixtureShowTray=nil; owner.fixtureArrangeControl=nil
  owner.fixtureScheduleArrangement=nil; owner.fixtureExternalMenuOpen=nil
  owner.showSettings(destination:"permissions")
  print("PASS: early-click readiness, cancellation, initial layout wait, actual permission failure and interaction-safe deferred positioning")
  owner.fixtureInstalled=true; owner.fixtureControlAccess=false
  owner.setupPending=true; owner.menuDataAccess = .permissionRequired; owner.menuDataReadable=false
  owner.refreshSettingsUI()
  try renderPreview(owner.settings!.contentView!,name:"first-run")
  try check(visibleText().contains("Set Up SideTray") && !visibleText().contains("again"),"First setup must never imply previous approval")
  let accessButtons=views(owner.settings!.contentView!).compactMap { $0 as? NSButton }.filter { $0.title == "Request Access…" }
  try check(accessButtons.count == 2,"Both missing permissions must use Request Access")
  var openedPanes:[String]=[]
  owner.fixtureOpenSettings={ openedPanes.append($0) }
  owner.openPermissions(); owner.openPermissions(); owner.openMenuDataPermissions()
  try check(openedPanes == ["Privacy_Accessibility","Privacy_Accessibility","Privacy_AllFiles"],"Explicit buttons must open exactly their permission panes")
  openedPanes=[]
  owner.advancePermissionSetup(); owner.advancePermissionSetup()
  try check(openedPanes.isEmpty,"Showing setup must never create an OS alert or open Settings")
  owner.fixtureHelperRunning=false
  var scheduled=[()->Void](); var delays=[Double](); var attempts=0
  owner.setupReadiness=WakeRecovery(delays:[0.3,2,5],schedule:{ delay,work in delays.append(delay); scheduled.append(work) })
  owner.fixtureReadinessCheck={ done in attempts += 1; done() }
  owner.fixtureControlAccess=true; owner.menuDataAccess = .permissionRequired; owner.menuDataReadable=false
  owner.advancePermissionSetup()
  try check(scheduled.isEmpty,"Device Control alone must not start readiness")
  owner.fixtureControlAccess=false; owner.menuDataAccess = .available; owner.menuDataReadable=true
  owner.advancePermissionSetup()
  try check(scheduled.isEmpty,"Full Disk Access alone must not start readiness")
  try check(!visibleText().contains("recovery helper is not running"),"Partial approval must not show a helper failure")
  owner.fixtureControlAccess=true
  owner.advancePermissionSetup()
  try check(scheduled.count == 1 && openedPanes.isEmpty,"Approval begins readiness without a competing Settings window")
  scheduled.removeFirst()(); scheduled.removeFirst()(); scheduled.removeFirst()()
  try check(attempts == 3 && delays == [0.3,2,5] && owner.setupReadiness.state == .exhausted,"Readiness failures must stop after three attempts")
  for _ in 0..<10 { owner.advancePermissionSetup() }
  try check(scheduled.isEmpty && attempts == 3,"Polling cannot restart an exhausted readiness budget")
  try check(visibleText().contains("Your permissions are granted"),"Readiness failure must not request new grants")
  owner.setupReadiness.cancel(); attempts=0
  owner.fixtureReadinessCheck={ done in attempts += 1; self.owner.fixtureHelperRunning=attempts == 2; done() }
  owner.advancePermissionSetup(); scheduled.removeFirst()(); scheduled.removeFirst()()
  try check(owner.setupReadiness.state == .succeeded && attempts == 2,"Transient helper failure must recover")
  owner.setupReadiness.cancel(); owner.fixtureHelperRunning=false
  owner.advancePermissionSetup(); let stale=scheduled.removeFirst(); owner.setupReadiness.cancel(); stale()
  try check(attempts == 2,"Cancelled readiness must not run stale work")
  owner.fixtureHelperRunning=true; owner.startupRecoveryComplete=true; owner.recoveryBlocked=false; owner.visibilityPaused=false
  owner.fixtureInitialLayout={ done in done(false) }
  let savedSetup=UserDefaults.standard.object(forKey:"setupComplete")
  owner.finishSetup()
  try check(!owner.setupPending && UserDefaults.standard.bool(forKey:"setupComplete"),"A first layout failure must retain completed onboarding")
  try check(owner.visibilityPaused && owner.settings?.title == "SideTray Settings","A failed first start must show Settings with recovery")
  try check(!SetupProgress.needsSetup(),"Relaunch after a failed start must not re-enter setup")
  owner.showSettings(destination:"apps")
  let buttons=views(owner.settings!.contentView!).compactMap { $0 as? NSButton }
  try check(buttons.filter { ["Start SideTray","Choose Apps…"].contains($0.title) }.allSatisfy { $0.isHiddenOrHasHiddenAncestor },"Completed onboarding buttons must disappear")
  if let savedSetup { UserDefaults.standard.set(savedSetup,forKey:"setupComplete") } else { UserDefaults.standard.removeObject(forKey:"setupComplete") }
  owner.fixtureInitialLayout=nil; owner.fixtureReadinessCheck=nil; owner.fixtureOpenSettings=nil
  owner.setupReadiness.cancel(); owner.visibilityPaused=false
  owner.showSettings(destination:"permissions")
  let dragIcon=views(owner.settings!.contentView!).compactMap { $0 as? PermissionAppIcon }.first
  try check(dragIcon?.image != nil && dragIcon?.image === Controller.bundledIcon,"Drag source needs the packaged icon")
  try check(dragIcon?.appURL == Bundle.main.bundleURL,"Drag must identify the current app")
  print("PASS: explicit permission route, bounded readiness retries, cancellation and durable setup after first-layout failure")
  // Production controller/presentation with injected access and resume results.
  // No permission requests, preferences writes, helpers or native icon changes.
  owner.setupPending=false; owner.fixtureInstalled=true; owner.fixtureControlAccess=true
  owner.fixtureHelperRunning=true; owner.startupRecoveryComplete=true
  owner.menuDataAccess = .permissionRequired; owner.menuDataReadable=false
  let choices=owner.placement.visible
  try check(owner.updatePermissionRecovery())
  try check(owner.settingsTab == "permissions" && owner.settings!.isVisible)
  try check(!owner.settingsUI!.navigation.isHidden && !owner.settingsUI!.navigation.isEnabled(forSegment:0))
  try check(visibleText().contains("Restore access to SideTray"))
  // Exercise the exact menu target, not only direct Settings navigation.
  owner.checkUpdates()
  try check(owner.settingsTab == "general","Update Ready must reach General without permissions")
  owner.refreshSettingsUI(); owner.updatePermissionRecovery()
  try check(owner.settingsTab == "general","Polling must not redirect an update back to Permissions")
  try check(visibleText().contains("Updates"))
  try check(owner.settingsUI!.navigation.isEnabled(forSegment:1))
  owner.showSettings(destination:"apps")
  try check(owner.settingsTab == "permissions","Placement stays gated during recovery")

  let missingButtons=views(owner.settings!.contentView!).compactMap { $0 as? NSButton }.filter { $0.title == "Request Access…" && !$0.isHiddenOrHasHiddenAncestor }
  try check(missingButtons.count == 1,"Only the missing grant should offer an action")
  owner.menuDataAccess = .unavailable; owner.refreshSettingsUI()
  try check(visibleText().contains("Menu bar settings unavailable"))
  try check(!views(owner.settings!.contentView!).contains { view in
   guard let button=view as? NSButton else { return false }
   return button.title == "Request Access…" && !button.isHiddenOrHasHiddenAncestor
  },"Unknown access failures must not request new grants")
  owner.menuDataAccess = .permissionRequired
  owner.settings?.orderOut(nil)
  owner.updatePermissionRecovery()
  try check(owner.settings?.isVisible == false,"Polling must not steal focus again")
  var resumeCount=0; var finishResume:((Bool)->Void)?
  owner.fixtureResumeVisibility={ callback in resumeCount += 1; finishResume=callback }
  owner.menuDataAccess = .available; owner.menuDataReadable=true
  owner.updatePermissionRecovery(); owner.updatePermissionRecovery()
  try check(resumeCount == 1 && owner.permissionRecovery.state == .resuming)
  finishResume?(false)
  try check(owner.permissionRecovery.state == .needsAttention && !owner.canManageVisibility)
  owner.updatePermissionRecovery()
  try check(resumeCount == 1,"Failed resume must not loop")
  owner.permissionRecovery.retry(); owner.updatePermissionRecovery()
  try check(resumeCount == 2)
  finishResume?(true)
  try check(owner.permissionRecovery.state == .complete)
  try check(owner.placement.visible == choices,"Permission recovery must preserve choices")
  owner.showSettings(destination:"permissions")
  try check(visibleText().contains("Permissions granted") && !visibleButtons().contains("Restore Layout"))
  try check(!owner.settingsUI!.navigation.isHidden && owner.settingsUI!.navigation.isEnabled(forSegment:0))
  owner.permissionRecovery=PermissionRecovery()
  owner.fixtureInstalled=nil; owner.fixtureControlAccess=nil; owner.fixtureHelperRunning=nil; owner.fixtureResumeVisibility=nil
  owner.startupRecoveryComplete=false; owner.menuDataReadable=false
  owner.setupPending=false; owner.menuDataAccess = .unavailable
  owner.refreshSettingsUI()
  try check(visibleText().contains("Settings unavailable"))
  try check(visibleText().contains("before changing permissions"))
  owner.fixtureControlAccess=true; owner.menuDataAccess = .available; owner.menuDataReadable=true
  owner.refreshSettingsUI()
  try check(visibleText().contains("✓ Full Disk Access"),"A missing helper must not be described as a missing permission")
  try check(visibleText().contains("recovery helper is not running"))
  try check(views(owner.settings!.contentView!).contains { ($0 as? NSImageView)?.image != nil },"Settings must show the bundled app icon")
  owner.fixtureControlAccess=nil; owner.menuDataReadable=false; owner.menuDataAccess = .permissionRequired
  owner.refreshSettingsUI()
  try check(visibleText().contains("Remove SideTray from the affected list"))
  owner.setupPending=true; owner.refreshSettingsUI()
  try check(visibleText().contains("Missing from the list? Drag the highlighted icon"))
  owner.setupPending=false; owner.menuDataAccess = .unsupported; owner.refreshSettingsUI()
  try check(visibleText().contains("macOS not supported"))
  owner.fixtureOSMajor=26; owner.fixtureInstalled=true; owner.fixtureControlAccess=false; owner.setupPending=true
  owner.menuDataReadable=false; owner.menuDataAccess = .permissionRequired
  owner.showSettings(destination:"permissions")
  try check(owner.menuManagementSupported && owner.settings!.title == "Set Up SideTray","26 may enter setup")
  try check(visibleButtons().contains("Request Access…"),"26 exposes the normal permission route")
  owner.fixtureControlAccess=true; owner.fixtureHelperRunning=true
  owner.menuDataReadable=true; owner.menuDataAccess = .available; owner.startupRecoveryComplete=true; owner.recoveryBlocked=false
  owner.refreshSettingsUI()
  try check(owner.accessReady,"26 with valid access is no longer blocked by its major version")
  for major in [25,28] {
   owner.fixtureOSMajor=major; owner.fixtureControlAccess=false; owner.setupPending=true
   var openedPane=false,restored=false
   owner.fixtureOpenSettings={ _ in openedPane=true }; owner.fixtureRestoreVisibility={ restored=true }
   owner.probeSetupPermissions(); owner.openPermissions(); owner.openMenuDataPermissions(); owner.restoreVisibility()
   try check(!openedPane && !restored,"Unsupported OS cannot request access or restore native settings")
   try check(owner.menuDataAccess == .unsupported && !owner.accessReady && owner.setupPending,"Unsupported OS preserves onboarding without allowing writes")
   try check(!owner.updatePermissionRecovery(),"Unsupported is not permission recovery")
   owner.showSettings(destination:"permissions")
   try check(owner.settings!.title == "SideTray Settings")
   try check(visibleText().contains(PlatformCompatibility.unsupportedMessage))
   try check(!visibleButtons().contains("Request Access…") && !visibleButtons().contains("Choose Apps…"))
   owner.showSettings(destination:"general")
   try check(visibleButtons().contains("Check for Updates…"),"Maintenance remains reachable on unsupported OS")
   owner.setupPending=false; owner.fixtureControlAccess=true; owner.fixtureHelperRunning=true
   owner.menuDataReadable=true; owner.startupRecoveryComplete=true; owner.recoveryBlocked=false
   var applied:Bool?
   owner.applyVisibility { applied=$0 }
   try check(applied == false && !owner.accessReady,"Granted permissions cannot enable an untested backend")
   try check(owner.applicationShouldTerminate(NSApp) == .terminateNow,"Unknown OS must permit quitting for a compatible update")
  }
  owner.fixtureOSMajor=27; owner.fixtureOpenSettings=nil; owner.fixtureRestoreVisibility=nil
  owner.fixtureControlAccess=nil; owner.fixtureHelperRunning=false; owner.menuDataReadable=false; owner.setupPending=false; owner.showSettings(destination:"permissions")
  owner.recoveryBlocked=true; owner.refreshSettingsUI()
  try check(visibleText().contains("Recovery needs attention"))
  var blockedResult:Bool?
  owner.applyVisibility { blockedResult=$0 }
  try check(blockedResult == false,"No hiding while startup recovery is incomplete")
  owner.startupRecoveryComplete=true; blockedResult=nil
  owner.applyVisibility { blockedResult=$0 }
  try check(blockedResult == false,"No hiding while recovery is blocked")
  let warning=QuitRecoveryWarning(MenuSwitchError.commandFailed)
  try check(warning.buttons == ["Keep SideTray Open","Quit Anyway"],"Safe default for failed quit recovery")
  try check(warning.informativeText.contains("may leave icons hidden"))
  if ProcessInfo.processInfo.environment["SIDETRAY_HOSTED_RUNNER"] == "macos-26-intel" {
   print("SKIP: NSAlert construction stalls loading the system image on hosted Intel. Warning content and ordering checked.")
  } else {
   let alert=warning.makeAlert()
   try check(alert.buttons.map(\.title) == warning.buttons && alert.informativeText == warning.informativeText)
   try check(alert.alertStyle == .warning)
   print("PASS: native quit alert presents the safe action first")
  }
  owner.settings?.orderOut(nil)
  overflow()
  let scroll=owner.panel.contentView!.subviews.compactMap { $0 as? NSScrollView }.first!
  let arrows=owner.panel.contentView!.subviews.compactMap { $0 as? NSButton }.sorted { $0.frame.minX < $1.frame.minX }
  try check(arrows.count == 2 && arrows[0].frame.maxX <= scroll.frame.minX)
  let more=arrows[1]
  try check(!scroll.hasHorizontalScroller && !scroll.hasVerticalScroller)
  try check(owner.panel.keyboardItems.count == 30)
  try check(scroll.frame.maxX <= more.frame.minX,"Overflow control must not cover the final app's click target")
  owner.scrollTrayForward()
  try check(scroll.contentView.bounds.minX>0,"More apps must advance the viewport")
  for button in owner.panel.keyboardItems { button.target=self; button.action=#selector(recordSelection(_:)) }
  func press(_ code:UInt16) throws {
   let event=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:owner.panel.windowNumber,context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:code)!
   try check(owner.panel.handleKey(event))
  }
  let firstVisible=owner.panel.keyboardItems.first { scroll.documentVisibleRect.contains($0.frame) }!
  try press(36)
  try check(selectedTag == firstVisible.tag,"Return after paging must open a visible app, got \(String(describing:selectedTag)) instead of \(firstVisible.tag)")
  try press(124)
  try check(owner.panel.firstResponder === firstVisible,"Arrow navigation must start on this page")
  try press(119)
  owner.scrollTrayBackward()
  let previousPage=scroll.documentVisibleRect
  try press(49)
  try check(selectedTag == owner.panel.keyboardItems.first { previousPage.contains($0.frame) }?.tag,"Space must not activate a stale selection from another page")
  try press(123)
  try check(owner.panel.firstResponder === owner.panel.keyboardItems.last { previousPage.contains($0.frame) },"Backwards navigation must ignore an offscreen selection")
  for button in owner.panel.keyboardItems { button.action=nil; button.target=nil }
  print("PASS: Return, Space and arrow keys follow the visible tray page")
  owner.panel.makeFirstResponder(nil)
  let maxX=scroll.documentView!.bounds.width-scroll.contentSize.width
  for _ in 0..<20 where scroll.contentView.bounds.minX<maxX-1 { owner.scrollTrayForward() }
  try check(abs(scroll.contentView.bounds.minX-maxX)<1)
  owner.scrollTrayForward()
  try check(scroll.contentView.bounds.minX == 0,"Paging past the end must wrap to the first app")
  owner.scrollTrayBackward()
  try check(abs(scroll.contentView.bounds.minX-maxX)<1,"Previous wraps to the last page")
  owner.scrollTrayBackward()
  try check(scroll.contentView.bounds.minX < maxX)
  for (index,button) in owner.panel.keyboardItems.enumerated() {
   button.image=NSImage(systemSymbolName:"\(index+1).circle",accessibilityDescription:nil)
  }
  let moved=owner.panel.keyboardItems[1]
  func mouse(_ type:NSEvent.EventType, _ x:CGFloat) -> NSEvent {
   let point=moved.superview!.convert(NSPoint(x:x*moved.frame.width,y:moved.frame.midY),to:nil)
   return NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:0,windowNumber:owner.panel.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
  }
  owner.scrollTrayForward()
  scroll.contentView.scroll(to:.zero)
  moved.target=self; moved.action=#selector(recordClick)
  moved.mouseDown(with:mouse(.leftMouseDown,1.5))
  moved.mouseUp(with:mouse(.leftMouseUp,1.5))
  try check(clicks == 1,"A normal press must activate exactly once")
  moved.mouseDown(with:mouse(.leftMouseDown,1.5))
  moved.mouseDragged(with:mouse(.leftMouseDragged,5))
  moved.mouseUp(with:mouse(.leftMouseUp,-1))
  try check(clicks == 1 && moved.tag == 1,"Drop outside cancels without activation")
  moved.mouseDown(with:mouse(.leftMouseDown,1.5))
  moved.mouseDragged(with:mouse(.leftMouseDragged,5))
  moved.mouseUp(with:mouse(.leftMouseUp,5))
  try check(clicks == 1,"Drag must not also open the app")
  try check(owner.panel.keyboardItems[4] === moved && moved.tag == 4 && moved.frame.minX == moved.frame.width*4)
  try check(owner.panel.keyboardItems[1].tag == 1)
  try renderPreview(owner.panel.contentView!,name:"tray-reordered")
  let end=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:owner.panel.windowNumber,context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:119)!
  try check(owner.panel.handleKey(end))
  let last=owner.panel.keyboardItems.last!
  try check(owner.panel.firstResponder === last)
  try check(scroll.documentVisibleRect.contains(last.frame),"Keyboard End must expose the whole last icon")
  owner.trayDisplay=123; owner.trayAnchor=owner.panel.frame
  let previousDisplay=owner.displayRevision
  owner.displayChanged()
  try check(!owner.panel.isVisible && owner.trayDisplay == nil && owner.trayAnchor == nil &&
            owner.displayRevision != previousDisplay,"Disconnect must invalidate the old menu target")
  // Exercise actual NSButtonCell image layout, not only the requested NSImage size.
  let sizingSample=Entry(app:NSRunningApplication.current,element:AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier),frame:nil)
  for rowHeight:CGFloat in [22,24,33,37] {
   owner.current=Array(repeating:sizingSample,count:7)
   let anchor=CGRect(x:800,y:1000-rowHeight,width:28,height:rowHeight)
   let frame=TrayGeometry.frame(anchor:anchor,screen:CGRect(x:0,y:0,width:1200,height:1000),count:7)
   owner.renderTray(frame:frame)
   try check(owner.panel.frame.height == rowHeight && anchor.minY-owner.panel.frame.maxY == 2,"Tray retains menu-bar row height and gap")
   if CommandLine.arguments.contains("--sizing-snapshots"),let view=owner.panel.contentView {
    for scale in [1,2] {
     let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(frame.width)*scale,pixelsHigh:Int(rowHeight)*scale,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
     bitmap.size=frame.size
     view.cacheDisplay(in:view.bounds,to:bitmap)
     let output=URL(fileURLWithPath:"build/tests/tray-\(Int(rowHeight))pt-\(scale)x.png")
     try bitmap.representation(using:.png,properties:[:])!.write(to:output)
    }
   }
   var iconCenters=[CGFloat]()
   for button in owner.panel.keyboardItems {
    let imageRect=button.cell!.imageRect(forBounds:button.bounds)
    try check(imageRect.width >= 22 && imageRect.height >= 22,"AppKit must draw compact-screen icons at least 22pt")
    try check(button.bounds.contains(imageRect),"Icons must fit their click targets without clipping")
    try check(abs(imageRect.midY-button.bounds.midY) <= 1,"Icons stay vertically centered")
    iconCenters.append(owner.panel.convertToScreen(button.convert(imageRect,to:nil)).midX)
   }
   let rowCenter=(iconCenters.first!+iconCenters.last!)/2
   try check(abs(rowCenter-anchor.midX) <= 1,"Rendered icon row centers under the menu bar button")
  }
  print("PASS: compact/external/notched tray image sizes, actual AppKit image rectangles, centering and clearance")
  empty()
  try check(owner.panel.keyboardItems.count == 1 && owner.panel.keyboardItems[0].title == "Manage Apps…")
  owner.panel.orderOut(nil)
  print("PASS: permission status, working grants retained and first-run copy")
  print("PASS: actual shortcut collision and recovery, Off clears error, explicit pane routing, stable Settings hierarchy")
  print("PASS: production empty/overflow views, no scrollbar, unobscured targets, two-way paging, drag destination and keyboard End")
  print("PASS: permission failures distinct from settings errors, helper failure distinct from grants, first-run and update recovery guidance, bundled Settings icon")
  print("PASS: automatic FDA-only recovery screen, missing-grant actions, no repeated focus, single resume and saved choices")
  print("PASS: startup/recovery write gates, unsupported-OS presentation and safe quit-warning default")
 }
}
@main struct UXMain {
 static func main() {
  setbuf(stdout,nil)
  let app=NSApplication.shared
  if let icon=Controller.bundledIcon { app.applicationIconImage=icon }
  let fixture=UXFixture()
  do {
   if CommandLine.arguments.contains("--verify-failure-reporting") { try check(false,"Expected test-runner failure") }
   if CommandLine.arguments.contains("--self-test") { try fixture.selfTest(); return }
  } catch {
   let message=(error as? FixtureFailure)?.message ?? String(describing:error)
   FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
   exit(EXIT_FAILURE)
  }
  app.setActivationPolicy(.regular)
  fixture.controls.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps:true)
  withExtendedLifetime(fixture) { app.run() }
 }
}
