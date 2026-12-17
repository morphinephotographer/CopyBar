import Foundation
import AVFoundation

private final class SpeechProgress:@unchecked Sendable {
    private let lock=NSLock()
    private var maximum=0.0
    private var processing=false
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
    let cancelOptions=cpu
    let cancelled=Task { try await WhisperEngine.transcribe(longSource,options:cancelOptions,into:cancelledDirectory) { _ in } }
    try await Task.sleep(for:.seconds(2));cancelled.cancel()
    do { _ = try await cancelled.value;throw GrabError.message("FAIL: Whisper cancellation") }
    catch is CancellationError { try check(!FileManager.default.fileExists(atPath:cancelledDirectory.appendingPathComponent("Transcript.txt").path),"Whisper cancellation produces no completed transcript") }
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
