import Cocoa
// one line per element, all attributes of an element in one call
let keys=["AXRole","AXDescription","AXTitle","AXValue","AXIdentifier","AXChildren"] as CFArray
var out="",n=0,k=0
let act:Set<String>=["AXButton","AXTextArea","AXTextField","AXStaticText","AXHeading","AXCheckBox","AXPopUpButton","AXLink","AXMenuButton"]
func walk(_ e:AXUIElement,_ d:Int){ n+=1;if d>60||n>6000{return}
 var v:CFArray?;guard AXUIElementCopyMultipleAttributeValues(e,keys,AXCopyMultipleAttributeOptions(),&v) == .success,let a=v as? [AnyObject] else{return}
 let r=a[0] as? String ?? ""
 if act.contains(r){let t=[a[1],a[2],a[3]].compactMap{$0 as? String}.filter{!$0.isEmpty}.joined(separator:" = ")
  if !t.isEmpty||r=="AXTextArea"{k+=1;out+="\(k) \(r.dropFirst(2).lowercased()) \(t.replacingOccurrences(of:"\n",with:" ").prefix(140))\n"}}
 for c in (a[5] as? [AXUIElement]) ?? []{walk(c,d+1)}}
let pid=pid_t(CommandLine.arguments[1])!,rep=Int(CommandLine.arguments.count>2 ? CommandLine.arguments[2]:"1")!
let app=AXUIElementCreateApplication(pid)
for i in 0..<rep{out="";n=0;k=0;let t=DispatchTime.now().uptimeNanoseconds
 var w:AnyObject?;AXUIElementCopyAttributeValue(app,"AXWindows" as CFString,&w);for x in (w as? [AXUIElement]) ?? []{walk(x,0)}
 FileHandle.standardError.write("run \(i) \(Double(DispatchTime.now().uptimeNanoseconds-t)/1e6) ms nodes \(n) lines \(k) bytes \(out.utf8.count)\n".data(using:.utf8)!)}
print(out)
