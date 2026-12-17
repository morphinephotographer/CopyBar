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
        guard segments.contains(where:{!$0.text.isEmpty}) else { throw ToolkitError.noSpeech };return .init(language:raw.result?.language ?? "auto",source:source,segments:segments)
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
    static func transcribe(_ source:URL,options:ActionOptions,into directory:URL,progress:@escaping @Sendable(Double)->Void) async throws -> [URL] {
        _ = try options.validated()
        let model=try await ModelManager.shared.url(options.model),engine=try await DependencyManager.shared.executable(.whisper)
        let preparation=try StorageManager.directory(directory.appendingPathComponent("Audio"))
        var settings=options;settings.format="wav";settings.sampleRate=16000;settings.channels=1;settings.preserveMetadata=false
        let pcm:URL
        do { pcm=try await NativeMediaEngine.audioExport(source,format:"wav",options:settings,into:preparation) { progress($0*0.1) } }
        catch is CancellationError { throw CancellationError() }
        catch { pcm=try await FFmpegEngine.convert(source,action:.extractAudio,options:settings,into:preparation) { progress($0*0.1) } }
        let base=directory.appendingPathComponent("Transcript")
        var args=["--model",model.path,"--file",pcm.path,"--language",options.language,"--output-json","--output-file",base.path,"--print-progress"]
        if !options.hardware { args.append("--no-gpu") }
        _ = try await ProcessRunner.run(engine,args,directory:engine.deletingLastPathComponent(),maxOutput:256*1024,captureOutput:false) { line in
            if let range=line.range(of:"progress = "),let p=Double(line[range.upperBound...].replacingOccurrences(of:"%",with:"").trimmingCharacters(in:.whitespaces)) { progress(0.1+min(0.88,p*0.0088)) }
        }
        try Task.checkCancellation()
        let json=base.appendingPathExtension("json");guard StorageManager.size(json)<=32*1024*1024 else { throw ToolkitError.tooLarge }
        let transcript=try Transcript.parse(Data(contentsOf:json),source:source)
        let outputs=try ["txt","srt","vtt","md","json"].map { format in
            try Task.checkCancellation()
            let output=base.appendingPathExtension(format);try transcript.rendered(format).write(to:output,options:.atomic);return output
        }
        progress(1);return outputs
    }
}
enum TranscriptExporter {
    static func saveEdits(_ transcript:Transcript,to destination:URL) throws {
        guard destination.isFileURL,destination.pathExtension.lowercased()=="json" else { throw ToolkitError.invalid }
        try Task.checkCancellation()
        let data=try transcript.rendered("json")
        guard data.count<=32*1024*1024 else { throw ToolkitError.tooLarge }
        try data.write(to:destination,options:.atomic)
    }

    static func export(_ transcript:Transcript,format:String,to destination:URL) throws {
        if format != "pdf" && format != "docx" { try transcript.rendered(format).write(to:destination,options:.atomic);return }
        if format=="docx" { try DOCXWriter.document(transcript.text).write(to:destination,options:.atomic);return }
        let attributed=NSAttributedString(string:transcript.text,attributes:[.font:NSFont.systemFont(ofSize:12),.foregroundColor:NSColor.black])
        var page=CGRect(x:0,y:0,width:595,height:842)
        guard let context=CGContext(destination as CFURL,mediaBox:&page,nil) else { throw ToolkitError.processFailed }
        let framesetter=CTFramesetterCreateWithAttributedString(attributed);var position=0,pages=0
        repeat {
            try Task.checkCancellation();pages+=1;guard pages<10000 else { throw ToolkitError.tooLarge };context.beginPDFPage(nil)
            let frame=CTFramesetterCreateFrame(framesetter,CFRange(location:position,length:0),CGPath(rect:page.insetBy(dx:40,dy:40),transform:nil),nil)
            CTFrameDraw(frame,context);let visible=CTFrameGetVisibleStringRange(frame)
            guard visible.length>0 || attributed.length==0 else { throw ToolkitError.processFailed };position+=visible.length;context.endPDFPage()
        } while position<attributed.length
        context.closePDF()
    }
}
