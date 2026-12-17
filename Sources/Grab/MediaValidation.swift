import Foundation
import AVFoundation

func runMediaValidation(root:URL,logger:@escaping @Sendable(String)->Void) async throws {
    _ = try StorageManager.directory(root)
    if Bundle.main.object(forInfoDictionaryKey:"CopyBarPlaylistCheck") as? Bool == true {
        let source=URL(string:"https://www.youtube.com/playlist?list=PLav47HAVZMjnTFVZL-aImCQIC0uLZtNCz")!
        logger("Testing official Blender Open Movies playlist, items 1–2…")
        var options=ActionOptions();options.playlist=true;options.playlistStart=1;options.playlistEnd=2;options.maxHeight=480;options.format="mp4"
        let files=try await MediaDownloadEngine.download(source,action:.video,options:options,into:root) { _ in }
        guard files.count==2,files[0].lastPathComponent.hasPrefix("001 - "),files[1].lastPathComponent.hasPrefix("002 - ") else { throw ToolkitError.verification }
        logger("PASS: two playlist items with ordered filenames")
        for file in files {
            let asset=AVURLAsset(url:file)
            guard !(try await asset.loadTracks(withMediaType:.video)).isEmpty,!(try await asset.loadTracks(withMediaType:.audio)).isEmpty else { throw ToolkitError.verification }
        }
        logger("PASS: both playlist results contain video and audio")
        options.playlistStart=2;options.playlistEnd=2;options.format="m4a"
        logger("Testing item 2 only as audio…")
        let selected=try await MediaDownloadEngine.download(source,action:.audio,options:options,into:root) { _ in }
        guard selected.count==1,selected[0].lastPathComponent.hasPrefix("002 - "),!(try await AVURLAsset(url:selected[0]).loadTracks(withMediaType:.audio)).isEmpty else { throw ToolkitError.verification }
        logger("PASS: non-first playlist range produces exactly one playable audio file")
        logger("PLAYLIST VALIDATION PASSED");return
    }
    if Bundle.main.object(forInfoDictionaryKey:"CopyBarYouTubeDownloadCheck") as? Bool == true {
        let source=URL(string:"https://www.youtube.com/watch?v=eRsGyueVLvQ")!
        let metadata=try await MediaDownloadEngine.metadata(source)
        guard metadata.title != nil,!(metadata.formats ?? []).isEmpty else { throw ToolkitError.verification }
        logger("PASS: official Sintel YouTube metadata and formats")
        var options=ActionOptions();options.format="mp4";options.maxHeight=480
        logger("Downloading and merging video/audio…")
        let video=try await MediaDownloadEngine.download(source,action:.video,options:options,into:root) { _ in }
        guard video.count==1,!(try await AVURLAsset(url:video[0]).loadTracks(withMediaType:.video)).isEmpty,!(try await AVURLAsset(url:video[0]).loadTracks(withMediaType:.audio)).isEmpty else { throw ToolkitError.verification }
        logger("PASS: real YouTube video with audio and automatic height verification")
        options.format="m4a"
        logger("Downloading audio only…")
        let audio=try await MediaDownloadEngine.download(source,action:.audio,options:options,into:root) { _ in }
        guard audio.count==1,!(try await AVURLAsset(url:audio[0]).loadTracks(withMediaType:.audio)).isEmpty else { throw ToolkitError.verification }
        logger("PASS: YouTube audio download")
        options.subtitleLanguage="en"
        logger("Downloading English subtitles…")
        let subtitles=try await MediaDownloadEngine.download(source,action:.subtitles,options:options,into:root) { _ in }
        guard !subtitles.isEmpty else { throw ToolkitError.verification }
        logger("PASS: YouTube subtitles")
        logger("YOUTUBE DOWNLOAD VALIDATION PASSED");return
    }
    if Bundle.main.object(forInfoDictionaryKey:"CopyBarYouTubeDiagnostics") as? Bool == true {
        let engine=try await MediaDownloadEngine.ensure(.ytdlp)
        for id in ["BaW_jenozKc","eRsGyueVLvQ"] {
            let url=URL(string:"https://www.youtube.com/watch?v="+id)!
            logger("Checking public source "+id)
            let args=try await MediaDownloadEngine.baseArguments(source:url)+["--skip-download","--no-playlist","--dump-single-json","--",url.absoluteString]
            do { _ = try await ProcessRunner.run(engine,args,captureOutput:false) { line in
                if line.contains("ERROR") || line.contains("Error") || line.contains("Exception") || line.contains("WARNING") {
                    logger(line.replacingOccurrences(of:"https?://[^\\s]+",with:"[URL]",options:.regularExpression))
                }
            };logger("SOURCE PASSED") } catch { logger("SOURCE FAILED: "+error.localizedDescription) }
        }
        return
    }
    let source=URL(string:"https://media.w3.org/2010/05/sintel/trailer.mp4")!
    logger("Testing W3C public Sintel sample; installing missing tools on demand…")
    let metadata=try await MediaDownloadEngine.metadata(source)
    guard metadata.title != nil else { throw ToolkitError.verification }
    logger("PASS: real source metadata")
    var options=ActionOptions();options.format="mp4";options.maxHeight=1080
    let files=try await MediaDownloadEngine.download(source,action:.video,options:options,into:root) { _ in }
    guard files.count==1,let video=files.first else { throw ToolkitError.verification }
    let asset=AVURLAsset(url:video)
    guard !(try await asset.loadTracks(withMediaType:.video)).isEmpty,!(try await asset.loadTracks(withMediaType:.audio)).isEmpty else { throw ToolkitError.verification }
    logger("PASS: actual downloaded video contains picture and sound")
    options.format="mp3"
    let audio=try await MediaDownloadEngine.download(source,action:.audio,options:options,into:root) { _ in }
    guard audio.count==1,audio[0].pathExtension=="mp3",!(try await AVURLAsset(url:audio[0]).loadTracks(withMediaType:.audio)).isEmpty else { throw ToolkitError.verification }
    logger("PASS: actual MP3 extraction")
    guard video.deletingLastPathComponent() != audio[0].deletingLastPathComponent() else { throw ToolkitError.verification }
    logger("PASS: independent attempt results exclude previous downloads")
    logger("MEDIA VALIDATION PASSED")
    do {
        logger("Testing YouTube public yt-dlp test video metadata…")
        let youtube=try await MediaDownloadEngine.metadata(URL(string:"https://www.youtube.com/watch?v=eRsGyueVLvQ")!)
        guard youtube.title != nil,!(youtube.formats ?? []).isEmpty else { throw ToolkitError.verification }
        logger("PASS: YouTube metadata with on-demand JavaScript runtime")
    } catch { logger("YOUTUBE CHECK NOT PASSED: "+error.localizedDescription) }

}

func runMediaSelectionValidation(root:URL,logger:@escaping @Sendable(String)->Void) throws -> Int {
    var count=0
    func check(_ value:Bool,_ name:String) throws {
        guard value else { throw GrabError.message("FAIL: "+name) };count+=1;logger("PASS: "+name)
    }
    var options=ActionOptions();options.maxHeight=720
    let automatic=try MediaDownloadEngine.selectionArguments(action:.video,options:options)
    try check(!automatic.contains(where:{$0.hasSuffix("/best")}),"resolution limit has no unlimited fallback")
    options.formatID="137"
    let selected=try MediaDownloadEngine.selectionArguments(action:.video,options:options)
    try check(selected.contains("137[acodec=none]+bestaudio/137"),"selected video-only stream receives audio")
    options.format="ogg"
    let ogg=try MediaDownloadEngine.selectionArguments(action:.audio,options:options)
    try check(ogg.contains("vorbis"),"OGG uses yt-dlp Vorbis encoder name")
    options.format="mp3";options.bitrate=128
    try check(try MediaDownloadEngine.selectionArguments(action:.audio,options:options).contains("128K"),"audio download bitrate is forwarded")
    let speech=try MediaDownloadEngine.selectionArguments(action:.transcribe,options:options)
    try check(speech==["--format","bestaudio/best"],"speech requests best audio without unnecessary extraction")
    let subtitles=try MediaDownloadEngine.selectionArguments(action:.subtitles,options:options)
    try check(subtitles.contains("--skip-download"),"subtitle action skips media download")
    options.formatID="137;rm"
    do { _ = try MediaDownloadEngine.selectionArguments(action:.video,options:options);throw GrabError.message("FAIL: unsafe format") }
    catch ToolkitError.invalid { try check(true,"invalid media format ID rejected") }
    let retryJob = UUID()
    let singleFolder = MediaDownloadEngine.downloadFolder(job: retryJob, playlist: false)
    try check(singleFolder == MediaDownloadEngine.downloadFolder(job: retryJob, playlist: false), "same job reuses partial downloads")
    try check(singleFolder != MediaDownloadEngine.downloadFolder(job: UUID(), playlist: false), "different jobs stay isolated")
    var normal = DownloadCompletionGate()
    try check(!normal.isReady,"download waits for delegate completion")
    normal.completeDelegate()
    try check(normal.isReady,"uncancelled download completes immediately")
    var delegateFirst = DownloadCompletionGate()
    delegateFirst.requestCancellation()
    delegateFirst.completeDelegate()
    try check(!delegateFirst.isReady,"cancel waits for resume data after delegate completion")
    delegateFirst.completeResumeCallback()
    try check(delegateFirst.isReady,"cancel completes when resume data has been saved")
    var resumeFirst = DownloadCompletionGate()
    resumeFirst.requestCancellation()
    resumeFirst.completeResumeCallback()
    try check(!resumeFirst.isReady,"cancel waits for delegate when resume callback arrives first")
    resumeFirst.completeDelegate()
    try check(resumeFirst.isReady,"both callback orderings release the queue slot")
    let limit = NativeDownloadEngine.maximumBytes
    for status in [403, 404, 503] {
        try check(NativeDownloadEngine.failure(status: status, received: 0, expected: -1) == .http(status), "preserve HTTP status")
    }
    try check(NativeDownloadEngine.failure(status: 206, received: limit, expected: -1) == nil, "accept boundary and unknown length")
    try check(NativeDownloadEngine.failure(status: 200, received: limit + 1, expected: -1) == .sizeLimit, "streamed size limit")
    try check(NativeDownloadEngine.failure(status: 200, received: 0, expected: limit + 1) == .sizeLimit, "declared size limit")
    let directory=try StorageManager.directory(root.appendingPathComponent("MediaResults"))
    for name in ["clip.mp4","clip.mp4.part","clip.srt","download-source.json","empty.mp3"] {
        try Data(name=="empty.mp3" ? []:[1,2,3]).write(to:directory.appendingPathComponent(name))
    }
    try check(try MediaDownloadEngine.resultFiles(in:directory,subtitles:false).map(\.lastPathComponent)==["clip.mp4"],"only completed nonempty media are returned")
    try check(try MediaDownloadEngine.resultFiles(in:directory,subtitles:true).map(\.lastPathComponent)==["clip.srt"],"subtitle output excludes media and bookkeeping files")
    let manifest=directory.appendingPathComponent("completed.jsonl")
    let clip=directory.appendingPathComponent("clip.mp4").standardizedFileURL
    try Data([1]).write(to:directory.appendingPathComponent("unused.f137.mp4"))
    let entry=try JSONEncoder().encode(clip.path)
    try (entry+Data([10])+entry).write(to:manifest)
    try check(try MediaDownloadEngine.completedPlaylistFiles(manifest:manifest,directory:directory).map(\.path)==[clip.path],"retry publishes only current final files once")
    try JSONEncoder().encode(directory.appendingPathComponent("clip.mp4.part").path).write(to:manifest)
    do { _=try MediaDownloadEngine.completedPlaylistFiles(manifest:manifest,directory:directory);throw GrabError.message("FAIL: unfinished playlist output") }
    catch ToolkitError.verification { try check(true,"retry rejects partial files in the output manifest") }
    let html="<h2>Download Snapshot Build</h2><a href=\"/download/macos/arm64/snapshot/ffmpeg.zip\">s</a><h2>Download Release Build</h2><a href=\"/download/macos/arm64/123_9.1/ffmpeg.zip\">r</a>"
    try check(try DependencyManager.releaseArchiveURL(html:html,architecture:"arm64",dependency:.ffmpeg).path=="/download/macos/arm64/123_9.1/ffmpeg.zip","FFmpeg installer selects architecture-specific release, not snapshot")
    do { _ = try DependencyManager.releaseArchiveURL(html:html,architecture:"amd64",dependency:.ffmpeg);throw GrabError.message("FAIL: wrong architecture") }
    catch ToolkitError.verification { try check(true,"missing architecture release fails closed") }
    let diagnostics=MediaDiagnostics();diagnostics.record("ERROR: Sign in to confirm you are not a bot https://private.example/?token=secret")
    try check(diagnostics.issue == .access && !(diagnostics.issue?.localizedDescription.contains("secret") ?? true),"media access failures are actionable without exposing private URLs")
    let formatError=MediaDiagnostics();formatError.record("ERROR: Requested format is not available")
    try check(formatError.issue == .format,"media format failures are distinguished from access errors")
    let unavailable=MediaDiagnostics();unavailable.record("ERROR: [youtube] example: This video is unavailable")
    try check(unavailable.issue == .unavailable,"YouTube unavailable-source wording is classified correctly")
    let captionMetadata=try JSONDecoder().decode(MediaMetadata.self,from:Data(#"{"subtitles":{"en":[{"ext":"vtt"}]},"automatic_captions":{"uk":[{"ext":"vtt"}],"en":[{"ext":"vtt"}]}}"#.utf8))
    try check(captionMetadata.subtitleLanguages==["en","uk"],"manual and automatic subtitle languages are combined without duplicates")
    var playlist=ActionOptions();playlist.playlist=true;playlist.playlistStart=2;playlist.playlistEnd=3
    try check(try MediaDownloadEngine.playlistArguments(playlist)==["--yes-playlist","--playlist-start","2","--playlist-end","3"],"playlist range is passed explicitly")
    for range in [(0,2),(2,1),(1,101)] {
        var invalid=playlist;invalid.playlistStart=range.0;invalid.playlistEnd=range.1
        do { _ = try invalid.validated();throw GrabError.message("FAIL: invalid playlist range") }
        catch ToolkitError.invalid { try check(true,"out-of-bounds or reversed playlist range rejected") }
    }
    var legacy=try JSONSerialization.jsonObject(with:JSONEncoder().encode(playlist)) as! [String:Any]
    legacy.removeValue(forKey:"playlistStart");legacy.removeValue(forKey:"playlistEnd")
    let restored=try JSONDecoder().decode(ActionOptions.self,from:JSONSerialization.data(withJSONObject:legacy))
    try check(restored.firstPlaylistItem==1 && restored.lastPlaylistItem==100,"legacy queue options decode with default playlist bounds")
    var single=playlist;single.playlist=false
    try check(try MediaDownloadEngine.playlistArguments(single)==["--no-playlist"],"single-video action excludes playlist traversal")
    single.playlistStart=999;single.playlistEnd=0
    try check(try MediaDownloadEngine.playlistArguments(single)==["--no-playlist"],"disabled playlist ignores hidden range values")
    playlist.formatID="137"
    try check(try !MediaDownloadEngine.selectionArguments(action:.video,options:playlist).contains(where:{$0.contains("137")}),"playlist ignores single-video format IDs from legacy settings")
    logger("MEDIA SELECTION VALIDATION: \(count) checks passed");return count
}
