import Foundation
import CoreGraphics

struct TrayGeometry {
 static func anchorIndex(frames:[CGRect],screens:[CGRect],point:CGPoint?) -> Int? {
  // Accessibility can briefly retain slots for a disconnected monitor.
  let live=frames.indices.filter { index in screens.isEmpty || screens.contains { $0.contains(frames[index]) } }
  guard let point else { return live.first }
  if let hit=live.first(where:{ frames[$0].contains(point) }) { return hit }
  if let screen=screens.first(where:{ $0.contains(point) }),
     let index=live.first(where:{ screen.contains(frames[$0]) }) { return index }
  return live.first
 }
 // Read the target display each time. Accessibility can report only the
 // glyph's bounds, and a menu bar on another display may have a different height.
 static func rowHeight(topInset:CGFloat,safeAreaTop:CGFloat,fallback:CGFloat) -> CGFloat {
  let standardHeight=(22...48).contains(fallback) ? fallback : 22
  let menuHeight=(22...48).contains(topInset) ? topInset : standardHeight
  let notchHeight=(0...48).contains(safeAreaTop) ? safeAreaTop : 0
  return max(menuHeight,notchHeight)
 }
 static func iconSize(rowHeight:CGFloat) -> CGFloat { min(24,max(1,rowHeight)) }
 static func itemWidth(rowHeight:CGFloat) -> CGFloat { max(28,rowHeight) }
 static func frame(anchor: CGRect, screen: CGRect, count: Int) -> CGRect {
  let height=boundedHeight(anchor:anchor,screen:screen)
  let desired: CGFloat=count == 0 ? 330 : CGFloat(count)*itemWidth(rowHeight:height)+16
  return frame(anchor:anchor,screen:screen,desiredWidth:desired)
 }
 private static func boundedHeight(anchor:CGRect,screen:CGRect) -> CGFloat {
  min(max(1,anchor.height),max(1,screen.height-24))
 }
 static func frame(anchor:CGRect,screen:CGRect,desiredWidth:CGFloat) -> CGRect {
  let margin: CGFloat=12
  let leftEdge=screen.minX+margin
  let available=max(1,screen.width-2*margin)
  let height=boundedHeight(anchor:anchor,screen:screen)
  let width=min(available,desiredWidth)
  let left=min(max(anchor.midX-width/2,leftEdge),leftEdge+available-width)
  let bottom=max(screen.minY+margin,min(anchor.minY-height-2,screen.maxY-margin-height))
  return CGRect(x:left,y:bottom,width:width,height:height)
 }
}
