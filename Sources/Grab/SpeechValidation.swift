import Foundation
import AVFoundation

final class SpeechProgress:@unchecked Sendable {
    private let lock=NSLock()
    private var maximum=0.0
    private var processing=false
    private var launched=false
    func markLaunched() { lock.lock();defer { lock.unlock() };launched=true }
    var didLaunch:Bool { lock.lock();defer { lock.unlock() };return launched }
    func update(_ value:Double) { lock.lock();defer { lock.unlock() };maximum=max(maximum,value);if value>0.4 && value<1 { processing=true } }
    var value:Double { lock.lock();defer { lock.unlock() };return maximum }
    var sawProcessing:Bool { lock.lock();defer { lock.unlock() };return processing }
}
private func speechWordErrorRate(_ expected:String,_ actual:String)->Double {
    func words(_ text:String)->[String] { text.lowercased().components(separatedBy:CharacterSet.letters.inverted).filter { !$0.isEmpty } }
    let reference=words(expected),hypothesis=words(actual)
    guard !reference.isEmpty else { return 0 }
    var previous=Array(0...hypothesis.count)
    for (i,word) in reference.enumerated() {
        var row=[i+1]+Array(repeating:0,count:hypothesis.count)
        for (j,other) in hypothesis.enumerated() { row[j+1]=min(previous[j+1]+1,row[j]+1,previous[j]+(word==other ? 0:1)) }
        previous=row
    }
    return Double(previous[hypothesis.count])/Double(reference.count)
}

// Opt-in, network-using development validation. Not run by normal builds/launches.
// Downloads two models through the production manager and uses synthetic speech.
func runSpeechValidation(root:URL,logger:@escaping @Sendable(String)->Void) async throws {
    let root=try StorageManager.directory(root)
    var count=0
    func check(_ condition:Bool,_ name:String) throws {
        guard condition else { throw GrabError.message("FAIL: "+name) }
        count+=1;logger("PASS: "+name)
    }
    logger("Updating/verifying the Whisper engine through the production installer…")
    let engine=try await DependencyManager.shared.install(.whisper)
    try check(FileManager.default.isExecutableFile(atPath:engine.path),"production Whisper engine installation")
    let models=["small-q5_1","large-v3-turbo-q5_0"],model="small-q5_1"
    for model in models {
        if (try? await ModelManager.shared.url(model)) == nil {
            logger("Downloading verified Whisper "+model+" model…")
            try await ModelManager.shared.download(model) { _ in }
        }
    }
    logger("Model ready; preparing synthetic speech fixtures…")
    let fixtures:[(String,String,String)]=[
        ("en","Samantha","Today we are testing local speech recognition. The photographer works in the studio and adjusts the lighting."),
        ("uk","Lesya","Сьогодні ми перевіряємо розпізнавання української мови. Фотограф працює у студії та налаштовує світло."),
        ("ru","Milena (Russian (Russia))","Сегодня мы проверяем распознавание русской речи. Фотограф работает в студии и настраивает свет.")
    ]
    var sources:[String:URL]=[:]
    for (language,voice,text) in fixtures {
        let source=root.appendingPathComponent("speech-\(language).aiff")
        try? FileManager.default.removeItem(at:source)
        _ = try await ProcessRunner.run(URL(fileURLWithPath:"/usr/bin/say"),["-v",voice,"-o",source.path,text])
        let duration=try await AVURLAsset(url:source).load(.duration).seconds
        try check(duration.isFinite && duration>3,"nonempty synthesized "+language+" audio")
        sources[language]=source
        for model in models {
        var options=ActionOptions();options.model=model;options.language=language
        let directory=try StorageManager.directory(root.appendingPathComponent("Run-\(language)-\(model)-\(UUID().uuidString)"))
        let progress=SpeechProgress(),started=Date()
        let outputs=try await WhisperEngine.transcribe(source,options:options,into:directory) { progress.update($0) }
        let elapsed=Date().timeIntervalSince(started)
        let json=outputs.first(where:{$0.pathExtension=="json"})!
        let transcript=try JSONDecoder().decode(Transcript.self,from:Data(contentsOf:json))
        try check(!transcript.text.isEmpty && transcript.language==language,language+" transcription and language")
        try check(outputs.count==5 && outputs.allSatisfy({StorageManager.size($0)>0}),language+" TXT/SRT/VTT/Markdown/JSON exports")
        try check(transcript.segments.allSatisfy({$0.start.isFinite && $0.end.isFinite && $0.start>=0 && $0.end >= $0.start && $0.end<=duration+2}),language+" subtitle timestamps within source duration")
        try check(progress.value==1,language+" progress reaches completion")
        try check(progress.sawProcessing,language+" engine reports intermediate transcription progress")
        logger(String(format:"MEASURED: %@ · %@ · audio %.2f s · elapsed %.2f s · real-time factor %.3f · synthetic WER %.1f%%",model,language,duration,elapsed,elapsed/duration,speechWordErrorRate(text,transcript.text)*100))
        logger("SYNTHETIC "+model+" "+language+": "+transcript.text)
        }
    }
    guard let english=sources["en"] else { throw ToolkitError.verification }
    var automatic=ActionOptions();automatic.model=model;automatic.language="auto"
    let autoFiles=try await WhisperEngine.transcribe(english,options:automatic,into:try StorageManager.directory(root.appendingPathComponent("Auto-"+UUID().uuidString))) { _ in }
    let detected=try JSONDecoder().decode(Transcript.self,from:Data(contentsOf:autoFiles.first(where:{$0.pathExtension=="json"})!))
    try check(detected.language=="en" && !detected.text.isEmpty,"automatic speech language detection")
    var cpu=automatic;cpu.hardware=false;cpu.language="en"
    let cpuFiles=try await WhisperEngine.transcribe(english,options:cpu,into:try StorageManager.directory(root.appendingPathComponent("CPU-"+UUID().uuidString))) { _ in }
    try check(cpuFiles.count==5,"CPU-only Whisper execution")
    let cancelledDirectory=try StorageManager.directory(root.appendingPathComponent("Cancelled-"+UUID().uuidString))
    let longSource=root.appendingPathComponent("long-synthetic.aiff")
    try? FileManager.default.removeItem(at:longSource)
    _ = try await ProcessRunner.run(URL(fileURLWithPath:"/usr/bin/say"),["-v","Samantha","-o",longSource.path,Array(repeating:fixtures[0].2,count:30).joined(separator:" ")])
    let longDuration=try await AVURLAsset(url:longSource).load(.duration).seconds
    try check(longDuration>=60,"long synthetic source for cancellation under load")
    try await verifySpeechCancellation(longSource,options:cpu,output:cancelledDirectory)
    try check(true,"Whisper cancellation after launch removes temporary files and unpublished results")
    logger("SPEECH VALIDATION: \(count) checks passed")
}


// A single small, synthetic English fixture exercises the production first-use
// installer and actual local recognition. No user files leave the Mac.
func runSpeechSmoke(root:URL) async throws {
    let root=try StorageManager.directory(root)
    let source=root.appendingPathComponent("smoke-speech.aiff")
    _ = try await ProcessRunner.run(URL(fileURLWithPath:"/usr/bin/say"),["-v","Samantha","-o",source.path,"Today we are testing local speech recognition. The photographer works in the studio and adjusts the lighting."])
    var options=ActionOptions();options.model="small-q5_1";options.language="en"
    let output=try StorageManager.directory(root.appendingPathComponent("output"))
    let progress=SpeechProgress()
    print("SPEECH SMOKE: verifying bundled executable")
    _ = try await MediaDownloadEngine.ensure(.whisper)
    print("SPEECH SMOKE: verifying/downloading pinned model")
    _ = try await ModelManager.shared.ensure(options.model) { _ in }
    print("SPEECH SMOKE: executing recognition")
    options.hardware=false // virtual CI hosts may not expose Metal
    let files=try await WhisperEngine.transcribe(source,options:options,into:output) { progress.update($0) }
    guard let json=files.first(where:{$0.pathExtension=="json"}),files.count==5,files.allSatisfy({StorageManager.size($0)>0}) else { throw ToolkitError.verification }
    let transcript=try Transcript.load(json)
    guard transcript.language=="en",transcript.wordCount>=5,progress.value==1,
          speechWordErrorRate("Today we are testing local speech recognition. The photographer works in the studio and adjusts the lighting.",transcript.text)<=0.5 else { throw ToolkitError.verification }
    print("PASS: real offline Whisper inference, first-use installer, TXT/SRT/VTT/MD/JSON output")
    print("SPEECH SMOKE: "+transcript.text)
}


// CI reliability suite uses generated, non-user audio. Fixtures for Ukrainian
// and Russian are created by the developer workflow with eSpeak NG, avoiding
// dependency on optional Apple voice downloads on a headless runner.
func runSpeechReliability(root:URL,fixtures:URL) async throws {
    let root=try StorageManager.directory(root)
    let expected=[
        "uk":"Сьогодні ми перевіряємо розпізнавання української мови. Фотограф працює у студії та налаштовує світло.",
        "ru":"Сегодня мы проверяем распознавание русской речи. Фотограф работает в студии и настраивает свет."
    ]
    var failures:[String]=[]
    var options=ActionOptions();options.model="small-q5_1";options.hardware=false
    // Verify process cancellation first, independently of language quality.
    do {
        let source=fixtures.appendingPathComponent("long.wav")
        let duration=try await AVURLAsset(url:source).load(.duration).seconds
        guard duration.isFinite,duration>=120 else { throw ToolkitError.verification }
        let output=try StorageManager.directory(root.appendingPathComponent("Cancelled"))
        var cpu=options;cpu.language="en";cpu.model="small-q5_1"
        try await verifySpeechCancellation(source,options:cpu,output:output)
        print("PASS: long recording cancelled after Whisper launch; no partial exports or temporary PCM")
    } catch is CancellationError { throw CancellationError() }
    catch { failures.append("long recording cancellation");print("FAIL: long recording cancellation · "+error.localizedDescription) }
    // Run each measurement independently; a language error must not prevent
    // exercising the other language, model or cancellation path.
    for model in ["small-q5_1","large-v3-turbo-q5_0"] {
        options.model=model
        for language in ["uk","ru"] {
            for auto in [false,true] {
                options.language=auto ? "auto":language
                let label=model+" "+language+" "+options.language
                do {
                    let source=fixtures.appendingPathComponent(language+".wav")
                    let duration=try await AVURLAsset(url:source).load(.duration).seconds
                    guard duration.isFinite,duration>3 else { throw ToolkitError.verification }
                    let output=try StorageManager.directory(root.appendingPathComponent(model+"-"+language+"-"+options.language))
                    let progress=SpeechProgress(),start=Date()
                    let files=try await WhisperEngine.transcribe(source,options:options,into:output) { progress.update($0) }
                    guard let json=files.first(where:{$0.pathExtension=="json"}),files.count==5,files.allSatisfy({StorageManager.size($0)>0}) else { throw ToolkitError.verification }
                    let transcript=try Transcript.load(json),wer=speechWordErrorRate(expected[language]!,transcript.text)
                    print(String(format:"SPEECH RELIABILITY: %@ · audio %.2fs · elapsed %.2fs · WER %.1f%% · detected %@ · %@",label,duration,Date().timeIntervalSince(start),wer*100,transcript.language,transcript.text))
                    guard transcript.language==language,transcript.wordCount>=5,wer<=0.65,
                          progress.value==1,transcript.duration<=duration+2 else { throw ToolkitError.verification }
                    print("PASS: "+label)
                } catch is CancellationError { throw CancellationError() }
                catch { failures.append(label);print("FAIL: "+label+" · "+error.localizedDescription) }
            }
        }
    }
    if !failures.isEmpty { throw GrabError.message("Speech reliability checks failed: "+failures.joined(separator:", ")) }
    print("SPEECH RELIABILITY PASSED: multilingual explicit/auto, long recording cancellation")
}

// Synchronize on successful process launch rather than optional CLI progress text.
private func verifySpeechCancellation(_ source:URL,options:ActionOptions,output:URL) async throws {
    let progress=SpeechProgress()
    let job=Task {
        try await WhisperEngine.transcribe(source,options:options,into:output,onInferenceStart:{ progress.markLaunched() }) { progress.update($0) }
    }
    defer { job.cancel() }
    let deadline=Date().addingTimeInterval(75)
    while !progress.didLaunch && progress.value<1 && Date()<deadline {
        try await Task.sleep(for:.milliseconds(100))
    }
    if progress.didLaunch { try await Task.sleep(for:.milliseconds(200)) }
    let started=progress.didLaunch && progress.value<1
    let clock=ContinuousClock(),cancelledAt=clock.now
    job.cancel()
    do { _ = try await job.value;throw GrabError.message("FAIL: long Whisper task finished instead of cancelling") }
    catch is CancellationError {
        let remaining=try FileManager.default.contentsOfDirectory(atPath:output.path)
        guard started,remaining.isEmpty,clock.now-cancelledAt < .seconds(10) else { throw ToolkitError.verification }
    }
}
