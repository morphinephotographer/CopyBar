import AppKit
import CoreText

struct TranscriptSegment:Codable,Identifiable,Sendable {
    var id=UUID()
    var start:Double
    var end:Double
    var text:String
}
struct Transcript:Codable,Sendable {
    var language:String
    var source:URL
    var segments:[TranscriptSegment]
    var text:String { segments.map(\.text).joined(separator:"\n") }
    var duration:Double { segments.map(\.end).max() ?? 0 }
    var wordCount:Int { text.split(whereSeparator: { $0.isWhitespace }).count }
    func validated() throws -> Self {
        guard !segments.isEmpty,segments.allSatisfy({$0.start.isFinite && $0.end.isFinite && $0.start>=0 && $0.end >= $0.start}),Set(segments.map(\.id)).count==segments.count else { throw ToolkitError.verification }
        return self
    }
    func matchingIndices(_ query:String) -> [Int] {
        let term=query.trimmingCharacters(in:.whitespacesAndNewlines)
        return segments.indices.filter { term.isEmpty || segments[$0].text.localizedCaseInsensitiveContains(term) }
    }
    static func load(_ file:URL) throws -> Self {
        guard file.isFileURL,file.pathExtension.lowercased()=="json",StorageManager.size(file)>0,StorageManager.size(file)<=32*1024*1024 else { throw ToolkitError.invalid }
        return try JSONDecoder().decode(Self.self,from:Data(contentsOf:file)).validated()
    }
    static func parse(_ data:Data,source:URL) throws -> Self {
        struct Raw:Decodable {
            struct Result:Decodable { var language:String? }
            struct Segment:Decodable { struct Offsets:Decodable { var from:Int;var to:Int };var offsets:Offsets;var text:String }
            var result:Result?;var transcription:[Segment]
        }
        let raw=try JSONDecoder().decode(Raw.self,from:data)
        let segments=try raw.transcription.map { s -> TranscriptSegment in
            guard s.offsets.from>=0,s.offsets.to>=s.offsets.from else { throw ToolkitError.verification }
            return .init(start:Double(s.offsets.from)/1000,end:Double(s.offsets.to)/1000,text:s.text.trimmingCharacters(in:.whitespacesAndNewlines))
        }
        let nonempty=segments.filter{!$0.text.isEmpty}
        guard !nonempty.isEmpty else { throw ToolkitError.noSpeech };return try Self(language:raw.result?.language ?? "auto",source:source,segments:nonempty).validated()
    }
    static func timestamp(_ seconds:Double,separator:String=",")->String {
        let value=seconds.isFinite ? Int(min(max(0,seconds),Double(Int.max/2)/1000)*1000):0
        return String(format:"%02d:%02d:%02d%@%03d",value/3600000,value/60000%60,value/1000%60,separator,value%1000)
    }
    func rendered(_ format:String) throws -> Data {
        let value:String
        switch format {
        case "txt":value=text
        case "srt":value=segments.enumerated().map { "\($0.offset+1)\n\(Self.timestamp($0.element.start)) --> \(Self.timestamp($0.element.end))\n\($0.element.text.replacingOccurrences(of:"-->",with:"→"))\n" }.joined(separator:"\n")
        case "vtt":value="WEBVTT\n\n"+segments.map { "\(Self.timestamp($0.start,separator:".")) --> \(Self.timestamp($0.end,separator:"."))\n\($0.text.replacingOccurrences(of:"-->",with:"→"))\n" }.joined(separator:"\n")
        case "md":value="# Transcript\n\n"+segments.map { "**\(Self.timestamp($0.start,separator:"."))** \($0.text)" }.joined(separator:"\n\n")
        case "json":return try JSONEncoder().encode(self)
        default:throw ToolkitError.invalid
        };return Data(value.utf8)
    }
}
enum WhisperEngine {
    static func progressFraction(_ line:String) -> Double? {
        guard let range=line.range(of:"progress ="),let percent=line[range.upperBound...].firstIndex(of:"%"),let value=Double(line[range.upperBound..<percent].trimmingCharacters(in:.whitespaces)),value.isFinite,(0...100).contains(value) else { return nil }
        return value/100
    }
    static func transcribe(_ source:URL,options:ActionOptions,into directory:URL,onInferenceStart:@escaping @Sendable()->Void = {},progress:@escaping @Sendable(Double)->Void) async throws -> [URL] {
        _ = try options.validated()
        let engine=try await MediaDownloadEngine.ensure(.whisper)
        try Task.checkCancellation()
        let model=try await ModelManager.shared.ensure(options.model) { progress(min(0.3,max(0,$0.fraction)*0.3)) }
        progress(0.3)
        // Keep raw engine output and temporary PCM out of completed results.
        // A failed or cancelled task must leave no misleading partial transcript.
        let work=try StorageManager.directory(directory.appendingPathComponent(".Whisper-"+UUID().uuidString))
        defer { try? FileManager.default.removeItem(at:work) }
        let preparation=try StorageManager.directory(work.appendingPathComponent("Audio"))
        var settings=options;settings.format="wav";settings.sampleRate=16000;settings.channels=1;settings.preserveMetadata=false
        let pcm:URL
        do { pcm=try await NativeMediaEngine.audioExport(source,format:"wav",options:settings,into:preparation) { progress(0.3+$0*0.1) } }
        catch is CancellationError { throw CancellationError() }
        catch {
            // AVFoundation may have created an incomplete WAV before failing.
            try FileManager.default.removeItem(at:preparation)
            _ = try StorageManager.directory(preparation)
            try Task.checkCancellation()
            _ = try await MediaDownloadEngine.ensure(.ffmpeg);_ = try await MediaDownloadEngine.ensure(.ffprobe);pcm=try await FFmpegEngine.convert(source,action:.extractAudio,options:settings,into:preparation) { progress(0.3+$0*0.1) } }
        let base=work.appendingPathComponent("Raw")
        var args=["--model",model.path,"--file",pcm.path,"--language",options.language,"--output-json","--output-file",base.path,"--print-progress"]
        if !options.hardware { args.append("--no-gpu") }
        _ = try await ProcessRunner.run(engine,args,directory:engine.deletingLastPathComponent(),maxOutput:256*1024,captureOutput:false,onLaunch:{ progress(0.4);onInferenceStart() }) { line in
            if let fraction=Self.progressFraction(line) { progress(0.4+fraction*0.59) }
        }
        try Task.checkCancellation()
        let json=base.appendingPathExtension("json");guard StorageManager.size(json)<=32*1024*1024 else { throw ToolkitError.tooLarge }
        let transcript=try Transcript.parse(Data(contentsOf:json),source:source)
        let outputs=try TranscriptExporter.publishBundle(transcript,into:directory)
        progress(1);return outputs
    }
}
enum TranscriptExporter {
    // Write every format into a private staging directory. Only after all five
    // writes succeed and cancellation is checked do we expose them in one rename.
    static func publishBundle(_ transcript:Transcript,into directory:URL) throws -> [URL] {
        _ = try transcript.validated()
        try Task.checkCancellation()
        let formats=["txt","srt","vtt","md","json"],suffix=UUID().uuidString
        let staging=try StorageManager.directory(directory.appendingPathComponent(".Transcript-"+suffix))
        defer { try? FileManager.default.removeItem(at:staging) }
        for format in formats {
            try Task.checkCancellation()
            let data=try transcript.rendered(format)
            guard !data.isEmpty,data.count<=32*1024*1024 else { throw ToolkitError.tooLarge }
            try data.write(to:staging.appendingPathComponent("Transcript."+format),options:.atomic)
        }
        try Task.checkCancellation()
        let final=directory.appendingPathComponent("TranscriptResults-"+suffix)
        try FileManager.default.moveItem(at:staging,to:final)
        return formats.map { final.appendingPathComponent("Transcript."+$0) }
    }

    static func saveEdits(_ transcript:Transcript,to destination:URL) throws {
        guard destination.isFileURL,destination.pathExtension.lowercased()=="json",destination.resolvingSymlinksInPath().standardizedFileURL != transcript.source.resolvingSymlinksInPath().standardizedFileURL else { throw ToolkitError.invalid }
        try Task.checkCancellation()
        _ = try transcript.validated()
        let data=try transcript.rendered("json")
        guard data.count<=32*1024*1024 else { throw ToolkitError.tooLarge }
        try data.write(to:destination,options:.atomic)
    }

    static func export(_ transcript:Transcript,format:String,to destination:URL) throws {
        _ = try transcript.validated()
        guard destination.isFileURL,destination.resolvingSymlinksInPath().standardizedFileURL != transcript.source.resolvingSymlinksInPath().standardizedFileURL else { throw ToolkitError.invalid }
        if format != "pdf" && format != "docx" { try transcript.rendered(format).write(to:destination,options:.atomic);return }
        if format=="docx" { try DOCXWriter.document(transcript.text).write(to:destination,options:.atomic);return }
        let attributed=NSAttributedString(string:transcript.text,attributes:[.font:NSFont.systemFont(ofSize:12),.foregroundColor:NSColor.black])
        var page=CGRect(x:0,y:0,width:595,height:842)
        let temporary=destination.deletingLastPathComponent().appendingPathComponent(".CopyBar-"+UUID().uuidString+".pdf")
        defer { try? FileManager.default.removeItem(at:temporary) }
        guard let context=CGContext(temporary as CFURL,mediaBox:&page,nil) else { throw ToolkitError.processFailed }
        let framesetter=CTFramesetterCreateWithAttributedString(attributed);var position=0,pages=0
        repeat {
            try Task.checkCancellation();pages+=1;guard pages<10000 else { throw ToolkitError.tooLarge };context.beginPDFPage(nil)
            let frame=CTFramesetterCreateFrame(framesetter,CFRange(location:position,length:0),CGPath(rect:page.insetBy(dx:40,dy:40),transform:nil),nil)
            CTFrameDraw(frame,context);let visible=CTFrameGetVisibleStringRange(frame)
            guard visible.length>0 || attributed.length==0 else { throw ToolkitError.processFailed };position+=visible.length;context.endPDFPage()
        } while position<attributed.length
        context.closePDF()
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath:destination.path) { _ = try FileManager.default.replaceItemAt(destination,withItemAt:temporary) }
        else { try FileManager.default.moveItem(at:temporary,to:destination) }
    }
}
