import AppKit
import UniformTypeIdentifiers

enum SmartDrop {
    enum Value:Sendable { case url(URL),text(String) }
    @MainActor static func receive(_ providers:[NSItemProvider]) async {
        var urls:[URL]=[],texts:[String]=[]
        for provider in providers.prefix(100) {
            let type=provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) ? UTType.fileURL.identifier:provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) ? UTType.url.identifier:UTType.plainText.identifier
            let value:Value?=await withCheckedContinuation { continuation in
                provider.loadItem(forTypeIdentifier:type,options:nil) { value,error in
                    if let url=value as? URL { continuation.resume(returning:.url(url)) }
                    else if let string=value as? String { continuation.resume(returning:ContentDetector.validURL(string).map { .url($0) } ?? .text(String(string.prefix(20000)))) }
                    else if let data=value as? Data {
                        if type != UTType.plainText.identifier,let url=URL(dataRepresentation:data,relativeTo:nil) { continuation.resume(returning:.url(url)) }
                        else { continuation.resume(returning:.text(String(decoding:data.prefix(20000),as:UTF8.self))) }
                    } else { continuation.resume(returning:nil) }
                }
            }
            switch value { case .url(let url):urls.append(url);case .text(let text):texts.append(text);case nil:break }
        }
        let content=urls.isEmpty ? ContentDetector.detect(text:texts.joined(separator:"\n")):ToolkitContent(urls,text:texts.joined(separator:"\n"))
        ClipboardMonitor.shared.ingest(content,suggest:false);if !ActionResolver.actions(for:content).isEmpty { SmartWindows.shared.suggest(content,force:true) }
    }
}
