import AppKit
import ApplicationServices

class TrayButton:NSButton {
 override var acceptsFirstResponder:Bool { true }
 override func becomeFirstResponder() -> Bool { needsDisplay=true; return true }
 override func resignFirstResponder() -> Bool { needsDisplay=true; return true }
 override func draw(_ dirtyRect:NSRect) {
  super.draw(dirtyRect)
  if window?.firstResponder === self {
   NSColor.keyboardFocusIndicatorColor.setStroke()
   let ring=NSBezierPath(roundedRect:bounds.insetBy(dx:2,dy:2),xRadius:5,yRadius:5); ring.lineWidth=2; ring.stroke()
  }
 }
 override func keyDown(with event:NSEvent) {
  if (window as? TrayPanel)?.handleKey(event) == true { return }; super.keyDown(with:event)
 }
}
final class TrayPanel: NSPanel {
 var keyboardItems=[NSButton]()
 override var canBecomeKey: Bool { true }
 override func cancelOperation(_ sender: Any?) { orderOut(nil) }
 func handleKey(_ event:NSEvent) -> Bool {
  guard !keyboardItems.isEmpty else { return false }
  // Paging and trackpad scrolling can leave the first responder offscreen.
  // Never send an action to an icon the user cannot see.
  func visible(_ button:NSButton) -> Bool { button.visibleRect.contains(button.bounds) }
  let current=keyboardItems.firstIndex { firstResponder === $0 && visible($0) }
  if [123,124,48,115,119].contains(event.keyCode) {
   let backwards=event.keyCode == 123 || (event.keyCode == 48 && event.modifierFlags.contains(.shift))
   let next:Int
   if event.keyCode == 115 { next=0 } else if event.keyCode == 119 { next=keyboardItems.count-1 }
   else if let current { next=(current+(backwards ? -1 : 1)+keyboardItems.count)%keyboardItems.count }
   else {
    guard let edge=backwards ? keyboardItems.lastIndex(where:visible) : keyboardItems.firstIndex(where:visible) else { return true }
    next=edge
   }
   let button=keyboardItems[next]; button.scrollToVisible(button.bounds); makeFirstResponder(button); return true
  }
  if event.keyCode == 36 || event.keyCode == 49 {
   guard let index=current ?? keyboardItems.firstIndex(where:visible) else { return true }
   keyboardItems[index].performClick(nil); return true
  }
  if event.keyCode == 109 && event.modifierFlags.contains(.shift),let current,let menu=keyboardItems[current].menu {
   menu.popUp(positioning:nil,at:NSPoint(x:0,y:keyboardItems[current].bounds.height),in:keyboardItems[current]); return true
  }
  return false
 }
 override func keyDown(with event:NSEvent) { if !handleKey(event) { super.keyDown(with:event) } }
}

extension Controller {
 func installGlobalMonitor() {
  if let monitor { NSEvent.removeMonitor(monitor) }; monitor=nil
  guard menuManagementSupported else { return }
  var mask:NSEvent.EventTypeMask=[.leftMouseDown,.rightMouseDown,.leftMouseUp,.rightMouseUp]
  if trusted { mask.insert(.keyDown) }
  monitor=NSEvent.addGlobalMonitorForEvents(matching:mask) { [weak self] event in
   guard let self else { return }
   if event.type == .keyDown {
    if event.keyCode == 53 { self.closeActiveMenu(); self.dismissTray() }
    return
   }
   if event.type == .leftMouseUp,let bundle=self.activeMenuBundle,let point=event.cgEvent?.location ?? CGEvent(source:nil)?.location {
    // Native AX frames can differ from drawing positions. Verify the item
    // actually under the pointer, just as we do before forwarding a click.
    let owner=statusItemOwner(at:point)
    let matched=owner.flatMap { NSRunningApplication(processIdentifier:$0)?.bundleIdentifier } == bundle
    if matched { DispatchQueue.main.asyncAfter(deadline:.now()+0.05) {
     if self.activeMenuBundle == bundle { self.closeActiveMenu() }
    } }
   }
   // Dismiss on an outside press, not the release that just opened the tray.
   // MenuBarAgent owns the status item, so its mouse-up is a global event here.
   guard event.type == .leftMouseDown || event.type == .rightMouseDown else { return }
   guard DiscoveryPolicy.shouldInspectPress(visible:self.panel.isVisible,pending:self.pendingTrayOpen,inside:self.panel.frame.contains(NSEvent.mouseLocation)) else { return }
   if let point=event.cgEvent?.location,
      barSlots(discovery:self.discovery).contains(where: { $0.pid == ProcessInfo.processInfo.processIdentifier && $0.frame.contains(point) }) { return }
   self.dismissTray()
  }
 }
 @objc func statusClicked() {
  // Native repositioning generates a mouse-up on this same button.
  guard !ordering.isMoving else { return }
  if NSApp.currentEvent?.type == .rightMouseUp,let button=status.button {
   dismissTray()
   statusMenuOpen=true
   defer { statusMenuOpen=false; scheduleControlArrangement() }
   let menu=commandMenu(); menu.popUp(positioning:nil,at:NSPoint(x:0,y:button.bounds.height),in:button); return
  }
  toggle()
 }
 // Waiting is different from a missing grant. Retain only an explicit open request.
 var shouldDeferTrayOpen:Bool {
  guard !setupPending,isInstalled,!suspended,!terminating else { return false }
  if wakeRecovery.isActive { return true }
  guard controlAccessGranted,menuDataAccess != .permissionRequired,!visibilityPaused,!recoveryBlocked else { return false }
  return checkingPermissions || visibilityPipeline.isBusy || placementBusy || ordering.isMoving
 }
 func dismissTray() {
  pendingTrayOpen=false
  panel?.orderOut(nil)
  scheduleControlArrangement()
 }
 func flushPendingTrayOpen() {
  guard pendingTrayOpen else { return }
  guard !suspended,!terminating else { pendingTrayOpen=false; return }
  guard !shouldDeferTrayOpen else { return }
  pendingTrayOpen=false; toggle()
 }
 @objc func toggle() {
  guard !suspended,!terminating,!updateReminder.presenting else { return }
  if panel.isVisible || pendingTrayOpen { dismissTray(); return }
  if shouldDeferTrayOpen { pendingTrayOpen=true; return }
  guard canManageVisibility else { showSettings(destination:(setupPending && accessReady) || layoutNeedsAttention ? "apps" : "permissions"); return }
  if activeMenuBundle != nil { closeActiveMenu() }
  #if SIDETRAY_UX_FIXTURE
  if let show=fixtureShowTray { show(); return }
  #endif
  let slots=barSlots(discovery:discovery)
  let anchors=slots.filter { $0.pid == ProcessInfo.processInfo.processIdentifier }
  let displays=NSScreen.screens.compactMap { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
  let point=NSApp.currentEvent?.cgEvent?.location ?? CGEvent(source:nil)?.location
  guard let index=TrayGeometry.anchorIndex(frames:anchors.map(\.frame),screens:displays.map(CGDisplayBounds),point:point) else {
   visibilityMessage="SideTray’s menu bar button is unavailable. Try opening the tray again when the menu bar is visible."; showSettings(); return
  }
  let slot=anchors[index]
  guard
        let screen=NSScreen.screens.first(where: { screen in
         guard let id=screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
         return CGDisplayBounds(id).contains(slot.frame)
        }),let display=screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
   visibilityMessage="SideTray’s menu bar button is unavailable. Try opening the tray again when the menu bar is visible."; showSettings(); return
  }
  let bounds=CGDisplayBounds(display)
  trayDisplay=display
  let menuBarHeight=screen.auxiliaryTopRightArea?.height ?? (screen.frame.maxY-screen.visibleFrame.maxY)
  let rowHeight=TrayGeometry.rowHeight(topInset:menuBarHeight,
                                       safeAreaTop:screen.safeAreaInsets.top,
                                       fallback:NSStatusBar.system.thickness)
  let anchor=CGRect(x:screen.frame.minX+slot.frame.minX-bounds.minX,
                    y:screen.frame.maxY-rowHeight,
                    width:slot.frame.width,height:rowHeight)
  trayAnchor=anchor
  let shown=effectiveVisible.union(unhiddenApps.intersection(slots.map(\.bundle)))
  current=availableEntries(from:slots).filter { entry in entry.app.bundleIdentifier.map { !shown.contains($0) } ?? false }
  let ordered=placement.ordered(current.compactMap { $0.app.bundleIdentifier })
  let byBundle=Dictionary(uniqueKeysWithValues:current.compactMap { entry in
   entry.app.bundleIdentifier.map { ($0,entry) }
  })
  current=ordered.compactMap { byBundle[$0] }
  let frame=TrayGeometry.frame(anchor:anchor,screen:screen.frame,count:current.count)
  renderTray(frame:frame)
 }
 func renderTray(frame:CGRect) {
  let height=frame.height
  let width=frame.width
  let visual=NSVisualEffectView(frame:NSRect(x:0,y:0,width:width,height:height))
  visual.material = .popover; visual.state = .active; visual.wantsLayer=true; visual.layer?.cornerRadius=min(8,height/3)
  let itemWidth=TrayGeometry.itemWidth(rowHeight:height)
  // App icons already contain transparent margins. Reserve the full compact
  // row for the image so those margins are not applied a second time.
  let iconSize=TrayGeometry.iconSize(rowHeight:height)
  let scroll=NSScrollView(frame:visual.bounds.insetBy(dx:8,dy:0)); scroll.drawsBackground=false; scroll.hasHorizontalScroller=false; scroll.hasVerticalScroller=false
  let content=TrayRow(frame:NSRect(x:0,y:0,width:max(width-16,CGFloat(current.count)*itemWidth),height:height))
  content.move={ [weak self] from,to in self?.moveTrayItem(from:from,to:to) }
  panel.keyboardItems=[]; trayErrorBundle=nil
  for (index,entry) in current.enumerated() {
   let icon=ReorderableButton(frame:NSRect(x:CGFloat(index)*itemWidth,y:0,width:itemWidth,height:height))
   let source=entry.app.processIdentifier == getpid() ? Self.bundledIcon : entry.app.icon
   let image=source?.copy() as? NSImage
   image?.size=NSSize(width:iconSize,height:iconSize)
   icon.image=image; icon.imageScaling = .scaleProportionallyDown; icon.isBordered=false
   icon.toolTip=(entry.app.localizedName ?? "App")+" — Drag to reorder"; icon.setAccessibilityLabel(entry.app.localizedName ?? "App")
   let menu=NSMenu()
   let keep=NSMenuItem(title:"Show in Menu Bar",action:#selector(removeFromTray(_:)),keyEquivalent:"")
   keep.target=self; keep.representedObject=entry.app.bundleIdentifier; menu.addItem(keep)
   let settingsItem=NSMenuItem(title:"Manage Apps…",action:#selector(manageApps),keyEquivalent:"")
   settingsItem.target=self; menu.addItem(settingsItem); icon.menu=menu
   icon.tag=index; icon.target=self; icon.action=#selector(activate(_:)); content.addSubview(icon); panel.keyboardItems.append(icon)
  }
  if current.isEmpty {
   let label=NSTextField(labelWithString:"No hidden apps")
   label.font = .systemFont(ofSize:12); label.textColor = .secondaryLabelColor
   label.frame=NSRect(x:4,y:(height-18)/2,width:max(1,width-155),height:18); content.addSubview(label)
   let manage=TrayButton(title:"Manage Apps…",target:self,action:#selector(manageApps))
   manage.frame=NSRect(x:max(4,width-145),y:0,width:125,height:height); manage.isBordered=false
   content.addSubview(manage); panel.keyboardItems=[manage]
  }
  scroll.documentView=content; visual.addSubview(scroll); panel.contentView=visual
  panel.setFrame(frame,display:true)
  panel.makeKeyAndOrderFront(nil)
  panel.makeFirstResponder(nil)
  if content.frame.width > scroll.contentSize.width+1 {
   // Reserve an independent click target; the cue must not cover the last icon.
   let gutter:CGFloat=24
   let viewport=max(1,floor((width-2*gutter)/itemWidth))*itemWidth
   let inset=(width-viewport)/2
   scroll.frame=NSRect(x:inset,y:0,width:viewport,height:height)
   for forward in [true,false] {
    let title=forward ? "More apps" : "Previous apps"
    let arrow=TrayButton(image:NSImage(systemSymbolName:forward ? "chevron.right" : "chevron.left",accessibilityDescription:title)!,target:self,action:forward ? #selector(scrollTrayForward) : #selector(scrollTrayBackward))
    arrow.frame=NSRect(x:forward ? width-inset : 0,y:0,width:inset,height:height)
    arrow.isBordered=false; arrow.setAccessibilityLabel(title); arrow.toolTip=title
    visual.addSubview(arrow)
   }
  }
 }
 @objc func scrollTrayForward() { pageTray(forward:true) }
 @objc func scrollTrayBackward() { pageTray(forward:false) }
 private func pageTray(forward:Bool) {
  guard let scroll=panel.contentView?.subviews.compactMap({ $0 as? NSScrollView }).first else { return }
  let maxX=max(0,(scroll.documentView?.bounds.width ?? 0)-scroll.contentSize.width)
  let currentX=scroll.contentView.bounds.minX
  let step=scroll.contentSize.width
  let x=forward ? (currentX >= maxX-1 ? 0 : min(maxX,currentX+step))
                : (currentX <= 1 ? maxX : max(0,currentX-step))
  scroll.contentView.scroll(to:NSPoint(x:x,y:0)); scroll.reflectScrolledClipView(scroll.contentView)
 }
 @objc func manageApps() { showSettings(destination:"apps") }
 func showMenuFailure(_ bundle:String) {
  guard !suspended else { return }
  trayErrorBundle=bundle
  let name=placement.names[bundle] ?? "App"
  var frame=panel.frame
  if let anchor=trayAnchor,let screen=NSScreen.screens.first(where:{ $0.frame.contains(anchor) }) {
   frame=TrayGeometry.frame(anchor:anchor,screen:screen.frame,desiredWidth:380)
  }
  let width=frame.width
  let view=NSVisualEffectView(frame:NSRect(origin:.zero,size:frame.size)); view.material = .popover; view.state = .active
  view.wantsLayer=true; view.layer?.cornerRadius=8
  let message=NSTextField(labelWithString:"\(name) didn’t open.")
  message.font = .systemFont(ofSize:12); message.lineBreakMode = .byTruncatingTail; message.toolTip="\(name) didn’t open. Try again."
  message.frame=NSRect(x:10,y:(frame.height-18)/2,width:max(1,width-85),height:18)
  let retry=TrayButton(title:"Retry",target:self,action:#selector(retryMenu))
  retry.frame=NSRect(x:width-70,y:0,width:60,height:frame.height); retry.isBordered=false
  view.addSubview(message); view.addSubview(retry); panel.contentView=view; panel.keyboardItems=[retry]
  panel.setFrame(frame,display:true); panel.makeKeyAndOrderFront(nil)
 }
 @objc func retryMenu() { if let bundle=trayErrorBundle { revealAndOpen(bundle) } }
 @objc func activate(_ sender: NSButton) {
  guard current.indices.contains(sender.tag) else { return }
  let selected=current[sender.tag].app.processIdentifier
  guard !openingMenu,!ordering.isMoving else { return }
  if let bundle=current[sender.tag].app.bundleIdentifier,hiddenBundles.contains(bundle) {
   revealAndOpen(bundle); return
  }
  guard AXIsProcessTrusted(),let fresh=entries().first(where: { $0.app.processIdentifier == selected }) else {
   showSettings(); return
  }
  forwardClick(fresh)
 }
 func forwardClick(_ fresh:Entry,completion: @escaping () -> Void = {}) {
  guard let bundle=fresh.app.bundleIdentifier else { completion(); return }
  dismissTray()
  let revision=displayRevision
  activation.open(bundle:bundle,display:trayDisplay) { observed in
   if revision == self.displayRevision && !observed { self.showMenuFailure(bundle) }
   completion()
  }
 }
 @objc func closeActiveMenu() {
  guard let bundle=activeMenuBundle else { return }
  visibilityMessage="Closing the app menu…"
  activation.close(bundle:bundle) {
   // The watcher verifies disappearance before hiding the source icon.
   DispatchQueue.main.asyncAfter(deadline:.now()+0.6) {
    if self.activeMenuBundle == bundle { self.visibilityMessage="The menu is still open. Try Escape or click outside." }
    else if self.visibilityMessage == "Closing the app menu…" { self.visibilityMessage="" }
   }
  }
 }
 func stopMenuWatch() { menuWatcher?.invalidate(); menuWatcher=nil; activeMenuBundle=nil }
 func watchMenu(_ bundle:String) {
  stopMenuWatch(); activeMenuBundle=bundle
  guard let app=NSRunningApplication.runningApplications(withBundleIdentifier:bundle).first else { stopMenuWatch(); applyVisibility(); return }
  var surfaces=MenuSurfaceWatch(opened:activation.surfaceWindows)
  menuWatcher=Timer.scheduledTimer(withTimeInterval:0.15,repeats:true) { [weak self] _ in
   guard let self else { return }
   // Watch the actual surfaces opened by the click. A normal window opened
   // later (for example by selecting Settings) must not keep the icon revealed.
   if surfaces.isClosed(visible:MenuEvidence.windows(for:app.processIdentifier),mousePressed:NSEvent.pressedMouseButtons != 0) {
    self.stopMenuWatch()
    if self.visibilityMessage == "Closing the app menu…" || self.visibilityMessage == "The menu is still open. Try Escape or click outside." { self.visibilityMessage="" }
    self.applyVisibility { ok in if ok { self.arrangeControl() } }
   }
  }
 }
 func revealAndOpen(_ bundle:String) {
  openingMenu=true
  stopMenuWatch()
  dismissTray()
  let revision=displayRevision
  applyVisibility(reveal:bundle) { ok in
   guard revision == self.displayRevision else {
    self.openingMenu=false
    if ok && self.canManageVisibility { self.applyVisibility() }
    return
   }
   guard ok else { self.openingMenu=false; self.showSettings(); return }
   self.activation.open(bundle:bundle,display:self.trayDisplay) { observed in
    guard !self.suspended else { self.openingMenu=false; return }
    if observed {
     self.openingMenu=false
     // Keep the actual source icon reachable for a second click while the
     // native menu is open. Rehide only after the menu closes.
     self.watchMenu(bundle)
    } else {
     self.applyVisibility { restored in
      self.openingMenu=false
      guard revision == self.displayRevision else { return }
      if restored { self.showMenuFailure(bundle) }
      else { self.showSettings(destination:"permissions") }
     }
    }
   }
  }
 }
 @objc func removeFromTray(_ sender:NSMenuItem) {
  guard canManageVisibility,!openingMenu,!placementBusy,let bundle=sender.representedObject as? String else { return }
  dismissTray()
  let previous=placement.visible; var next=previous; next.insert(bundle)
  placement.commit(next); placementBusy=true
  applyVisibility { ok in
   self.placementBusy=false
   if ok { self.visibilityMessage=""; self.arrangeControl() }
   else { self.placement.commit(previous); self.showSettings(destination:"permissions") }
   self.refreshSettingsUI()
  }
 }
}
