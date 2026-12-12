import AppKit
import ApplicationServices

func attribute(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
 var value: CFTypeRef?
 guard AXUIElementCopyAttributeValue(e,key as CFString,&value) == .success else { return nil }
 return value
}
func children(_ e: AXUIElement) -> [AXUIElement] { attribute(e,kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func rectAttribute(_ element:AXUIElement) -> CGRect? {
 guard let value=attribute(element,"AXFrame"),CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
 var rect=CGRect.zero
 return AXValueGetValue(value as! AXValue,.cgRect,&rect) ? rect : nil
}
func statusItemOwner(at point:CGPoint) -> pid_t? {
 let root=AXUIElementCreateSystemWide()
 AXUIElementSetMessagingTimeout(root,0.1)
 var hit:AXUIElement?
 guard AXUIElementCopyElementAtPosition(root,Float(point.x),Float(point.y),&hit) == .success,let hit else { return nil }
 let role=attribute(hit,kAXRoleAttribute) as? String
 guard role == kAXMenuBarItemRole || role == kAXButtonRole else { return nil }
 var owner:pid_t=0; AXUIElementGetPid(hit,&owner)
 return owner
}
func verifiedStatusPoint(frame:CGRect,pid:pid_t) -> CGPoint? {
 // Resolve drawing/AX layout differences without sending input to another app.
 for offset:CGFloat in [0,-4,4,-8,8,-16,16,-24,24,-32,32,-40,40,-48,48,-64,64] {
  let point=CGPoint(x:frame.midX+offset,y:frame.midY)
  if statusItemOwner(at:point) == pid { return point }
 }
 return nil
}
struct Entry { let app: NSRunningApplication; let element: AXUIElement; let frame:CGRect? }
func entries(from slots:[BarSlot] = barSlots()) -> [Entry] {
 var seen=Set<pid_t>()
 return slots.compactMap { slot in
  guard slot.pid != ProcessInfo.processInfo.processIdentifier,seen.insert(slot.pid).inserted,
        let app=NSRunningApplication(processIdentifier:slot.pid) else { return nil }
  return Entry(app:app,element:slot.element,frame:slot.frame)
 }
}

extension Controller {
 func availableEntries(from slots:[BarSlot]?=nil) -> [Entry] {
  #if SIDETRAY_UX_FIXTURE
  return [] // Presentation tests must never query other apps through Accessibility.
  #else
  guard menuManagementSupported,controlAccessGranted else { return [] }
  var found=entries(from:slots ?? barSlots(discovery:discovery))
  let observed=Set(found.map { $0.app.processIdentifier })
  for app in NSWorkspace.shared.runningApplications {
   guard let bundle=app.bundleIdentifier,!bundle.hasPrefix("com.apple."),bundle != Bundle.main.bundleIdentifier,
         !placement.visible.contains(bundle),!observed.contains(app.processIdentifier) else { continue }
   let root=AXUIElementCreateApplication(app.processIdentifier)
   if placement.names[bundle] != nil {
    // A known menu app stays reachable even if hiding removes AXExtrasMenuBar.
    // This is an identity only; activation resolves a real button after reveal.
    found.append(Entry(app:app,element:root,frame:nil))
   } else {
    // Ordinary running apps and helpers are not automatically menu bar apps.
    guard discovery.shouldProbe(app.processIdentifier,bundle:bundle) else { continue }
    AXUIElementSetMessagingTimeout(root,0.15)
    if let value=attribute(root,kAXExtrasMenuBarAttribute),CFGetTypeID(value) == AXUIElementGetTypeID(),let item=children(value as! AXUIElement).first {
     found.append(Entry(app:app,element:item,frame:nil))
    } else { discovery.recordMiss(app.processIdentifier,bundle:bundle) }
   }
  }
  var seen=Set<String>()
  return found.filter { entry in
   guard let bundle=entry.app.bundleIdentifier else { return false }
   guard !bundle.hasPrefix("com.apple."),bundle != Bundle.main.bundleIdentifier else { return false }
   return seen.insert(bundle).inserted
  }.sorted { ($0.app.localizedName ?? "") < ($1.app.localizedName ?? "") }
  #endif
 }
 func rememberMenuApps(_ slots:[BarSlot]) {
  for slot in slots where !slot.bundle.hasPrefix("com.apple.") && slot.bundle != Bundle.main.bundleIdentifier {
   if let app=NSRunningApplication(processIdentifier:slot.pid) {
    placement.remember(app.localizedName ?? slot.bundle,for:slot.bundle)
   }
  }
 }
}
