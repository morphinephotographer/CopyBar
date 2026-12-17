import AppKit
import AVFoundation
import PDFKit
import ImageIO
import UniformTypeIdentifiers
import MorphineImageCore

func runSmartValidation(includeGraphics:Bool=true,logger:@escaping @Sendable(String)->Void={print($0)}) async throws {
    let root=try StorageManager.directory(FileManager.default.temporaryDirectory.appendingPathComponent("CopyBar-Checks-"+UUID().uuidString));defer { try? FileManager.default.removeItem(at:root) }
    var count=0
    func check(_ condition:Bool,_ name:String) throws { guard condition else { throw GrabError.message("FAIL: "+name) };count+=1;logger("PASS: "+name) }
    try check(ContentDetector.detect(text:"https://youtube.com/shorts/abc").primary == .mediaURL,"YouTube classification")
    try check(ContentDetector.detect(text:"https://youtube.com.attacker.test/a").primary == .website,"domain spoof rejection")
    try check(ContentDetector.validURL("javascript:alert(1)")==nil && ContentDetector.validURL("https://u:p@example.com")==nil,"unsafe URL and credentials rejected")
    try check(ContentDetector.detect(text:"https://youtube.com/a\nhttps://vimeo.com/b").references.count==2,"multiple URL detection")
    let mixed=ContentDetector.detect(urls:[URL(fileURLWithPath:"/a.jpg"),URL(fileURLWithPath:"/b.mov")])
    try check(ActionResolver.actions(for:mixed)==[.info,.createArchive],"mixed batch hides incompatible shared formats and allows one archive")
    let directImage=ContentDetector.detect(text:"https://example.com/photo.jpg?size=large")
    try check(directImage.primary == .directURL && directImage.processingKind == .image,"direct image link keeps native download and image actions")
    try check(Array(ActionResolver.actions(for:directImage).prefix(3)) == [.download,.compress,.resize],"direct image quick actions are relevant")
    let directAudio=ContentDetector.detect(text:"https://example.com/speech.mp3")
    try check(ActionResolver.actions(for:directAudio).contains(.transcribe),"direct audio link offers transcription")
    let directVideo=ContentDetector.detect(text:"https://example.com/clip.mp4")
    try check(ActionResolver.actions(for:directVideo).contains(.extractAudio),"direct video link offers audio extraction")
    try check(ContentDetector.detect(urls:[URL(string:"ftp://example.com/movie.mp4")!]).references.isEmpty,"unsupported scheme from drag or clipboard is rejected")
    let doubleImage=ContentDetector.detect(urls:[URL(fileURLWithPath:"/photo.jpg"),URL(fileURLWithPath:"/photo.png")])
    let defaultsName="CopyBar-QuickOptions-"+UUID().uuidString
    let quickDefaults=UserDefaults(suiteName:defaultsName)!
    defer { quickDefaults.removePersistentDomain(forName:defaultsName) }
    let compress=ActionOptions.suggested(for:.compress,content:doubleImage,defaults:quickDefaults)
    try check(compress.format.isEmpty && compress.width==0,"quick image compression preserves per-file format and dimensions")
    quickDefaults.set("png",forKey:"smartLastFormat.image")
    let convert=ActionOptions.suggested(for:.convert,content:doubleImage,defaults:quickDefaults)
    try check(convert.format=="png" && convert.width==0,"quick conversion uses last format without resizing")
    let instagram=ActionOptions.suggested(for:.instagram,content:doubleImage,defaults:quickDefaults)
    try check(instagram.width==1440 && instagram.quality==99 && instagram.convertSRGB && !instagram.preserveMetadata,"quick Instagram retains Post defaults")
    quickDefaults.set("wav",forKey:"smartAudioFormat")
    try check(ActionOptions.suggested(for:.extractAudio,content:directVideo,defaults:quickDefaults).format=="wav","quick extraction follows preferred audio format")
    let visible=CGRect(x:-1200,y:20,width:1200,height:400)
    let compact=SuggestionLayout.frame(in:visible,expanded:false),expanded=SuggestionLayout.frame(in:visible,expanded:true)
    try check(visible.contains(compact) && visible.contains(expanded) && compact.maxX==expanded.maxX && compact.maxY==expanded.maxY,"popup stays anchored inside the selected screen")
    try check(!SmartAction.open.hasOptions && !SmartAction.download.hasOptions && SmartAction.transcribe.hasOptions,"only configurable actions expose settings")
    do {
        let defaults=UserDefaults.standard
        let previous=defaults.object(forKey:"smartMedia")
        defer { if let previous { defaults.set(previous,forKey:"smartMedia") } else { defaults.removeObject(forKey:"smartMedia") } }
        defaults.set(false,forKey:"smartMedia")
        try check(!ActionResolver.actions(for:directAudio).contains(.transcribe) && ActionResolver.actions(for:directAudio).contains(.download),"remote processing respects disabled media downloads")
        try check(ActionResolver.actions(for:ContentDetector.detect(text:"https://youtu.be/abc")) == [.open],"disabled media downloads hide network processing actions")
    }
    let concealed=await ClipboardMonitor.isPrivate(types:["org.nspasteboard.ConcealedType"],source:nil)
    try check(concealed,"concealed clipboard excluded")
    for path in ["../escape","/absolute","a/../../outside","C:\\outside"] {
        do { try ArchiveEngine.validatePath(path);throw GrabError.message("FAIL: unsafe path accepted") } catch is ToolkitError { count+=1;logger("PASS: archive path rejected") }
    }
    let literal="$(touch /tmp/COPYBAR-NOT-EXECUTED); `echo test`"
    let result=try await ProcessRunner.run(URL(fileURLWithPath:"/usr/bin/printf"),["%s",literal])
    try check(String(decoding:result.data,as:UTF8.self)==literal,"subprocess arguments are literal")
    let cancel=Task { try await ProcessRunner.run(URL(fileURLWithPath:"/bin/sleep"),["20"]) }
    try await Task.sleep(for:.milliseconds(150));cancel.cancel()
    do { _ = try await cancel.value;throw GrabError.message("FAIL: process cancellation") } catch is CancellationError { count+=1;logger("PASS: subprocess cancellation") }
    let fixture=root.appendingPathComponent("Profile.png")
    guard let space=CGColorSpace(name:CGColorSpace.displayP3),let context=CGContext(data:nil,width:1600,height:1200,bitsPerComponent:8,bytesPerRow:0,space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ToolkitError.unavailable }
    context.setFillColor(CGColor(colorSpace:space,components:[0.6,0.2,0.4,1])!);context.fill(CGRect(x:0,y:0,width:1600,height:1200))
    guard let image=context.makeImage(),let destination=CGImageDestinationCreateWithURL(fixture as CFURL,UTType.png.identifier as CFString,1,nil) else { throw ToolkitError.unavailable }
    CGImageDestinationAddImage(destination,image,[kCGImagePropertyOrientation:1] as CFDictionary);try check(CGImageDestinationFinalize(destination),"Display P3 fixture written")
    var options=ActionOptions();options.width=1080;options.quality=99
    let native=try await ImageEngine.process(fixture,action:.resize,options:options,into:try StorageManager.directory(root.appendingPathComponent("Native"))) {_ in}
    guard let nativeSource=CGImageSourceCreateWithURL(native as CFURL,nil),let resized=CGImageSourceCreateImageAtIndex(nativeSource,0,nil) else { throw ToolkitError.verification }
    try check(resized.width==1080 && resized.height==810,"native resize aspect ratio")
    try check(resized.colorSpace?.name==image.colorSpace?.name,"native profile preserved")
    var directRecord=JobRecord(source:ContentReference(URL(string:"https://example.com/photo.png")!),kind:.directURL,action:.resize,options:options)
    directRecord.stage=1;directRecord.intermediate=[fixture]
    let directRoot=try StorageManager.directory(root.appendingPathComponent("DirectResults"))
    try await WorkflowEngine.run(directRecord,root:directRoot,cleanup:false,cacheRoot:root) { _ in }
    let directFiles=try FileManager.default.contentsOfDirectory(at:directRoot.appendingPathComponent("Images"),includingPropertiesForKeys:nil)
    guard let directFile=directFiles.first,let directSource=CGImageSourceCreateWithURL(directFile as CFURL,nil),let directResized=CGImageSourceCreateImageAtIndex(directSource,0,nil) else { throw ToolkitError.verification }
    try check(directFiles.count==1 && directResized.width==1080,"direct image checkpoint is processed before publication")
    let integrated=try await ImageEngine.process(fixture,action:.instagram,options:options,into:try StorageManager.directory(root.appendingPathComponent("Integrated"))) {_ in}
    var settings=ProcessingSettings();settings.width=1080;settings.quality=99
    let reference=try PostEngine.export(JobRequest(source:fixture,destination:try StorageManager.directory(root.appendingPathComponent("Post")),settings:settings)).output
    try check(StorageManager.sha256(integrated)==StorageManager.sha256(reference),"CopyBar and Post byte-identical Instagram JPEG")
    let archiveDir=try StorageManager.directory(root.appendingPathComponent("Archives")),zip=try await ArchiveEngine.create([fixture],format:"zip",into:archiveDir)
    try check(try ArchiveEngine.inspectZIP(zip).contains(where:{$0.name.hasSuffix("Profile.png")}),"ZIP inspection")
    let extracted=archiveDir.appendingPathComponent("Extracted");try await ArchiveEngine.extract(zip,into:extracted)
    try check(StorageManager.sha256(extracted.appendingPathComponent("Profile.png"))==StorageManager.sha256(fixture),"ZIP round trip exact bytes")
    count += try await runArchiveValidation(root:root,logger:logger)
    count += try await runTranscriptionValidation(root:root,logger:logger)
    count += try runMediaSelectionValidation(root:root,logger:logger)
    if includeGraphics {
    let pdf=root.appendingPathComponent("Vector.pdf");var page=CGRect(x:0,y:0,width:595,height:842)
    guard let pdfContext=CGContext(pdf as CFURL,mediaBox:&page,nil) else { throw ToolkitError.unavailable }
    pdfContext.beginPDFPage(nil);pdfContext.setFillColor(CGColor(gray:0,alpha:1));pdfContext.fill(CGRect(x:30,y:30,width:100,height:100));pdfContext.endPDFPage();pdfContext.closePDF()
    let compressed=try PDFEngine.process(pdf,action:.compress,into:try StorageManager.directory(root.appendingPathComponent("PDF")))
    try check(PDFDocument(url:compressed)?.pageCount==1,"PDF keeps pages")
    }
    let transcript=Transcript(language:"uk",source:fixture,segments:[.init(start:1.2,end:3.4,text:"Українська <test> & Русский English")])
    for format in (includeGraphics ? ["txt","srt","vtt","md","json","docx","pdf"]:["txt","srt","vtt","md","json","docx"]) {
        let output=root.appendingPathComponent("Transcript."+format);try TranscriptExporter.export(transcript,format:format,to:output);try check(StorageManager.size(output)>0,"transcript export "+format)
    }
    try check(String(decoding:transcript.rendered("srt"),as:UTF8.self).contains("00:00:01,200 --> 00:00:03,400"),"subtitle timestamps")
    logger("SMART VALIDATION: \(count) checks passed")
}
