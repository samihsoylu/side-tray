import AppKit
import ApplicationServices

struct BarSlot {
 let bundle:String
 let pid:pid_t
 let frame:CGRect
 let element:AXUIElement
}

func barSlots(discovery:DiscoveryPolicy?=nil) -> [BarSlot] {
 guard AXIsProcessTrusted() else { return [] }
 if PlatformCompatibility.currentBackend == .controlCenter26 { return legacyBarSlots(discovery:discovery) }
 guard PlatformCompatibility.currentBackend == .controlCenter27,let agent=NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.MenuBarAgent").first else { return [] }
 let root=AXUIElementCreateApplication(agent.processIdentifier)
 AXUIElementSetMessagingTimeout(root,0.1)
 var slots=[BarSlot]()
 for window in children(root) where attribute(window,kAXRoleAttribute) as? String == kAXWindowRole {
  for wrapper in children(window) {
   guard let frame=rectAttribute(wrapper),frame.width>0,frame.height>0 else { continue }
   for child in children(wrapper) {
    // Some MenuBarAgent windows contain AXApplication references. Those are
    // discovery placeholders, not the rendered and actionable status button.
    let role=attribute(child,kAXRoleAttribute) as? String
    guard role == kAXButtonRole || role == kAXMenuBarItemRole else { continue }
    var pid:pid_t=0; AXUIElementGetPid(child,&pid)
    guard pid != agent.processIdentifier,let bundle=NSRunningApplication(processIdentifier:pid)?.bundleIdentifier else { continue }
    slots.append(BarSlot(bundle:bundle,pid:pid,frame:frame,element:child)); break
   }
  }
 }
 return slots
}

/// Tahoe exposes status items through each app's extras menu bar rather
/// than the consolidated MenuBarAgent hierarchy. Keep these paths separate.
private func legacyBarSlots(discovery:DiscoveryPolicy?) -> [BarSlot] {
 var result=[BarSlot]()
 for app in NSWorkspace.shared.runningApplications {
  guard let bundle=app.bundleIdentifier, discovery?.shouldProbe(app.processIdentifier,bundle:bundle) != false else { continue }
  let root=AXUIElementCreateApplication(app.processIdentifier)
  AXUIElementSetMessagingTimeout(root,0.1)
  guard let extras=attribute(root,kAXExtrasMenuBarAttribute),CFGetTypeID(extras) == AXUIElementGetTypeID() else {
   if app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
    discovery?.recordMiss(app.processIdentifier,bundle:bundle)
   }
   continue
  }
  for child in children(extras as! AXUIElement) {
   let role=attribute(child,kAXRoleAttribute) as? String
   guard role == kAXMenuBarItemRole || role == kAXButtonRole,
         let frame=legacyStatusFrame(child),frame.width>0,frame.height>0 else { continue }
   var pid:pid_t=0; AXUIElementGetPid(child,&pid)
   guard pid == app.processIdentifier else { continue }
   // Hidden/offscreen AX placeholders must not be counted as visible icons.
   guard verifiedStatusPoint(frame:frame,pid:pid) != nil else { continue }
   result.append(BarSlot(bundle:bundle,pid:pid,frame:frame,element:child))
  }
 }
 return result
}
private func legacyStatusFrame(_ element:AXUIElement) -> CGRect? {
 if let frame=rectAttribute(element) { return frame }
 guard let position=attribute(element,kAXPositionAttribute),CFGetTypeID(position) == AXValueGetTypeID(),
       let size=attribute(element,kAXSizeAttribute),CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
 var point=CGPoint.zero,dimensions=CGSize.zero
 guard AXValueGetValue(position as! AXValue,.cgPoint,&point),AXValueGetValue(size as! AXValue,.cgSize,&dimensions) else { return nil }
 return CGRect(origin:point,size:dimensions)
}

/// Reorders only SideTray's separator. Important app icons retain their order.
final class MenuBarOrdering {
 private(set) var isMoving=false
 private var release:CGEvent?
 private var generation=0
 func cancel() {
  generation += 1
  release?.post(tap:.cgSessionEventTap); release=nil; isMoving=false
 }
 // The same predicate drives both the decision to drag and verification.
 static func misplaced(slots:[BarSlot],separator:BarSlot,display:CGRect,visible:Set<String>) -> BarSlot? {
  slots.filter { slot in
   slot.pid != separator.pid && visible.contains(slot.bundle) && display.contains(slot.frame) &&
    abs(slot.frame.midY-separator.frame.midY)<2 && separator.frame.maxX > slot.frame.minX+1
  }.min { $0.frame.minX < $1.frame.minX }
 }
 func arrange(visible:Set<String>,completion:@escaping(Bool)->Void) {
  guard !isMoving,NSEvent.pressedMouseButtons == 0 else { completion(false); return }
  let own=ProcessInfo.processInfo.processIdentifier
  let slots=barSlots()
  guard let separator=slots.first(where: { $0.pid == own }) else { completion(false); return }
  guard let display=NSScreen.screens.compactMap({ screen -> CGRect? in
   guard let id=screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
   let bounds=CGDisplayBounds(id); return bounds.contains(separator.frame) ? bounds : nil
  }).first else { completion(false); return }
  guard let first=Self.misplaced(slots:slots,separator:separator,display:display,visible:visible) else {
   completion(true); return
  }
  guard let start=verifiedStatusPoint(frame:separator.frame,pid:own) else { completion(false); return }
  let destination=CGPoint(x:first.frame.minX-separator.frame.width/2-2,y:start.y)
  guard display.contains(destination) else { completion(false); return }
  isMoving=true; generation += 1; let request=generation
  let original=CGEvent(source:nil)?.location
  let source=CGEventSource(stateID:.privateState)
  func event(_ type:CGEventType,_ point:CGPoint) -> CGEvent? {
   let value=CGEvent(mouseEventSource:source,mouseType:type,mouseCursorPosition:point,mouseButton:.left)
   value?.flags = .maskCommand; return value
  }
  guard let down=event(.leftMouseDown,start),let up=event(.leftMouseUp,destination) else { isMoving=false; completion(false); return }
  release=up; down.post(tap:.cgSessionEventTap)
  for step in 1...6 {
   DispatchQueue.main.asyncAfter(deadline:.now()+Double(step)*0.04) {
    guard request == self.generation else { return }
    let amount=CGFloat(step)/6
    event(.leftMouseDragged,CGPoint(x:start.x+(destination.x-start.x)*amount,y:start.y))?.post(tap:.cgSessionEventTap)
   }
  }
  DispatchQueue.main.asyncAfter(deadline:.now()+0.3) {
   guard request == self.generation else { return }
   up.post(tap:.cgSessionEventTap); self.release=nil
   if let original,let now=CGEvent(source:nil)?.location,abs(now.x-destination.x)<3,abs(now.y-destination.y)<3 { CGWarpMouseCursorPosition(original) }
   func verify(_ remaining:Int) {
    guard request == self.generation else { return }
    let latest=barSlots()
    if let separator=latest.first(where: { $0.pid == own && display.contains($0.frame) }) {
     if Self.misplaced(slots:latest,separator:separator,display:display,visible:visible) == nil {
      self.isMoving=false; completion(true); return
     }
    }
    // MenuBarAgent can report the pre-drag frame while its layout settles.
    // Observe the resulting layout again; never repeat the drag automatically.
    if remaining>0 {
     DispatchQueue.main.asyncAfter(deadline:.now()+0.2) { verify(remaining-1) }
    } else { self.isMoving=false; completion(false) }
   }
   DispatchQueue.main.asyncAfter(deadline:.now()+0.2) { verify(4) }
  }
 }
}
