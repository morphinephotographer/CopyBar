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
    try check(ActionResolver.actions(for:mixed)==[.compress,.convert,.info,.createArchive],"mixed batch actions intersect and allow one archive")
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
