import Foundation

final class PlacementStore {
 private let defaults: UserDefaults
 private(set) var visible: Set<String>
 private(set) var trayOrder: [String]
 private(set) var names: [String:String]
 init(defaults: UserDefaults = .standard,initiallyVisible:Set<String> = []) {
  self.defaults=defaults
  // Older builds stored debugging information in the application domain.
  for key in ["lastForwardPoint", "lastForwardBundle", "lastMenuMouseUpTime", "lastShortcutActivation",
              "lastSourceClickMatched", "lastOpenDuration", "lastMenuObserved", "lastActivationRoute",
              "lastNativeActionResult", "lastCancelResult", "globalMonitorReady", "shortcutRegistered"]
   where defaults.object(forKey:key) != nil { defaults.removeObject(forKey:key) }
  trayOrder=defaults.stringArray(forKey:"trayOrder") ?? []
  if let saved=defaults.stringArray(forKey:"visibleBundles") { visible=Set(saved) }
  else {
   // The user changed the policy: former default-visible apps become hidden.
   // Retain only choices explicitly supplied for the new show-list.
   visible=initiallyVisible
   defaults.set(visible.sorted(),forKey:"visibleBundles")
  }
  names=defaults.dictionary(forKey:"knownApps") as? [String:String] ?? [:]
 }
 func remember(_ name:String,for bundle:String) {
  guard names[bundle] != name else { return }
  names[bundle]=name; defaults.set(names,forKey:"knownApps")
 }
 func forget(_ bundle:String) {
  trayOrder.removeAll { $0 == bundle }
  defaults.set(trayOrder,forKey:"trayOrder")
  names.removeValue(forKey:bundle); visible.remove(bundle)
  defaults.set(names,forKey:"knownApps"); defaults.set(visible.sorted(),forKey:"visibleBundles")
 }
 // Keep stopped and pinned apps in their old slots. New apps follow the
 // saved order, using the existing alphabetical order until the first drag.
 func ordered(_ ids:[String]) -> [String] {
  var available=Set(ids)
  let saved=trayOrder.filter { available.remove($0) != nil }
  return saved + ids.filter { available.remove($0) != nil }
 }
 func saveOrder(_ ids:[String]) {
  let present=Set(ids)
  guard !ids.isEmpty,present.count == ids.count else { return }
  var next=ids.makeIterator()
  trayOrder=trayOrder.map { present.contains($0) ? (next.next() ?? $0) : $0 }
  trayOrder.append(contentsOf:next)
  defaults.set(trayOrder,forKey:"trayOrder")
 }
 func commit(_ bundles:Set<String>) {
  visible=bundles; defaults.set(bundles.sorted(),forKey:"visibleBundles")
 }
}
