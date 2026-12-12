import Foundation
import CoreGraphics
@main struct Tests {
 static func main() {
  // Compact external bars must keep their own height even when the primary
  // display has a notch. Auto-hidden bars use the system fallback.
  assert(TrayGeometry.rowHeight(topInset:22,safeAreaTop:0,fallback:32) == 22)
  assert(TrayGeometry.rowHeight(topInset:24,safeAreaTop:0,fallback:22) == 24)
  assert(TrayGeometry.rowHeight(topInset:33,safeAreaTop:32,fallback:22) == 33)
  assert(TrayGeometry.rowHeight(topInset:0,safeAreaTop:32,fallback:22) == 32)
  assert(TrayGeometry.rowHeight(topInset:0,safeAreaTop:0,fallback:22) == 22)
  assert(TrayGeometry.rowHeight(topInset:100,safeAreaTop:0,fallback:22) == 22)
  assert(TrayGeometry.rowHeight(topInset:.nan,safeAreaTop:.infinity,fallback:.nan) == 22)
  for height:CGFloat in [22,24,32,33,37] {
   let icon=TrayGeometry.iconSize(rowHeight:height)
   assert(icon >= 22 && icon <= height && icon <= TrayGeometry.itemWidth(rowHeight:height))
  }
  assert(TrayGeometry.iconSize(rowHeight:22) == 22,"Compact screens must not shrink icons to 18pt")
  assert(TrayGeometry.iconSize(rowHeight:33) == 24,"Keep the existing notched-display icon size")
  let screen=CGRect(x:0,y:0,width:1728,height:1117)
  let anchor=CGRect(x:1600,y:1093,width:28,height:24)
  let short=TrayGeometry.frame(anchor:anchor,screen:screen,count:2)
  let long=TrayGeometry.frame(anchor:anchor,screen:screen,count:100)
  assert(short.height == anchor.height)
  assert(short.width == 2*28+16)
  let notched=TrayGeometry.frame(anchor:CGRect(x:1400,y:1083,width:44,height:34),screen:screen,count:7)
  assert(notched.height == 34 && notched.width == 7*34+16)
  assert(short.midX == anchor.midX)
  let single=TrayGeometry.frame(anchor:anchor,screen:screen,count:1)
  assert(single.midX == anchor.midX)
  assert(long.width == screen.width-24)
  assert(long.minX == screen.minX+12 && long.maxX == screen.maxX-12)
  assert(anchor.minY-short.maxY == 2)

  let middle=CGRect(x:900,y:screen.maxY-24,width:28,height:24)
  let retry=TrayGeometry.frame(anchor:middle,screen:screen,desiredWidth:380)
  assert(retry.midX == middle.midX && retry.maxY == middle.minY-2)
  let empty=TrayGeometry.frame(anchor:middle,screen:screen,count:0)
  assert(empty.midX == middle.midX && empty.width == 330)
  let nearRight=CGRect(x:screen.maxX-32,y:anchor.minY,width:28,height:24)
  let rightClamped=TrayGeometry.frame(anchor:nearRight,screen:screen,count:8)
  assert(rightClamped.maxX == screen.maxX-12 && rightClamped.midX < nearRight.midX)
  assert(rightClamped.width == 8*28+16)

  let external=CGRect(x:-1920,y:-200,width:1920,height:1080)
  let externalAnchor=CGRect(x:-100,y:856,width:28,height:24)
  let ext=TrayGeometry.frame(anchor:externalAnchor,screen:external,count:4)
  assert(ext.midX == externalAnchor.midX)
  assert(externalAnchor.minY-ext.maxY == 2)
  let nearLeft=CGRect(x:external.minX+4,y:856,width:28,height:24)
  let leftClamped=TrayGeometry.frame(anchor:nearLeft,screen:external,count:4)
  assert(leftClamped.minX == external.minX+12 && leftClamped.midX > nearLeft.midX)
  assert(leftClamped.width == ext.width)
  let primaryCG=CGRect(x:0,y:0,width:1728,height:1117)
  let secondaryCG=CGRect(x:-1920,y:200,width:1920,height:1080)
  let primaryButton=CGRect(x:1500,y:0,width:44,height:34)
  let secondaryButton=CGRect(x:-100,y:200,width:44,height:34)
  let frames=[primaryButton,secondaryButton]
  assert(TrayGeometry.anchorIndex(frames:frames,screens:[primaryCG,secondaryCG],point:CGPoint(x:-80,y:215)) == 1)
  // A shortcut or Settings click uses the pointer's display even off the bar.
  assert(TrayGeometry.anchorIndex(frames:frames,screens:[primaryCG,secondaryCG],point:CGPoint(x:-900,y:800)) == 1)
  assert(TrayGeometry.anchorIndex(frames:frames,screens:[primaryCG,secondaryCG],point:CGPoint(x:900,y:800)) == 0)
  assert(TrayGeometry.anchorIndex(frames:[],screens:[primaryCG],point:nil) == nil)
  assert(TrayGeometry.anchorIndex(frames:frames,screens:[],point:nil) == 0)
  // Disconnect between the initial click and AX enumeration. Ignore stale slots.
  assert(TrayGeometry.anchorIndex(frames:frames,screens:[secondaryCG],point:nil) == 1)
  assert(TrayGeometry.anchorIndex(frames:frames,screens:[primaryCG],point:CGPoint(x:-80,y:215)) == 0)
  assert(TrayGeometry.anchorIndex(frames:[secondaryButton],screens:[primaryCG],point:nil) == nil)
  for height:CGFloat in [22,24,32,37] {
   for screen in [primaryCG,secondaryCG,CGRect(x:350,y:-1200,width:1920,height:1200)] {
    let anchor=CGRect(x:screen.midX-14,y:screen.maxY-height,width:28,height:height)
    for count in [0,1,7,30,120] {
     let row=TrayGeometry.frame(anchor:anchor,screen:screen,count:count)
     assert(screen.contains(row) && row.midX == anchor.midX && row.maxY == anchor.minY-2)
    }
   }
  }
  print("PASS: clicked-display selection, pointer-display fallback, horizontal centering, both screen edges, width cap, menu clearance, empty state, negative-origin display")
 }
}
