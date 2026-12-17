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
    try check(WhisperEngine.progressFraction("whisper_print_progress_callback: progress =    42%")==0.42,"Whisper progress parses padded callback")
    try check(WhisperEngine.progressFraction("progress = 101%")==nil && WhisperEngine.progressFraction("progress = nan%")==nil,"invalid Whisper progress rejected")
    try check(transcript.matchingIndices("ПРИВІТ")==[0] && transcript.matchingIndices("other").isEmpty,"transcript search is Unicode case insensitive")
    try check(transcript.wordCount==2 && transcript.duration==3.4,"transcript statistics retain exact time and words")
    let receipt=ModelReceipt(bytes:2_000_000,sha256:String(repeating:"a",count:64))
    try check(receipt.accepts(size:2_000_000) && !receipt.accepts(size:1_999_999),"verified model receipt rejects truncated data")
    try check(!ModelReceipt(bytes:2_000_000,sha256:String(repeating:"z",count:64)).valid,"model receipt rejects invalid digest")
    let modelRoot=try StorageManager.directory(root.appendingPathComponent("TestModels")),modelFile=modelRoot.appendingPathComponent("ggml-small.bin")
    try Data(repeating:0,count:2_000_000).write(to:modelFile)
    let manager=ModelManager(root:modelRoot)
    do { _ = try await manager.url("small");throw GrabError.message("FAIL: truncated legacy model accepted") } catch ToolkitError.missingModel { try check(true,"truncated legacy model is not installed") }
    try StorageManager.atomicJSON(receipt,to:modelFile.appendingPathExtension("receipt.json"))
    do { _ = try await manager.url("small");throw GrabError.message("FAIL: unknown model digest accepted") } catch ToolkitError.verification { try check(true,"receipt must match pinned model digest") }
    try check(WhisperModel.available.allSatisfy { $0.digest.count==64 && $0.downloadURL.path.contains(WhisperModel.revision) },"all model downloads are pinned to publisher revision and digest")
    try Data([0]).write(to:modelFile)
    do { _ = try await manager.url("small");throw GrabError.message("FAIL: damaged model accepted") } catch ToolkitError.verification { try check(true,"damaged verified model is rejected") }
    try await manager.remove("small")
    try check(!FileManager.default.fileExists(atPath:modelFile.path) && !FileManager.default.fileExists(atPath:modelFile.appendingPathExtension("receipt.json").path),"model removal clears receipt")
    let streamed=try await ProcessRunner.run(URL(fileURLWithPath:"/usr/bin/printf"),["%s",String(repeating:"a",count:10000)],maxOutput:1,captureOutput:false)
    try check(streamed.data.isEmpty,"long subprocess output can be drained without retention or overflow")
    let launchProbe=SpeechProgress()
    let sleeping=Task {
        try await ProcessRunner.run(URL(fileURLWithPath:"/bin/sleep"),["30"],onLaunch:{ launchProbe.markLaunched() })
    }
    defer { sleeping.cancel() }
    let clock=ContinuousClock(),launchDeadline=clock.now.advanced(by:.seconds(5))
    while !launchProbe.didLaunch && clock.now<launchDeadline { try await Task.sleep(for:.milliseconds(50)) }
    let launched=launchProbe.didLaunch,cancelledAt=clock.now
    sleeping.cancel()
    do { _ = try await sleeping.value;throw GrabError.message("FAIL: launched child process was not cancelled") }
    catch is CancellationError { try check(launched && clock.now-cancelledAt < .seconds(8),"launched subprocess cancels promptly without depending on output") }
    let editedURL=root.appendingPathComponent("Edited.json")
    var edited=transcript;edited.segments[0].text="Виправлений текст"
    try TranscriptExporter.saveEdits(edited,to:editedURL)
    let reopened=try Transcript.load(editedURL)
    try check(reopened.text==edited.text && reopened.source==source && reopened.segments[0].start==1.2,"edited transcript reopens with source and timestamps")
    do { try TranscriptExporter.saveEdits(edited,to:source);throw GrabError.message("FAIL: audio overwrite") }
    catch ToolkitError.invalid { try check(!FileManager.default.fileExists(atPath:source.path),"saving transcript edits cannot overwrite source audio") }
    let editedTextURL=root.appendingPathComponent("Edited.txt")
    try TranscriptExporter.export(reopened,format:"txt",to:editedTextURL)
    try check(try String(contentsOf:editedTextURL,encoding:.utf8)==edited.text,"export reads the edited transcript text")
    do { try TranscriptExporter.export(edited,format:"txt",to:source);throw GrabError.message("FAIL: source overwrite by export") }
    catch ToolkitError.invalid { try check(!FileManager.default.fileExists(atPath:source.path),"transcript export cannot overwrite source") }
    var invalid=edited;invalid.segments[0].end = -1
    do { try TranscriptExporter.saveEdits(invalid,to:editedURL);throw GrabError.message("FAIL: invalid edited timestamps") }
    catch ToolkitError.verification { try check(try Transcript.load(editedURL).text==edited.text,"invalid edits cannot replace valid transcript") }
    var job=JobRecord(source:ContentReference(source),kind:.audio,action:.transcribe,options:ActionOptions())
    job.outputs=[editedURL,root.appendingPathComponent("Transcript (1).json"),editedTextURL]
    try check(job.transcriptFiles.count==1 && job.transcriptFiles[0].lastPathComponent=="Transcript (1).json","completion only selects transcript result files")
    let publication=try StorageManager.directory(root.appendingPathComponent("TranscriptPublication"))
    let bundle=try TranscriptExporter.publishBundle(reopened,into:publication)
    try check(bundle.count==5 && Set(bundle.map{$0.deletingLastPathComponent()}).count==1 && bundle.allSatisfy{StorageManager.size($0)>0},"transcript bundle publishes all five formats in one directory")
    try check(try Transcript.load(bundle.first(where:{$0.pathExtension=="json"})!).text==edited.text,"published JSON matches edited transcript")
    let snapshot=try FileManager.default.contentsOfDirectory(atPath:publication.path)
    do { _ = try TranscriptExporter.publishBundle(invalid,into:publication);throw GrabError.message("FAIL: invalid transcript bundle") }
    catch ToolkitError.verification { try check(try FileManager.default.contentsOfDirectory(atPath:publication.path)==snapshot,"invalid transcript leaves completed bundle unchanged") }
    let blocked=Task {
        try await Task.sleep(for:.seconds(1))
        return try TranscriptExporter.publishBundle(reopened,into:publication)
    }
    blocked.cancel()
    do { _ = try await blocked.value;throw GrabError.message("FAIL: cancelled publish") }
    catch is CancellationError { try check(try FileManager.default.contentsOfDirectory(atPath:publication.path)==snapshot,"cancelled publish leaves no partial result") }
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
