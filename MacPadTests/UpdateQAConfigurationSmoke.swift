import Foundation
enum MacPadEnvironment { static let testRoot: URL? = nil }
@main struct UpdateQAConfigurationSmoke {
 static func main() {
  let key=Data(repeating:7,count:32).base64EncodedString()
  let info:[String:Any]=["CFBundleIdentifier":"local.macpad.updates.qa","MacPadDistributionChannel":"update-qa","MacPadUpdateQA":true,"MacPadTestRoot":"/private/tmp/MacPad-update-qa-smoke","SUFeedURL":"http://127.0.0.1:43819/updates/appcast.xml","SUPublicEDKey":key]
  precondition(UpdateConfiguration(info:info,productionDirect:true)==nil)
#if MACPAD_UPDATE_QA
  precondition(UpdateConfiguration.updateQA(info:info) != nil)
  for (field,value) in [("CFBundleIdentifier","local.macpad.editor"),("MacPadTestRoot","/Users/as/Library/Application Support/MacPad"),("MacPadTestRoot","relative/MacPad-update-qa-test"),("SUFeedURL","http://localhost:43819/updates/appcast.xml"),("SUFeedURL","http://127.0.0.1/updates/appcast.xml"),("SUFeedURL","http://u:p@127.0.0.1:43819/updates/appcast.xml"),("SUFeedURL","http://127.0.0.1:43819/updates/appcast.xml?q=1"),("SUFeedURL","http://127.0.0.1:43819/updates/appcast.xml#x"),("SUPublicEDKey","bad")] {
   var bad=info;bad[field]=value;precondition(UpdateConfiguration.updateQA(info:bad)==nil,"reject \(field): \(value)")
  }
  var missing=info;missing.removeValue(forKey:"MacPadTestRoot");precondition(UpdateConfiguration.updateQA(info:missing)==nil)
#endif
  print("PASS isolated update QA configuration")
 }
}
