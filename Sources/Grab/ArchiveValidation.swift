import Foundation
import zlib

// Uses an isolated filesystem and queue; never reads or changes the user's tasks.
func runArchiveValidation(root:URL,logger:@escaping @Sendable(String)->Void) async throws -> Int {
    let fm=FileManager.default
    let work=try StorageManager.directory(root.appendingPathComponent("ArchiveScenarios"))
    var count=0
    func check(_ condition:Bool,_ name:String) throws {
        guard condition else { throw GrabError.message("FAIL: "+name) }
        count+=1;logger("PASS: "+name)
    }
    let a=try StorageManager.directory(work.appendingPathComponent("A")),b=try StorageManager.directory(work.appendingPathComponent("B"))
    let first=a.appendingPathComponent("Фото.txt"),second=b.appendingPathComponent("Фото.txt")
    let firstBytes=Data("Перший файл · first".utf8),secondBytes=Data("Второй файл · second".utf8)
    try firstBytes.write(to:first);try secondBytes.write(to:second)
    let folder=try StorageManager.directory(work.appendingPathComponent("Folder"))
    try Data("Nested content".utf8).write(to:folder.appendingPathComponent("nested.txt"))
    let empty=folder.appendingPathComponent("empty.txt");try Data().write(to:empty)
    let batch=ContentDetector.detect(urls:[first,second,folder])
    try check(ActionResolver.actions(for:batch).contains(.createArchive),"archive action for mixed local files and folders")
    try check(!ActionResolver.actions(for:ContentDetector.detect(text:"ordinary clipboard text")).contains(.createArchive),"plain clipboard text has no archive action")
    try check(!ActionResolver.actions(for:ContentDetector.detect(text:"https://example.org/a.mp4")).contains(.createArchive),"remote URL has no archive action")
    try check(!ActionResolver.actions(for:ContentDetector.detect(urls:[work.appendingPathComponent("Unsupported.aar")])).contains(.extract),"unsupported archive extraction is not offered")
    for format in ["zip","tar","tgz"] {
        let destination=try StorageManager.directory(work.appendingPathComponent(format))
        let archive=try await ArchiveEngine.create([first,second,folder],format:format,into:destination)
        let extracted=destination.appendingPathComponent("Extracted")
        try await ArchiveEngine.extract(archive,into:extracted)
        try check(try Data(contentsOf:extracted.appendingPathComponent("Фото.txt"))==firstBytes && Data(contentsOf:extracted.appendingPathComponent("Фото (1).txt"))==secondBytes,format+" preserves same-named inputs")
        try check(try String(contentsOf:extracted.appendingPathComponent("Folder/nested.txt"),encoding:.utf8)=="Nested content" && fm.fileExists(atPath:extracted.appendingPathComponent("Folder/empty.txt").path),format+" preserves nested and empty files")
        if format=="tgz" {
            let longName=destination.appendingPathComponent("Archive.tar.gz"),other=destination.appendingPathComponent("TarGZIP")
            try fm.copyItem(at:archive,to:longName);try await ArchiveEngine.extract(longName,into:other)
            try check(try Data(contentsOf:other.appendingPathComponent("Фото.txt"))==firstBytes,"TAR.GZ extension extracts the archive contents")
        }
        do { try await ArchiveEngine.extract(archive,into:extracted);throw GrabError.message("FAIL: existing extraction destination accepted") }
        catch is ToolkitError { try check(try Data(contentsOf:extracted.appendingPathComponent("Фото.txt"))==firstBytes,format+" refuses to overwrite existing destination") }
    }
    func gzip(_ bytes:Data,to url:URL) throws {
        guard let handle=gzopen(url.path,"wb") else { throw ToolkitError.processFailed }
        let written=bytes.withUnsafeBytes { gzwrite(handle,$0.baseAddress,UInt32(bytes.count)) }
        let status=gzclose(handle)
        guard written==bytes.count,status==Z_OK else { throw ToolkitError.processFailed }
    }
    let raw=work.appendingPathComponent("Text.txt.gz"),rawExtracted=work.appendingPathComponent("GZIP")
    try gzip(firstBytes,to:raw);try await ArchiveEngine.extract(raw,into:rawExtracted)
    try check(try Data(contentsOf:rawExtracted.appendingPathComponent("Text.txt"))==firstBytes,"GZIP extracts a single file exactly")
    let compressedBytes=try Data(contentsOf:raw)
    for damage in ["Truncated","BadCRC"] {
        let damaged=work.appendingPathComponent(damage+".gz"),damagedOutput=work.appendingPathComponent(damage)
        var bytes=compressedBytes
        if damage=="Truncated" { bytes.removeLast(4) } else { bytes[bytes.count-8] ^= 1 }
        try bytes.write(to:damaged)
        do { try await ArchiveEngine.extract(damaged,into:damagedOutput);throw GrabError.message("FAIL: damaged gzip accepted") }
        catch is ToolkitError { try check(!fm.fileExists(atPath:damagedOutput.path),damage+" GZIP is rejected without publishing output") }
    }
    let bomb=work.appendingPathComponent("Large.txt.gz"),bombDestination=work.appendingPathComponent("Bomb")
    try gzip(Data(repeating:0,count:2*1024*1024),to:bomb)
    do { try await ArchiveEngine.extract(bomb,into:bombDestination);throw GrabError.message("FAIL: gzip expansion limit") }
    catch is ToolkitError { try check(!fm.fileExists(atPath:bombDestination.path),"GZIP expansion limit removes partial output") }
    let invalid=work.appendingPathComponent("Invalid.tgz"),invalidDestination=work.appendingPathComponent("Invalid")
    try Data("not a gzip archive".utf8).write(to:invalid)
    do { try await ArchiveEngine.extract(invalid,into:invalidDestination);throw GrabError.message("FAIL: invalid gzip accepted") }
    catch is ToolkitError { try check(!fm.fileExists(atPath:invalidDestination.path),"invalid GZIP leaves no output") }
    let link=work.appendingPathComponent("Link.txt")
    try fm.createSymbolicLink(at:link,withDestinationURL:first)
    do { _ = try await ArchiveEngine.create([link],format:"zip",into:work);throw GrabError.message("FAIL: symbolic link accepted") }
    catch is ToolkitError { try check(try Data(contentsOf:first)==firstBytes,"archive creation rejects symbolic links and preserves originals") }
    let unsafe=work.appendingPathComponent("Unsafe.tar"),unsafeDestination=work.appendingPathComponent("Unsafe")
    // Construct a real link header directly: some macOS tar invocations silently
    // omit links they cannot access under the test runner's sandbox.
    var unsafeBytes=Data(repeating:0,count:1536)
    func tarField(_ value:String,at offset:Int) { unsafeBytes.replaceSubrange(offset..<offset+value.utf8.count,with:value.utf8) }
    tarField("External",at:0);tarField("0000777",at:100);tarField("0000000",at:108);tarField("0000000",at:116)
    tarField("00000000000",at:124);tarField("00000000000",at:136);tarField("        ",at:148)
    unsafeBytes[156]=50;tarField("../outside",at:157);tarField("ustar",at:257);tarField("00",at:263)
    let checksum=unsafeBytes.prefix(512).reduce(0) { $0+Int($1) }
    tarField(String(format:"%06o",checksum),at:148);unsafeBytes[154]=0;unsafeBytes[155]=32
    try unsafeBytes.write(to:unsafe)
    do { try await ArchiveEngine.extract(unsafe,into:unsafeDestination);throw GrabError.message("FAIL: archive symbolic link extracted") }
    catch is ToolkitError { try check(!fm.fileExists(atPath:unsafeDestination.path),"TAR rejects embedded symbolic links before extraction") }

    // Exercise actual scheduling, persistence, recovery and retry through the public API.
    let queueURL=work.appendingPathComponent("queue/tasks.json"),queueCache=work.appendingPathComponent("QueueCache"),queueOutput=work.appendingPathComponent("Results")
    let manager=await SmartTaskManager(storageURL:queueURL,cacheRoot:queueCache,outputRoot:queueOutput,cleanupEnabled:false)
    let options:ActionOptions={ var options=ActionOptions();options.format="zip";return options }()
    let enqueueResults=await MainActor.run {
        [manager.enqueue(batch,action:.createArchive,options:options),manager.enqueue(batch,action:.createArchive,options:options)]
    }
    try check(enqueueResults == [.queued,.alreadyQueued],"quick enqueue reports duplicate jobs accurately")
    try check(await manager.jobs.count==1,"multi-file selection creates one deduplicated queue job")
    func finished(_ manager:SmartTaskManager) async throws -> JobRecord {
        let deadline=Date().addingTimeInterval(15)
        while Date()<deadline {
            if let record=await manager.jobs.first,record.state.terminal || record.state == .paused { return record }
            try await Task.sleep(for:.milliseconds(20))
        }
        throw GrabError.message("FAIL: queue timeout")
    }
    let completed=try await finished(manager)
    try check(completed.state == .completed && completed.outputs.count==1 && completed.sources.count==3,"queued archive publishes one result with all sources")
    if let output=completed.outputs.first {
        let extracted=work.appendingPathComponent("QueueExtracted");try await ArchiveEngine.extract(output,into:extracted)
        try check(try Data(contentsOf:extracted.appendingPathComponent("Фото (1).txt"))==secondBytes,"queued archive contains the second input")
    }
    let encoded=try JSONEncoder().encode(completed)
    let decoded=try JSONDecoder().decode(JobRecord.self,from:encoded)
    try check(decoded.sources.count==3,"multi-source job survives JSON persistence")
    var legacy=try JSONSerialization.jsonObject(with:encoded) as! [String:Any];legacy.removeValue(forKey:"additionalSources")
    let old=try JSONDecoder().decode(JobRecord.self,from:JSONSerialization.data(withJSONObject:legacy))
    try check(old.sources.count==1,"legacy single-source jobs remain readable")
    var interrupted=completed;interrupted.state = .processing
    interrupted.source=ContentReference(work.appendingPathComponent("Unavailable-original"));interrupted.additionalSources=nil
    let restartURL=work.appendingPathComponent("restart/tasks.json")
    try StorageManager.atomicJSON([interrupted],to:restartURL)
    let restarted=await SmartTaskManager(storageURL:restartURL,cacheRoot:queueCache,outputRoot:queueOutput,cleanupEnabled:false)
    try check(await restarted.jobs.first?.state == .paused,"unfinished jobs restart paused")
    // The source files disappear, but the durable processed checkpoint still works.
    for output in completed.outputs { try fm.removeItem(at:output) }
    await restarted.retry(completed.id)
    let recovered=try await finished(restarted)
    try check(recovered.state == .completed && recovered.outputs.count==1 && recovered.outputs.allSatisfy({fm.fileExists(atPath:$0.path)}),"retry restores a deleted exported result from checkpoint")

    // Simulate reopening a three-item export with the first result missing.
    let cache=try StorageManager.directory(work.appendingPathComponent("PlaylistCheckpoint"))
    let exports=try StorageManager.directory(work.appendingPathComponent("PlaylistExports"))
    var playlist=interrupted
    playlist.stage=2
    playlist.intermediate=[]
    playlist.outputs=[]
    for index in 1...3 {
        let item=cache.appendingPathComponent("item-\(index).mp4")
        try Data([UInt8(index)]).write(to:item)
        let result=try StorageManager.publish(item,category:"Video",root:exports)
        playlist.intermediate.append(item)
        playlist.outputs.append(result)
    }
    try fm.removeItem(at:playlist.outputs[0])
    let playlistURL=work.appendingPathComponent("playlist/tasks.json")
    try StorageManager.atomicJSON([playlist],to:playlistURL)
    let playlistManager=await SmartTaskManager(storageURL:playlistURL,cacheRoot:queueCache,outputRoot:exports,cleanupEnabled:false)
    await playlistManager.retry(playlist.id)
    let repaired=try await finished(playlistManager)
    try check(repaired.state == .completed && repaired.outputs == playlist.outputs,"retry preserves later playlist output paths")
    let published=try fm.contentsOfDirectory(at:playlist.outputs[0].deletingLastPathComponent(),includingPropertiesForKeys:nil)
    try check(published.map(\.lastPathComponent).sorted()==playlist.outputs.map(\.lastPathComponent).sorted(),"retry restores missing playlist item without duplicate exports")
    try check(try Data(contentsOf:playlist.outputs[0])==Data([1]),"restored playlist item matches its checkpoint")
    await playlistManager.shutdown()

    // Crash after rename, before persisting the output event: the receipt
    // identifies the already-exported bytes without inventing another name.
    let receiptRoot=try StorageManager.directory(work.appendingPathComponent("ReceiptExports"))
    let receipt=work.appendingPathComponent("ReceiptJournal/0.json")
    let staged=cache.appendingPathComponent("recovery.txt")
    try Data("original checkpoint".utf8).write(to:staged)
    let publishedFirst=try StorageManager.publishRecoverably(staged,category:"Documents",root:receiptRoot,journal:receipt)
    let publishedAgain=try StorageManager.publishRecoverably(staged,category:"Documents",root:receiptRoot,journal:receipt)
    try check(publishedFirst==publishedAgain,"receipt recovers exported file after rename without a duplicate")
    try Data("user edit".utf8).write(to:publishedFirst)
    let newOutput=try StorageManager.publishRecoverably(staged,category:"Documents",root:receiptRoot,journal:receipt)
    try check(newOutput != publishedFirst && (try Data(contentsOf:publishedFirst))==Data("user edit".utf8),"receipt never overwrites a changed destination")
    try fm.removeItem(at:newOutput)
    let restored=try StorageManager.publishRecoverably(staged,category:"Documents",root:receiptRoot,journal:receipt,preferred:newOutput)
    try check(restored==newOutput && (try Data(contentsOf:restored))==Data("original checkpoint".utf8),"receipt restores missing export at its recorded path")

    let cancelURL=work.appendingPathComponent("cancel/tasks.json")
    let cancelled=await SmartTaskManager(storageURL:cancelURL,cacheRoot:queueCache,outputRoot:queueOutput)
    await MainActor.run {
        cancelled.enqueue(batch,action:.createArchive,options:options)
        if let id=cancelled.jobs.first?.id { cancelled.cancel(id) }
    }
    let cancelledRecord=try await finished(cancelled)
    try check(cancelledRecord.state == .cancelled && cancelledRecord.outputs.isEmpty,"cancelled archive job publishes no result")
    let pauseURL=work.appendingPathComponent("pause/tasks.json")
    let pauseManager=await SmartTaskManager(storageURL:pauseURL,cacheRoot:queueCache,outputRoot:queueOutput,cleanupEnabled:false)
    await MainActor.run {
        pauseManager.enqueue(batch,action:.createArchive,options:options)
        if let id=pauseManager.jobs.first?.id { pauseManager.cancel(id,pause:true);pauseManager.cancel(id) }
    }
    let pauseCancelled=try await finished(pauseManager)
    try check(pauseCancelled.state == .cancelled && pauseCancelled.outputs.isEmpty,"cancel overrides pending pause")
    await pauseManager.retry(pauseCancelled.id)
    let afterCancelRetry=try await finished(pauseManager)
    try check(afterCancelRetry.state == .completed && afterCancelRetry.outputs.count==1,"retry after pause and cancel completes once")
    await pauseManager.shutdown()

    var emptyCheckpoint=interrupted
    emptyCheckpoint.stage=2;emptyCheckpoint.intermediate=[];emptyCheckpoint.outputs=[]
    let emptyURL=work.appendingPathComponent("empty-checkpoint/tasks.json")
    try StorageManager.atomicJSON([emptyCheckpoint],to:emptyURL)
    let emptyManager=await SmartTaskManager(storageURL:emptyURL,cacheRoot:queueCache,outputRoot:queueOutput,cleanupEnabled:false)
    await emptyManager.retry(emptyCheckpoint.id)
    let emptyResult=try await finished(emptyManager)
    try check(emptyResult.state == .failed && emptyResult.outputs.isEmpty,"empty checkpoint with missing original cannot report success")
    await emptyManager.shutdown()

    // If queue persistence breaks between preparation and publication, the
    // worker must stop. Once storage is repaired, retry uses its checkpoint.
    var barrier=interrupted;barrier.id=UUID();barrier.state = .paused
    barrier.stage=1;barrier.source=ContentReference(first);barrier.intermediate=[first]
    barrier.outputs=[]
    let barrierURL=work.appendingPathComponent("barrier/tasks.json")
    let barrierOutput=work.appendingPathComponent("BarrierResults")
    try StorageManager.atomicJSON([barrier],to:barrierURL)
    let barrierManager=await SmartTaskManager(storageURL:barrierURL,cacheRoot:queueCache,outputRoot:barrierOutput,cleanupEnabled:false)
    try fm.removeItem(at:barrierURL)
    // An existing nonempty directory cannot be atomically replaced by a file.
    _ = try StorageManager.directory(barrierURL)
    try Data([1]).write(to:barrierURL.appendingPathComponent("Blocker"))
    await barrierManager.retry(barrier.id)
    let blocked=try await finished(barrierManager)
    try check(blocked.state == .failed && blocked.stage==2 && blocked.outputs.isEmpty && !fm.fileExists(atPath:barrierOutput.path),"failed checkpoint persistence prevents publication")
    await barrierManager.retry(barrier.id)
    let stillBlocked=try await finished(barrierManager)
    try check(stillBlocked.state == .failed && stillBlocked.intermediate==blocked.intermediate && stillBlocked.outputs.isEmpty && !fm.fileExists(atPath:barrierOutput.path),"retry cannot bypass an unwritten stage-two checkpoint")
    try fm.removeItem(at:barrierURL)
    await barrierManager.retry(barrier.id)
    let afterRepair=try await finished(barrierManager)
    try check(afterRepair.state == .completed && afterRepair.outputs.count==1 && afterRepair.intermediate==blocked.intermediate,"retry after persistence failure reuses the processed checkpoint")
    let durable=try JSONDecoder().decode([JobRecord].self,from:Data(contentsOf:barrierURL))
    try check(durable.first?.state == .completed && durable.first?.outputs==afterRepair.outputs,"completed job and exact output persisted after repair")
    await barrierManager.shutdown()

    let stopURL=work.appendingPathComponent("shutdown/tasks.json")
    let stopped=await SmartTaskManager(storageURL:stopURL,cacheRoot:queueCache,outputRoot:queueOutput)
    await MainActor.run { stopped.enqueue(batch,action:.createArchive,options:options);stopped.shutdown() }
    try await Task.sleep(for:.milliseconds(150))
    let saved=try JSONDecoder().decode([JobRecord].self,from:Data(contentsOf:stopURL))
    try check(saved.first?.state == .paused,"shutdown flushes paused state without stale-write overwrite")
    await manager.shutdown();await restarted.shutdown();await cancelled.shutdown();await stopped.shutdown()
    logger("ARCHIVE VALIDATION: \(count) checks passed")
    return count
}
