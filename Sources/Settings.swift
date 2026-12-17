import AppKit
import ApplicationServices
import ServiceManagement

private final class AppListDocument:NSView { override var isFlipped:Bool { true } }

// Supply the actual bundle URL; macOS retains approval and authentication.
final class PermissionAppIcon:NSImageView,NSDraggingSource {
 var appURL=Bundle.main.bundleURL
 override func draw(_ dirtyRect:NSRect) {
  let tile=NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:10,yRadius:10)
  NSColor.controlAccentColor.withAlphaComponent(0.10).setFill(); tile.fill()
  NSColor.controlAccentColor.withAlphaComponent(0.45).setStroke(); tile.lineWidth=1; tile.stroke()
  image?.draw(in:bounds.insetBy(dx:10,dy:10),from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
 }
 override func resetCursorRects() { addCursorRect(bounds,cursor:.openHand) }
 override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay=true }
 override func mouseDown(with event:NSEvent) { }
 override func mouseDragged(with event:NSEvent) {
  let item=NSDraggingItem(pasteboardWriter:appURL as NSURL)
  item.setDraggingFrame(bounds.insetBy(dx:10,dy:10),contents:image)
  beginDraggingSession(with:[item],event:event,source:self)
 }
 func draggingSession(_ session:NSDraggingSession,sourceOperationMaskFor context:NSDraggingContext)->NSDragOperation { .copy }
}

private func label(_ text:String,heading:Bool=false) -> NSTextField {
 let field=NSTextField(wrappingLabelWithString:text)
 field.font = .systemFont(ofSize:heading ? 14 : 13,weight:heading ? .semibold : .regular)
 if !heading { field.textColor = .secondaryLabelColor }
 return field
}
private func stack(_ views:[NSView],horizontal:Bool=false,spacing:CGFloat=12) -> NSStackView {
 let view=NSStackView(views:views); view.orientation=horizontal ? .horizontal : .vertical
 view.alignment=horizontal ? .centerY : .leading; view.spacing=spacing
 view.translatesAutoresizingMaskIntoConstraints=false
 return view
}
private func spacer() -> NSView { let view=NSView(); view.setContentHuggingPriority(.defaultLow,for:.horizontal); return view }

private final class AppRow {
 let view:NSStackView
 let icon=NSImageView()
 let check:NSButton
 let state=label("")
 let forget:NSButton
 var widthConstraint:NSLayoutConstraint?
 init(bundle:String,owner:Controller) {
  icon.imageScaling = .scaleProportionallyDown; icon.setAccessibilityElement(false)
  icon.translatesAutoresizingMaskIntoConstraints=false
  NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant:20),icon.heightAnchor.constraint(equalToConstant:20)])
  check=NSButton(checkboxWithTitle:owner.placement.names[bundle] ?? bundle,target:owner,action:#selector(Controller.changeVisibility(_:)))
  check.identifier=NSUserInterfaceItemIdentifier(bundle)
  check.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
  check.cell?.lineBreakMode = .byTruncatingTail
  state.font = .systemFont(ofSize:11)
  forget=NSButton(title:"Forget",target:owner,action:#selector(Controller.forgetApp(_:)))
  forget.identifier=NSUserInterfaceItemIdentifier(bundle); forget.bezelStyle = .inline
  forget.setAccessibilityLabel("Forget \(check.title)")
  view=stack([icon,check,spacer(),state,forget],horizontal:true,spacing:8)
  view.edgeInsets=NSEdgeInsets(top:6,left:10,bottom:6,right:10)
 }
}

final class SettingsUI:NSObject {
 unowned let owner:Controller
 let window:NSWindow
 let tabs=NSTabView()
 let navigation=NSSegmentedControl(labels:["Apps","General","Permissions"],trackingMode:.selectOne,target:nil,action:nil)
 private let appRows=stack([],spacing:0)
 private var rows=[String:AppRow]()
 private var lastBundles=[String]()
 private let scroll=NSScrollView()
 private let appHelp=label("Choose which apps stay in the menu bar. Everything else appears in SideTray.")
 private let setupHelp=label("New apps are hidden by default. Check the apps you want to keep visible, then start SideTray.")
 private let empty=label("No menu bar apps found. Open one and it will appear here.")
 private let refresh=NSButton(title:"Refresh Apps",target:nil,action:nil)
 private let layoutTitle=label("",heading:true)
 private let layoutHelp=label("")
 private let restore=NSButton(title:"Restore Layout",target:nil,action:nil)
 private var layoutRow:NSStackView!
 private let checkPermissions=NSButton(title:"Retry",target:nil,action:nil)
 private let start=NSButton(title:"Start SideTray",target:nil,action:nil)
 let recorder=ShortcutRecorder()
 private let clear=NSButton(title:"Clear",target:nil,action:nil)
 private let shortcutHelp=label("")
 private let login=NSButton(checkboxWithTitle:"Launch at login",target:nil,action:nil)
 private let loginHelp=label("")
 private let updateStatus=label("")
 private let updateSummary=label("")
 private let updateCheck=NSButton(title:"Check for Updates…",target:nil,action:nil)
 private let updateInstall=NSButton(title:"Install and Relaunch",target:nil,action:nil)
 private let updateCancel=NSButton(title:"Cancel Download",target:nil,action:nil)
 private let updateAutomatic=NSButton(checkboxWithTitle:"Download updates automatically",target:nil,action:nil)
 private let setupTitle=label("",heading:true)
 private let setupDescription=label("")
 private let controlHelp=label("")
 private let permissionApp=PermissionAppIcon()
 private var permissionDragRow:NSStackView!
 private let revealApp=NSButton(title:"Show App in Finder",target:nil,action:nil)
 private let controlState=label("",heading:true)
 private let dataState=label("",heading:true)
 private let controlOpen=NSButton(title:"Open System Settings…",target:nil,action:nil)
 private let dataOpen=NSButton(title:"Open System Settings…",target:nil,action:nil)
 private let dataHelp=label("")
 private let accessHelp=label("")
 private let permissionDetail=label("Full Disk Access includes protected files. SideTray uses it to save and restore menu bar settings. It gets icons from each app without recording your screen.")
 private let details=NSButton(title:"Permission details",target:nil,action:nil)
 private var expanded=false
 private let next=NSButton(title:"Choose Apps…",target:nil,action:nil)
 private let message=label("")
 private var selected="apps"

 init(owner:Controller) {
  self.owner=owner
  window=NSWindow(contentRect:NSRect(x:0,y:0,width:500,height:390),styleMask:[.titled,.closable],backing:.buffered,defer:false)
  super.init()
  window.title="SideTray Settings"; window.isReleasedWhenClosed=false; window.center()
  let root=NSView(); window.contentView=root
  navigation.target=self; navigation.action=#selector(selectPane); navigation.selectedSegment=0; navigation.segmentStyle = .texturedRounded
  tabs.tabViewType = .noTabsNoBorder; tabs.translatesAutoresizingMaskIntoConstraints=false
  func page(_ id:String,_ content:NSView) {
   let wrapper=NSView(); wrapper.addSubview(content); content.translatesAutoresizingMaskIntoConstraints=false
   NSLayoutConstraint.activate([content.leadingAnchor.constraint(equalTo:wrapper.leadingAnchor),content.trailingAnchor.constraint(equalTo:wrapper.trailingAnchor),content.topAnchor.constraint(equalTo:wrapper.topAnchor)])
   if id == "general" { content.bottomAnchor.constraint(lessThanOrEqualTo:wrapper.bottomAnchor).isActive=true }
   else { content.bottomAnchor.constraint(equalTo:wrapper.bottomAnchor).isActive=true }
   let item=NSTabViewItem(identifier:id); item.view=wrapper; tabs.addTabViewItem(item)
  }
  func column(_ views:[NSView]) -> NSStackView {
   let result=stack(views)
   for view in views where !(view is NSButton) { view.widthAnchor.constraint(equalTo:result.widthAnchor).isActive=true }
   return result
  }
  scroll.hasVerticalScroller=true; scroll.autohidesScrollers=true
  scroll.borderType = .bezelBorder
  scroll.backgroundColor = .controlBackgroundColor
  let document=AppListDocument(); document.translatesAutoresizingMaskIntoConstraints=false
  document.addSubview(appRows); scroll.documentView=document
  NSLayoutConstraint.activate([
   document.widthAnchor.constraint(equalTo:scroll.contentView.widthAnchor),
   appRows.leadingAnchor.constraint(equalTo:document.leadingAnchor),appRows.trailingAnchor.constraint(equalTo:document.trailingAnchor),
   appRows.topAnchor.constraint(equalTo:document.topAnchor),appRows.bottomAnchor.constraint(equalTo:document.bottomAnchor)
  ])
  refresh.target=owner; refresh.action=#selector(Controller.refreshSettings)
  start.target=owner; start.action=#selector(Controller.finishSetup)
  restore.target=owner; restore.action=#selector(Controller.recheckPermissions)
  restore.setContentCompressionResistancePriority(.required,for:.horizontal)
  let status=stack([layoutTitle,layoutHelp],spacing:3)
  layoutHelp.widthAnchor.constraint(equalTo:status.widthAnchor).isActive=true
  layoutRow=stack([status,spacer(),restore],horizontal:true)
  let list=NSView()
  list.addSubview(scroll); list.addSubview(empty)
  scroll.translatesAutoresizingMaskIntoConstraints=false; empty.translatesAutoresizingMaskIntoConstraints=false
  NSLayoutConstraint.activate([
   scroll.leadingAnchor.constraint(equalTo:list.leadingAnchor),scroll.trailingAnchor.constraint(equalTo:list.trailingAnchor),
   scroll.topAnchor.constraint(equalTo:list.topAnchor),scroll.bottomAnchor.constraint(equalTo:list.bottomAnchor),
   empty.centerYAnchor.constraint(equalTo:list.centerYAnchor),empty.centerXAnchor.constraint(equalTo:list.centerXAnchor),
   empty.widthAnchor.constraint(lessThanOrEqualTo:list.widthAnchor,constant:-20)
  ])
  let apps=column([layoutRow,label("Show in Menu Bar",heading:true),appHelp,setupHelp,list,stack([spacer(),refresh,start],horizontal:true)])
  scroll.heightAnchor.constraint(greaterThanOrEqualToConstant:100).isActive=true
  scroll.setContentHuggingPriority(.defaultLow,for:.vertical)
  let fill=list.heightAnchor.constraint(equalTo:apps.heightAnchor); fill.priority = .init(1); fill.isActive=true
  page("apps",apps)

  recorder.began={ [weak owner,weak self] in owner?.shortcut.unregister(); self?.shortcutHelp.stringValue="Press your combination. Escape cancels." }
  recorder.validation={ [weak self] text in self?.shortcutHelp.stringValue=text }
  recorder.finished={ [weak owner,weak self] choice in
   if let choice { ShortcutChoice.save(choice) }
   owner?.registerShortcut(); self?.updateShortcut()
  }
  recorder.widthAnchor.constraint(equalToConstant:170).isActive=true
  clear.target=self; clear.action=#selector(clearShortcut); clear.bezelStyle = .rounded; clear.controlSize = .small
  login.target=owner; login.action=#selector(Controller.changeLogin(_:))
  updateCheck.target=self; updateCheck.action=#selector(checkUpdates)
  updateInstall.target=self; updateInstall.action=#selector(installUpdate)
  updateCancel.target=self; updateCancel.action=#selector(cancelUpdate)
  updateAutomatic.target=self; updateAutomatic.action=#selector(changeAutomaticUpdates)
  updateSummary.maximumNumberOfLines=6
  updateSummary.lineBreakMode = .byTruncatingTail
  let general=column([login,loginHelp,NSBox.separator(),
    stack([label("Open SideTray",heading:true),spacer(),recorder,clear],horizontal:true),shortcutHelp,
    NSBox.separator(),label("Updates",heading:true),updateAutomatic,updateStatus,updateSummary,
    stack([spacer(),updateCancel,updateCheck,updateInstall],horizontal:true)])
  page("general",general)

  controlOpen.target=owner; controlOpen.action=#selector(Controller.openPermissions)
  revealApp.target=owner; revealApp.action=#selector(Controller.showPermissionApp)
  dataOpen.target=owner; dataOpen.action=#selector(Controller.openMenuDataPermissions)
  permissionApp.image=Controller.bundledIcon
  permissionApp.imageScaling = .scaleProportionallyDown
  permissionApp.toolTip="Drag SideTray into the Device Control or Full Disk Access list in System Settings."
  permissionApp.setAccessibilityLabel("SideTray app — drag into the permission list")
  permissionApp.translatesAutoresizingMaskIntoConstraints=false
  NSLayoutConstraint.activate([permissionApp.widthAnchor.constraint(equalToConstant:56),permissionApp.heightAnchor.constraint(equalToConstant:56)])
  permissionDragRow=stack([permissionApp,stack([label("Drag SideTray to add it",heading:true),label("Missing from the list? Drag the highlighted icon into the permission list in System Settings, then turn it on.")],spacing:4)],horizontal:true,spacing:12)
  details.target=self; details.action=#selector(toggleDetails)
  details.isBordered=false; details.imagePosition = .imageLeading
  details.font = .systemFont(ofSize:12); details.contentTintColor = .secondaryLabelColor
  next.target=self; next.action=#selector(chooseApps)
  checkPermissions.target=owner; checkPermissions.action=#selector(Controller.recheckPermissions)
  let permissions=column([setupTitle,setupDescription,stack([controlState,spacer(),controlOpen],horizontal:true),controlHelp,NSBox.separator(),stack([dataState,spacer(),dataOpen],horizontal:true),dataHelp,permissionDragRow,revealApp,accessHelp,details,permissionDetail,stack([next,spacer(),checkPermissions],horizontal:true)])
  let permissionScroll=NSScrollView(); permissionScroll.hasVerticalScroller=true; permissionScroll.autohidesScrollers=true; permissionScroll.drawsBackground=false
  let permissionDoc=AppListDocument(); permissionDoc.translatesAutoresizingMaskIntoConstraints=false
  permissionDoc.addSubview(permissions); permissionScroll.documentView=permissionDoc
  NSLayoutConstraint.activate([permissionDoc.widthAnchor.constraint(equalTo:permissionScroll.contentView.widthAnchor),permissions.leadingAnchor.constraint(equalTo:permissionDoc.leadingAnchor),permissions.trailingAnchor.constraint(equalTo:permissionDoc.trailingAnchor),permissions.topAnchor.constraint(equalTo:permissionDoc.topAnchor),permissions.bottomAnchor.constraint(equalTo:permissionDoc.bottomAnchor)])
  page("permissions",permissionScroll)

  let about=NSButton(image:NSImage(systemSymbolName:"info.circle",accessibilityDescription:"About SideTray")!,target:owner,action:#selector(Controller.openAbout)); about.isBordered=false; about.toolTip="About SideTray"; about.setAccessibilityLabel("About SideTray")
  about.setContentHuggingPriority(.required,for:.horizontal)
  let appIcon=NSImageView(); appIcon.imageScaling = .scaleProportionallyDown
  appIcon.image=Controller.bundledIcon
  appIcon.setAccessibilityElement(false)
  appIcon.translatesAutoresizingMaskIntoConstraints=false
  NSLayoutConstraint.activate([appIcon.widthAnchor.constraint(equalToConstant:28),appIcon.heightAnchor.constraint(equalToConstant:28)])
  let header=stack([appIcon,spacer(),navigation,spacer(),about],horizontal:true)
  navigation.centerXAnchor.constraint(equalTo:header.centerXAnchor).isActive=true
  let body=column([header,NSBox.separator(),tabs,message]); root.addSubview(body)
  NSLayoutConstraint.activate([body.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:24),body.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-24),body.topAnchor.constraint(equalTo:root.topAnchor,constant:18),body.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-16)])
  tabs.setContentHuggingPriority(.defaultLow,for:.vertical)
  tabs.heightAnchor.constraint(greaterThanOrEqualToConstant:100).isActive=true
  message.setContentCompressionResistancePriority(.required,for:.vertical)
 }
 #if SIDETRAY_PERMISSION_JOURNEY
 func nextForPermissionTestDisabled() { next.isHidden=true; navigation.isHidden=true; start.isEnabled=false }
 #endif
 func select(_ requested:String?) {
  selected=SetupProgress.pane(requested:requested,remembered:selected)
  navigation.selectedSegment=["apps","general","permissions"].firstIndex(of:selected) ?? 0
  tabs.selectTabViewItem(withIdentifier:selected)
  owner.settingsTab=selected
  recorder.cancel()
 }
 @objc private func selectPane() { select(["apps","general","permissions"][navigation.selectedSegment]); update() }
 @objc private func chooseApps() { select("apps"); update() }
 @objc private func clearShortcut() { recorder.cancel(); ShortcutChoice.save(nil); owner.registerShortcut(); updateShortcut() }
 @objc private func toggleDetails() { expanded.toggle(); update() }
 func restoreFocus(_ bundle:String) { if window.isKeyWindow,let row=rows[bundle] { window.makeFirstResponder(row.check) } }
 @objc private func checkUpdates() { owner.updates.check() }
 @objc private func installUpdate() { owner.updates.install() }
 @objc private func cancelUpdate() { owner.updates.cancelDownload() }
 @objc private func changeAutomaticUpdates() { owner.updates.automatic=updateAutomatic.state == .on; updateUpdates() }
 func updateUpdates() {
  let updater=owner.updates
  updateStatus.stringValue=updater.message == Updates.idleMessage
   ? (updater.automatic ? "SideTray checks daily. Choose Install and Relaunch when you’re ready." : "Check for updates manually whenever you like.")
   : updater.message
  updateSummary.stringValue=updater.candidate?.summary ?? ""
  updateSummary.isHidden=updateSummary.stringValue.isEmpty
  updateSummary.toolTip=updater.candidate?.summary
  updateAutomatic.state=updater.automatic ? .on : .off
  updateCheck.isHidden=updater.candidate != nil || updater.installing
  updateCheck.isEnabled = !updater.busy
  updateInstall.isHidden=updater.candidate == nil
  updateInstall.isEnabled = !updater.installing && !updater.busy
  updateCancel.isHidden = !updater.busy || !updater.message.hasPrefix("Downloading")
  if selected == "general" { fitWindow() }
 }
 func updateMessage() {
  message.stringValue=owner.visibilityMessage
  message.isHidden=owner.visibilityMessage.isEmpty || selected == "general"
 }
 func updateShortcut() {
  guard !recorder.recording else { return }
  let choice=ShortcutChoice.load(); recorder.title=shortcutTitle(choice)
  clear.isEnabled=choice != nil
  shortcutHelp.stringValue=owner.shortcut.error ?? (choice == nil ? "Shortcut off. Click Record Shortcut to set one." : "Click the shortcut to change it. Escape closes the tray.")
 }
 // Keep the title bar stationary as the selected page changes. Long setup
 // instructions have their own scroll view, including on compact screens.
 private func fitWindow() {
  let height:CGFloat
  switch selected {
  case "permissions":
   let compact=owner.accessReady && !owner.setupPending
   height=compact ? (expanded ? 390 : 230) : 500
  case "general": height=updateSummary.isHidden ? 350 : 470
  default: height=layoutRow.isHidden ? 390 : 450
  }
  var frame=window.frame
  let target=window.frameRect(forContentRect:NSRect(x:0,y:0,width:500,height:height)).height
  guard abs(frame.height-target)>0.5 else { return }
  frame.origin.y += frame.height-target
  frame.size.height=target
  window.setFrame(window.constrainFrameRect(frame,to:window.screen),display:window.isVisible)
 }
 func update() {
  updateShortcut(); updateUpdates()
  let loginStatus=SMAppService.mainApp.status
  login.state=loginStatus == .enabled ? .on : .off
  loginHelp.stringValue="Approve SideTray in macOS Login Items to finish enabling it."
  loginHelp.isHidden=loginStatus != .requiresApproval
  let granted=owner.controlAccessGranted, dataReady=owner.menuDataReadable
  let needsPermission = !granted || owner.menuDataAccess == .permissionRequired
  let recovering = !owner.setupPending && owner.permissionRecovery.isActive && !owner.accessReady
  // Recovery gates menu placement, not maintenance such as installing updates.
  navigation.isHidden=false
  navigation.setEnabled(!recovering,forSegment:0)
  if recovering && selected == "apps" { select("permissions") }
  window.title=owner.setupPending ? "Set Up SideTray" : recovering && needsPermission && selected == "permissions" ? "Restore access to SideTray" : "SideTray Settings"
  setupTitle.stringValue=owner.setupPending ? "Set Up SideTray" : (owner.accessReady ? "Permissions granted" : needsPermission ? "Access needed" : "Connecting to menu bar settings")
  if owner.recoveryBlocked { setupTitle.stringValue="Recovery needs attention" }
  setupDescription.stringValue = !owner.isInstalled ? "Move SideTray to Applications and open it there to continue." : owner.setupPending ? "Grant access, then choose which apps stay visible. Your menu bar won’t change until you start SideTray." : "Restore the missing access below. Your app choices are saved."
  setupDescription.isHidden = !owner.setupPending && owner.accessReady
  controlState.stringValue=granted ? "✓ Device Control" : "1. Device Control"
  dataState.stringValue=dataReady ? "✓ Full Disk Access" : owner.menuDataAccess == .checking ? "Checking settings access…" : owner.menuDataAccess == .unavailable ? "Settings unavailable" : "2. Full Disk Access"
  if owner.menuDataAccess == .unsupported { dataState.stringValue="macOS not supported" }
  controlState.textColor=granted ? .secondaryLabelColor : .labelColor
  dataState.textColor=dataReady ? .secondaryLabelColor : .labelColor
  controlOpen.title = granted ? "Open System Settings…" : "Request Access…"
  dataOpen.title = dataReady ? "Open System Settings…" : "Request Access…"
  controlOpen.isEnabled=owner.isInstalled
  controlHelp.stringValue = "Lets SideTray find and open your apps’ menu bar items."
  permissionDragRow.isHidden = !needsPermission
  revealApp.isHidden = permissionDragRow.isHidden || !expanded
  controlOpen.isHidden=recovering ? granted : granted && !expanded
  dataOpen.isHidden = owner.menuDataAccess != .permissionRequired && (!dataReady || recovering || !expanded)
  dataHelp.stringValue=dataReady ? "Lets SideTray hide and restore menu bar icons." :
   "macOS grants broad file access. SideTray uses it to save and restore menu bar settings."
  if !owner.setupPending && owner.menuDataAccess == .permissionRequired && owner.menuSwitches.hasRecoveryRecord {
   dataHelp.stringValue="SideTray needs Full Disk Access to restore your hidden icons. Choose Quit & Reopen if asked."
  }
  if owner.menuDataAccess == .unavailable {
   dataHelp.stringValue="SideTray couldn’t read the menu bar settings. Try again before changing permissions."
  } else if owner.menuDataAccess == .checking { dataHelp.stringValue="Checking access to macOS menu bar settings." }
  else if owner.menuDataAccess == .unsupported { dataHelp.stringValue="This build enables macOS 26 and 27. SideTray will not change menu bar settings on another major version. Install a compatible SideTray update." }
  if dataReady && granted && !owner.recoveryHelperRunning && (!owner.setupPending || owner.setupReadiness.state == .exhausted) { dataHelp.stringValue="Access is granted. The recovery helper is not running; choose Retry." }
  accessHelp.isHidden = !needsPermission
  accessHelp.stringValue=owner.setupPending
   ? "Enable SideTray in each list and approve with Touch ID or your password if asked. Choose Quit & Reopen if macOS asks."
   : "Already enabled? An updated beta may need a new grant. Remove SideTray from the affected list with −, then use + to add it from Applications. Quit and reopen SideTray. Your app choices are kept."
  if !needsPermission && !owner.accessReady { setupDescription.stringValue="Your app choices are saved. Check the status below before changing permissions." }
  if recovering {
   setupTitle.stringValue="Restore access to SideTray"
   setupDescription.isHidden=false
   setupDescription.stringValue="macOS needs you to approve SideTray again. Your app choices are saved and will resume when access is ready."
   accessHelp.stringValue="If SideTray is already enabled, remove it with − and add it from Applications with +. Choose Quit & Reopen if macOS asks."
   if !needsPermission {
    let needsAttention=owner.permissionRecovery.state == .needsAttention || owner.recoveryBlocked || !owner.recoveryHelperRunning
    setupTitle.stringValue = !dataReady ? "Menu bar settings unavailable" : needsAttention ? "Your menu bar needs attention" : "Restoring your menu bar…"
    setupDescription.stringValue = !dataReady
     ? "Your app choices are saved. Check the settings status below, then try again."
     : needsAttention ? "Access is restored, but the saved layout could not be applied. Check the message below, then try again."
     : "Access is restored. SideTray is reconnecting and applying your saved app choices."
   }
  }
  details.image=NSImage(systemSymbolName:expanded ? "chevron.down" : "chevron.right",accessibilityDescription:nil)
  details.setAccessibilityLabel(expanded ? "Hide permission details" : "Show permission details")
  controlHelp.isHidden=granted && !expanded
  dataHelp.isHidden=dataReady && !expanded && (owner.recoveryHelperRunning || owner.setupPending)
  layoutRow.isHidden = !owner.layoutNeedsAttention
  let restoring=owner.wakeRecovery.isActive || owner.permissionRecovery.state == .resuming
  restore.isHidden=restoring
  restore.isEnabled = !owner.checkingPermissions && !owner.placementBusy
  if restoring || owner.awaitingMenuReturn {
   layoutTitle.stringValue=restoring ? "Restoring your menu bar…" : "Waiting for the menu bar"
   layoutHelp.stringValue="SideTray will apply your choices when the menu bar is ready."
  } else if !owner.unhiddenApps.isEmpty && owner.canManageVisibility {
   layoutTitle.stringValue=owner.unhiddenApps.count == 1 ? "One app stayed visible" : "Some apps stayed visible"
   layoutHelp.stringValue="Your other apps are arranged as requested."
  } else {
   layoutTitle.stringValue="Layout paused"
   layoutHelp.stringValue="Your choices are saved. Restore them when the menu bar is available."
  }
  if owner.layoutNeedsAttention && !restoring {
   setupDescription.isHidden=false
   setupDescription.stringValue="Manage your menu bar layout in Apps."
  }
  permissionDetail.isHidden = !expanded
  if owner.setupPending && owner.accessReady && !owner.setupReadiness.isActive {
   setupTitle.stringValue="Permissions granted"
   setupDescription.stringValue="Choose which apps stay visible before you start SideTray."
  }
  if owner.setupPending && owner.setupReadiness.isActive {
   setupTitle.stringValue="Connecting to the menu bar…"
   setupDescription.isHidden=false
   setupDescription.stringValue="Your permissions are granted. SideTray is preparing to start."
  }
  next.isHidden = !owner.setupPending; next.isEnabled=owner.accessReady && !owner.visibilityPaused && !owner.wakeRecovery.isActive && !owner.setupReadiness.isActive
  setupHelp.isHidden = !owner.setupPending
  if owner.accessReady { appHelp.stringValue="Checked apps stay visible. The rest appear in SideTray." }
  else if needsPermission { appHelp.stringValue="Allow access in Permissions to choose your apps." }
  else { appHelp.stringValue="Check the menu bar connection in Permissions." }
  appHelp.isHidden=owner.setupPending || !layoutRow.isHidden
  start.isHidden = !owner.setupPending; start.isEnabled=owner.accessReady && !owner.visibilityPaused && !owner.wakeRecovery.isActive && !owner.setupReadiness.isActive && !owner.placementBusy
  refresh.isHidden=owner.setupPending; refresh.isEnabled = !owner.placementBusy
  checkPermissions.isHidden = needsPermission || owner.wakeRecovery.isActive || owner.setupReadiness.isActive ||
   owner.permissionRecovery.state == .resuming || owner.accessReady
  checkPermissions.isEnabled = !owner.checkingPermissions && !owner.setupReadiness.isActive && owner.permissionRecovery.state != .resuming
  if !owner.menuManagementSupported {
   window.title="SideTray Settings"
   navigation.setEnabled(false,forSegment:0)
   if selected == "apps" { select("permissions") }
   setupTitle.stringValue="macOS compatibility"
   setupDescription.isHidden=false; setupDescription.stringValue=PlatformCompatibility.unsupportedMessage
   controlState.isHidden=true; controlOpen.isHidden=true; controlHelp.isHidden=true
   dataState.stringValue="Menu bar management unavailable"
   dataHelp.stringValue=owner.menuSwitches.hasRecoveryRecord
    ? "A recovery record from an earlier system is saved. SideTray cannot safely restore it on this macOS version. If icons remain hidden, use macOS menu bar settings to show them."
    : "SideTray will leave your menu bar unchanged. Additional permissions will not enable support."
   dataOpen.isHidden=true; permissionDragRow.isHidden=true; revealApp.isHidden=true
   accessHelp.isHidden=true; details.isHidden=true; permissionDetail.isHidden=true
   next.isHidden=true; start.isHidden=true; setupHelp.isHidden=true; refresh.isHidden=true; checkPermissions.isHidden=true
  } else { controlState.isHidden=false; details.isHidden=false }
  updateMessage()
  fitWindow()
  guard selected == "apps" else { return }
  let entries=owner.availableEntries()
  for e in entries { if let bundle=e.app.bundleIdentifier { owner.placement.remember(e.app.localizedName ?? bundle,for:bundle) } }
  let bundles=Set(entries.compactMap { $0.app.bundleIdentifier }).union(owner.placement.names.keys).union(owner.placement.visible).filter { !$0.hasPrefix("com.apple.") && $0 != Bundle.main.bundleIdentifier }.sorted { (owner.placement.names[$0] ?? $0).localizedStandardCompare(owner.placement.names[$1] ?? $1) == .orderedAscending }
  owner.listBundles=bundles
  if bundles != lastBundles {
   let oldPosition=scroll.contentView.bounds.origin
   let focused=(window.firstResponder as? NSView)?.identifier
   for view in appRows.arrangedSubviews { appRows.removeArrangedSubview(view); view.removeFromSuperview() }
   rows=rows.filter { bundles.contains($0.key) }
   for bundle in bundles {
    let row=rows[bundle] ?? AppRow(bundle:bundle,owner:owner); rows[bundle]=row
    appRows.addArrangedSubview(row.view)
    if row.widthConstraint == nil { row.widthConstraint=row.view.widthAnchor.constraint(equalTo:appRows.widthAnchor) }
    row.widthConstraint?.isActive=true
   }
   lastBundles=bundles
   scroll.contentView.scroll(to:oldPosition); scroll.reflectScrolledClipView(scroll.contentView)
   if let focused,let row=rows[focused.rawValue] { window.makeFirstResponder(row.check) }
  }
  for (index,bundle) in bundles.enumerated() {
   guard let row=rows[bundle] else { continue }
   let app=NSRunningApplication.runningApplications(withBundleIdentifier:bundle).first
   let url=NSWorkspace.shared.urlForApplication(withBundleIdentifier:bundle)
   var running=app != nil
   let installed=url != nil
   row.icon.image=app?.icon ?? url.map { NSWorkspace.shared.icon(forFile:$0.path) }
    ?? NSImage(systemSymbolName:"square.dashed",accessibilityDescription:nil)
   #if SIDETRAY_UX_FIXTURE && !SIDETRAY_PERMISSION_JOURNEY
   if let symbol=owner.fixtureAppIcons[bundle] {
    running=true; row.icon.image=NSImage(systemSymbolName:symbol,accessibilityDescription:nil)
   }
   #endif
   row.check.title=owner.placement.names[bundle] ?? bundle
   row.check.toolTip=row.check.title+" — Check to keep in the menu bar."
   row.check.tag=index; row.check.state=owner.placement.visible.contains(bundle) ? .on : .off
   row.check.isEnabled=(owner.setupPending ? owner.accessReady : owner.canManageVisibility) && !owner.placementBusy && !owner.openingMenu
   row.state.stringValue=running ? "" : installed ? "Not running" : "Unavailable"
   if running && !owner.setupPending {
    if owner.unhiddenApps.contains(bundle) { row.state.stringValue="Still visible" }
    else if owner.sharedVisible.contains(bundle) && !owner.placement.visible.contains(bundle) { row.state.stringValue="Shares a visible icon" }
   }
   row.forget.isHidden=running || installed; row.forget.isEnabled = !owner.placementBusy
  }
  empty.isHidden = !bundles.isEmpty
  scroll.isHidden=bundles.isEmpty
 }

}

private extension NSBox {
 static func separator() -> NSBox { let box=NSBox(); box.boxType = .separator; return box }
}

extension Controller {
 var layoutNeedsAttention:Bool {
  !setupPending && accessReady && (visibilityPaused || permissionRecovery.isActive ||
    wakeRecovery.isActive || (!unhiddenApps.isEmpty && canManageVisibility))
 }
 @objc func openAbout() {
  let paragraph=NSMutableParagraphStyle(); paragraph.alignment = .center; paragraph.lineSpacing=2
  let credits=NSMutableAttributedString(string:"Author\nSamih Soylu\nmail@samihsoylu.nl",attributes:[.font:NSFont.systemFont(ofSize:12),.foregroundColor:NSColor.labelColor,.paragraphStyle:paragraph])
  credits.addAttribute(.font,value:NSFont.systemFont(ofSize:15,weight:.semibold),range:NSRange(location:0,length:6))
  var options:[NSApplication.AboutPanelOptionKey:Any]=[
   .applicationName:"SideTray",
   .credits:credits
  ]
  if let image=Controller.bundledIcon {
   options[.applicationIcon]=image
  }
  NSApp.activate(ignoringOtherApps:true)
  NSApp.orderFrontStandardAboutPanel(options:options)
 }
 func showSettings(destination:String?=nil) {
  dismissTray()
  if settingsUI == nil { settingsUI=SettingsUI(owner:self); settings=settingsUI?.window }
  settingsUI?.select(destination ?? (layoutNeedsAttention ? "apps" : permissionRecovery.isActive ? "permissions" : nil)); settingsUI?.update()
  settings?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true)
  #if !SIDETRAY_UX_FIXTURE || SIDETRAY_PERMISSION_JOURNEY
  DispatchQueue.main.async { [weak self] in self?.advancePermissionSetup() }
  #endif
 }
 func refreshSettingsUI() {
  if settings?.isVisible == true { settingsUI?.update() }
  DispatchQueue.main.async { [weak self] in self?.flushPendingTrayOpen(); self?.scheduleControlArrangement() }
 }
 @objc func forgetApp(_ sender:NSButton) {
  guard !placementBusy,let bundle=sender.identifier?.rawValue,
    NSRunningApplication.runningApplications(withBundleIdentifier:bundle).isEmpty,
    NSWorkspace.shared.urlForApplication(withBundleIdentifier:bundle) == nil else { return }
  placement.forget(bundle); refreshSettingsUI()
 }
}
