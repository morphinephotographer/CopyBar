import Foundation

func runTranscriptionValidation(root:URL,logger:@escaping @Sendable(String)->Void) async throws -> Int {
    var count=0
    func check(_ condition:Bool,_ name:String) throws {
        guard condition else { throw GrabError.message("FAIL: "+name) };count+=1;logger("PASS: "+name)
    }
    let source=root.appendingPathComponent("Audio.wav")
    let raw=Data(#"{"result":{"language":"uk"},"transcription":[{"offsets":{"from":1200,"to":3400},"text":"  Привіт, світе!  "}]}"#.utf8)
    let transcript=try Transcript.parse(raw,source:source)
    try check(transcript.language=="uk" && transcript.text=="Привіт, світе!","Whisper JSON language and Unicode text")
    try check(transcript.segments.first?.start==1.2 && transcript.segments.first?.end==3.4,"Whisper millisecond offsets")
    for offsets in [("-1","100"),("200","100")] {
        let invalid=Data("{\"transcription\":[{\"offsets\":{\"from\":\(offsets.0),\"to\":\(offsets.1)},\"text\":\"test\"}]}".utf8)
        do { _ = try Transcript.parse(invalid,source:source);throw GrabError.message("FAIL: invalid speech offsets") }
        catch ToolkitError.verification { try check(true,"invalid Whisper offsets rejected") }
    }
    for json in [#"{"transcription":[]}"#,#"{"transcription":[{"offsets":{"from":0,"to":100},"text":"  "}]}"#] {
        do { _ = try Transcript.parse(Data(json.utf8),source:source);throw GrabError.message("FAIL: empty speech accepted") }
        catch ToolkitError.noSpeech { try check(true,"empty Whisper output reports no recognized speech") }
    }
    try check(Transcript.timestamp(360001.999)=="100:00:01,999","long-recording subtitle timestamps")
    try check(!Transcript.timestamp(Double.greatestFiniteMagnitude).isEmpty,"extreme subtitle offsets cannot overflow")
    let streamed=try await ProcessRunner.run(URL(fileURLWithPath:"/usr/bin/printf"),["%s",String(repeating:"a",count:10000)],maxOutput:1,captureOutput:false)
    try check(streamed.data.isEmpty,"long subprocess output can be drained without retention or overflow")
    let editedURL=root.appendingPathComponent("Edited.json")
    var edited=transcript;edited.segments[0].text="Виправлений текст"
    try TranscriptExporter.saveEdits(edited,to:editedURL)
    let reopened=try JSONDecoder().decode(Transcript.self,from:Data(contentsOf:editedURL))
    try check(reopened.text==edited.text && reopened.source==source && reopened.segments[0].start==1.2,"edited transcript reopens with source and timestamps")
    do { try TranscriptExporter.saveEdits(edited,to:source);throw GrabError.message("FAIL: audio overwrite") }
    catch ToolkitError.invalid { try check(!FileManager.default.fileExists(atPath:source.path),"saving transcript edits cannot overwrite source audio") }
    let installRoot=try StorageManager.directory(root.appendingPathComponent("Installer"))
    let fixture=installRoot.appendingPathComponent("whisper-cli");try Data("verified executable fixture".utf8).write(to:fixture)
    let archive=try await ArchiveEngine.create([fixture],format:"zip",into:installRoot)
    let unpacked=installRoot.appendingPathComponent("unpacked")
    try await DependencyManager.unpack(archive,isZIP:true,executableName:"whisper-cli",into:unpacked)
    try check(try Data(contentsOf:unpacked.appendingPathComponent("whisper-cli"))==Data(contentsOf:fixture),"ZIP component installer owns a fresh extraction directory")
    do { try await DependencyManager.unpack(archive,isZIP:true,executableName:"whisper-cli",into:unpacked);throw GrabError.message("FAIL: installer overwrite") }
    catch ToolkitError.invalid { try check(true,"component installer refuses an existing destination") }
    let single=installRoot.appendingPathComponent("single")
    try await DependencyManager.unpack(fixture,isZIP:false,executableName:"yt-dlp",into:single)
    try check(try Data(contentsOf:single.appendingPathComponent("yt-dlp"))==Data(contentsOf:fixture),"standalone component installer copies exact bytes")
    logger("TRANSCRIPTION/INSTALLER VALIDATION: \(count) checks passed");return count
}
