import AppKit
import Combine
import ImageIO
import AVFoundation
import PDFKit

enum JobState:String,Codable,Sendable {
    case pending,preparing,downloading,processing,compressing,transcribing,exporting,completed,failed,cancelled,paused
    var terminal:Bool { [.completed,.failed,.cancelled].contains(self) }
    var running:Bool { !terminal && self != .pending && self != .paused }
    var title:String {
        switch self {
        case .pending:return tr("Queued","В очереди","У черзі");case .preparing:return tr("Preparing","Подготовка","Підготовка")
        case .downloading:return tr("Downloading","Скачивание","Завантаження");case .processing:return tr("Processing","Обработка","Обробка")
        case .compressing:return tr("Compressing","Сжатие","Стиснення");case .transcribing:return tr("Transcribing","Распознавание","Розпізнавання")
        case .exporting:return tr("Exporting","Экспорт","Експорт");case .completed:return tr("Completed","Готово","Готово");case .failed:return tr("Failed","Ошибка","Помилка")
        case .cancelled:return tr("Cancelled","Отменено","Скасовано");case .paused:return tr("Paused","Приостановлено","Призупинено")
        }
    }
}
struct JobRecord:Codable,Identifiable,Sendable {
    var id=UUID()
    var source:ContentReference
    // Optional for backwards-compatible decoding of existing single-source jobs.
    var additionalSources:[ContentReference]? = nil
    var kind:ContentKind
    var action:SmartAction
    var options:ActionOptions
    var created=Date()
    var state=JobState.pending
    var progress=0.0
    var speed=0.0
    var stage=0
    var priority=0
    var outputs:[URL]=[]
    var intermediate:[URL]=[]
    var issue:String?
    var transcriptFiles:[URL] { speech ? outputs.filter { $0.pathExtension.lowercased()=="json" && $0.lastPathComponent.hasPrefix("Transcript") }:[] }
    var sources:[ContentReference] { [source]+(additionalSources ?? []) }
    var speech:Bool { [.transcribe,.lecture,.podcast].contains(action) || options.customSteps.contains(.transcribe) }
    var videoEncode:Bool { action == .smallVideo || (kind == .video || kind == .directURL && ContentDetector.fileKind(source.url.pathExtension) == .video) && [.convert,.compress].contains(action) }
}
private final class JobPersistence:@unchecked Sendable {
    private let lock=NSLock()
    private var revision=0
    func save(_ records:[JobRecord],revision:Int,to url:URL) throws {
        lock.lock();defer { lock.unlock() }
        guard revision>=self.revision else { return };self.revision=revision
        try StorageManager.atomicJSON(records,to:url)
    }
}
enum WorkflowEvent:Sendable { case state(JobState,Double,Double),checkpoint([URL],Int),output(Int,URL) }
@MainActor
final class SmartTaskManager:ObservableObject {
    static let shared=SmartTaskManager()
    @Published private(set) var jobs:[JobRecord]
    @Published var errorMessage=""
    var onCompletion:((JobRecord)->Void)?
    private var active:[UUID:Task<Void,Never>]=[:]
    private var paused=Set<UUID>()
    private var generations:[UUID:UUID]=[:]
    private var revision=0
    private let persistence=JobPersistence()
    private let storageURL:URL
    private let cacheRoot:URL?
    private let outputRoot:URL?
    private let cleanupEnabled:Bool?
    private var shuttingDown=false
    var activeCount:Int { jobs.filter { $0.state.running || $0.state == .pending }.count }
    init(storageURL:URL=StorageManager.support.appendingPathComponent("tasks.json"),cacheRoot:URL?=nil,outputRoot:URL?=nil,cleanupEnabled:Bool?=nil) {
        self.storageURL=storageURL;self.cacheRoot=cacheRoot;self.outputRoot=outputRoot;self.cleanupEnabled=cleanupEnabled
        let data=try? Data(contentsOf:storageURL)
        jobs=(data.flatMap { try? JSONDecoder().decode([JobRecord].self,from:$0) } ?? []).map { record in
            var r=record;if r.state.running || r.state == .pending { r.state = .paused;r.issue=S.interrupted };return r
        }
    }
    enum EnqueueResult:Equatable { case queued,alreadyQueued,rejected }
    @discardableResult
    func enqueue(_ content:DetectedContent,action:SmartAction,options:ActionOptions) -> EnqueueResult {
        do {
            _ = try options.validated();guard !action.immediate,content.references.count==content.kinds.count,ActionResolver.actions(for:content).contains(action) else { throw ToolkitError.invalid }
            guard !shuttingDown else { return .rejected }
            var added=false
            let batches = action == .createArchive ? [Array(content.references.indices)] : content.references.indices.map { [$0] }
            for batch in batches {
                guard let index=batch.first else { continue }
                let references=batch.map { content.references[$0] },urls=Set(references.map(\.url))
                if !jobs.contains(where:{ !$0.state.terminal && Set($0.sources.map(\.url))==urls && $0.action==action && $0.options==options }) {
                    var record=JobRecord(source:references[0],kind:content.kinds[index],action:action,options:options)
                    if references.count>1 { record.additionalSources=Array(references.dropFirst()) };jobs.append(record);added=true
                }
            }
            if added { persist();schedule() };return added ? .queued:.alreadyQueued
        } catch { errorMessage=error.localizedDescription;return .rejected }
    }
    private func persist() {
        revision+=1;let r=revision,snapshot=jobs
        let persistence=self.persistence,url=storageURL
        Task { do { try await Task.detached { try persistence.save(snapshot,revision:r,to:url) }.value } catch { self.errorMessage=error.localizedDescription } }
    }
    // Critical checkpoint writes are a barrier, not fire-and-forget. The
    // worker must not export or discard cached files until the queue records them.
    private func persistImmediately() throws {
        revision+=1
        try persistence.save(jobs,revision:revision,to:storageURL)
    }
    func cancel(_ id:UUID,pause:Bool=false) {
        guard let index=jobs.firstIndex(where:{$0.id==id}),!jobs[index].state.terminal else { return }
        if let task=active[id] {
            if pause { paused.insert(id) } else { paused.remove(id) }
            task.cancel()
        } else {
            paused.remove(id)
            jobs[index].state=pause ? .paused:.cancelled
            jobs[index].issue=nil;jobs[index].speed=0
            persist();schedule()
        }
    }
    func retry(_ id:UUID) {
        guard active[id]==nil,let index=jobs.firstIndex(where:{$0.id==id}),jobs[index].state.terminal || jobs[index].state == .paused else { return }
        jobs[index].state = .pending;jobs[index].issue=nil
        jobs[index].progress=0;jobs[index].speed=0
        if jobs[index].stage>0 && (jobs[index].intermediate.isEmpty || !jobs[index].intermediate.allSatisfy({ FileManager.default.fileExists(atPath:$0.path) })) {
            jobs[index].stage=0;jobs[index].intermediate=[]
        }
        paused.remove(id);persist();schedule()
    }
    func prioritize(_ id:UUID) { if let index=jobs.firstIndex(where:{$0.id==id}) { jobs[index].priority+=1;persist();schedule() } }
    func clearCompleted() { jobs.removeAll { $0.state.terminal };persist() }
    private func event(_ event:WorkflowEvent,id:UUID,generation:UUID) throws {
        guard generations[id]==generation,let index=jobs.firstIndex(where:{$0.id==id}),!jobs[index].state.terminal else {
            if case .state = event { return }
            throw CancellationError()
        }
        switch event {
        case .state(let state,let value,let speed):
            guard !shuttingDown,active[id]?.isCancelled != true else { return }
            if jobs[index].stage>=1 && state == .downloading || jobs[index].stage>=2 && state != .exporting { return }
            jobs[index].state=state;jobs[index].progress=max(0,min(1,value));jobs[index].speed=max(0,speed)
        case .checkpoint(let files,let stage):
            jobs[index].intermediate=files;jobs[index].stage=stage;try persistImmediately()
        case .output(let position,let output):
            if position < jobs[index].outputs.count { jobs[index].outputs[position]=output }
            else { jobs[index].outputs.append(output) }
            try persistImmediately()
        }
    }
    private func eligible(_ candidate:JobRecord)->Bool {
        let running=jobs.filter { active[$0.id] != nil }
        if [.serious,.critical].contains(ProcessInfo.processInfo.thermalState),!running.isEmpty { return false }
        if !candidate.source.url.isFileURL,running.filter({!$0.source.url.isFileURL}).count>=max(1,min(2,UserDefaults.standard.integer(forKey:"smartParallel"))) { return false }
        if candidate.speech,running.contains(where:{$0.speech}) { return false }
        if candidate.videoEncode,running.contains(where:{$0.videoEncode}) { return false }
        if candidate.source.url.isFileURL && !candidate.speech && !candidate.videoEncode,running.contains(where:{$0.source.url.isFileURL && !$0.speech && !$0.videoEncode}) { return false }
        return true
    }
    private func schedule() {
        guard !shuttingDown else { return }
        while let record=jobs.filter({$0.state == .pending && active[$0.id]==nil}).sorted(by:{$0.priority == $1.priority ? $0.created<$1.created:$0.priority>$1.priority}).first(where:eligible) {
            let id=record.id,generation=UUID(),root=outputRoot ?? StorageManager.output,cacheRoot=self.cacheRoot,cleanup=cleanupEnabled ?? UserDefaults.standard.bool(forKey:"smartCleanup")
            generations[id]=generation
            if let index=jobs.firstIndex(where:{$0.id==id}) { jobs[index].state = .preparing }
            active[id]=Task { [weak self] in
                let worker=Task.detached { try await WorkflowEngine.run(record,root:root,cleanup:false,cacheRoot:cacheRoot) { [weak self] event in
                    guard let self else { throw CancellationError() }
                    try await self.event(event,id:id,generation:generation)
                } }
                do {
                    try await withTaskCancellationHandler { try await worker.value } onCancel:{ worker.cancel() }
                    try Task.checkCancellation()
                    if let self,!self.shuttingDown,let index=self.jobs.firstIndex(where:{$0.id==id}) {
                        self.jobs[index].state = .completed;self.jobs[index].progress=1;self.jobs[index].speed=0
                        // Preserve checkpoints and export receipts until the
                        // completed queue state is durably saved.
                        let completed=self.jobs[index]
                        try self.persistImmediately()
                        if cleanup {
                            let folder=(cacheRoot ?? StorageManager.cache).appendingPathComponent("Tasks").appendingPathComponent(id.uuidString)
                            await Task.detached { try? FileManager.default.removeItem(at:folder) }.value
                        }
                        self.onCompletion?(completed)
                    }
                } catch {
                    if let self,!self.shuttingDown,let index=self.jobs.firstIndex(where:{$0.id==id}) {
                        let cancelled=Task.isCancelled || error is CancellationError
                        let pause=self.paused.remove(id) != nil
                        self.jobs[index].state=cancelled ? (pause ? .paused:.cancelled):.failed
                        self.jobs[index].issue=cancelled ? nil:error.localizedDescription;self.jobs[index].speed=0
                    }
                }
                guard let self else { return };self.active[id]=nil;self.generations[id]=nil;self.persist();self.schedule()
            }
        }
    }
    func shutdown() {
        shuttingDown=true
        for id in active.keys { paused.insert(id);active[id]?.cancel() }
        for index in jobs.indices where jobs[index].state.running || jobs[index].state == .pending { jobs[index].state = .paused;jobs[index].issue=S.interrupted }
        // Flush before AppKit exits; older asynchronous writes cannot replace it.
        do { try persistImmediately() } catch { errorMessage=error.localizedDescription }
    }
}
enum WorkflowEngine {
    static func run(_ record:JobRecord,root:URL,cleanup:Bool,cacheRoot:URL?=nil,event:@escaping @Sendable(WorkflowEvent) async throws -> Void) async throws {
        try Task.checkCancellation()
        _ = try record.options.validated()
        let directory=try StorageManager.directory((cacheRoot ?? StorageManager.cache).appendingPathComponent("Tasks").appendingPathComponent(record.id.uuidString))
        var files=record.intermediate.filter { FileManager.default.fileExists(atPath:$0.path) },stage=record.stage
        if stage>0 && (files.isEmpty || files.count != record.intermediate.count) { files=[];stage=0 }
        let source=record.source.resolve()
        if stage==0 {
            if source.isFileURL {
                files=record.sources.map { $0.resolve() }
                guard files.allSatisfy({$0.isFileURL && FileManager.default.fileExists(atPath:$0.path)}) else { throw ToolkitError.unavailable }
            }
            else if record.action == .download || record.kind == .directURL {
                try await event(.state(.downloading,0,0));files=[try await NativeDownloadEngine().fetch(source,directory:try StorageManager.directory(directory.appendingPathComponent("Download"))) { p in Task { try? await event(.state(.downloading,p.fraction,p.bytesPerSecond)) } }]
            } else {
                try await event(.state(.downloading,0,0));files=try await MediaDownloadEngine.download(source,action:record.action,options:record.options,into:try StorageManager.directory(directory.appendingPathComponent("Download")),resumeJob:record.id) { fraction in Task { try? await event(.state(.downloading,fraction,0)) } }
            }
            stage=1;try await event(.checkpoint(files,stage))
        }
        try Task.checkCancellation()
        if stage==1 {
            if record.action == .createArchive {
                try await event(.state(.compressing,0,0))
                files=[try await ArchiveEngine.create(files,format:record.options.format.isEmpty ? "zip":record.options.format,into:directory)]
            } else if source.isFileURL || (record.kind == .directURL && record.action != .download) || record.speech || record.action == .smallVideo || !record.options.customSteps.isEmpty {
                var results:[URL]=[]
                for (index,file) in files.enumerated() {
                    try Task.checkCancellation();let work=try StorageManager.directory(directory.appendingPathComponent("Process-\(index)-\(UUID().uuidString)"))
                    let action:SmartAction=record.action == .smallVideo ? .compress:[SmartAction.transcribe,.lecture,.podcast].contains(record.action) ? .transcribe:record.action
                    var processed=try await process(file,action:action,options:record.options,directory:work,event:event)
                    if !source.isFileURL && [SmartAction.transcribe,.lecture,.podcast].contains(record.action) { processed.insert(file,at:0) }
                    for (index,step) in record.options.customSteps.enumerated() {
                        var next:[URL]=[];let stepDirectory=try StorageManager.directory(work.appendingPathComponent("Step-\(index)"))
                        for input in processed {
                            guard ActionResolver.actions(for:ContentDetector.kind(input)).contains(step) else { throw ToolkitError.invalid }
                            var stepOptions=record.options
                            if step == .extractAudio { stepOptions.format="m4a" }
                            if step == .transcribe,ContentDetector.kind(input) == .audio { next.append(input) }
                            next += try await process(input,action:step,options:stepOptions,directory:stepDirectory,event:event)
                        };processed=next
                    }
                    results += processed
                };files=results
            }
            stage=2
        }
        guard !files.isEmpty else { throw ToolkitError.verification }
        // Recommit resumed stage-two checkpoints as well: a previous failed
        // write may have left them only in the in-memory record.
        try await event(.checkpoint(files,stage))
        try Task.checkCancellation()
        try await event(.state(.exporting,0,0))
        var audio:URL?
        for (index,file) in files.enumerated() {
            try Task.checkCancellation()
            if index<record.outputs.count,FileManager.default.fileExists(atPath:record.outputs[index].path) {
                let existing=record.outputs[index]
                if [.audio,.video].contains(ContentDetector.kind(existing)) { audio=existing }
                continue
            }
            if record.speech,file.pathExtension=="json",let audio,let data=try? Data(contentsOf:file),var transcript=try? JSONDecoder().decode(Transcript.self,from:data) { transcript.source=audio;try transcript.rendered("json").write(to:file,options:.atomic) }
            let preferred=index<record.outputs.count ? record.outputs[index]:nil
            let journal=directory.appendingPathComponent("ExportReceipts").appendingPathComponent("\(index).json")
            let output=try StorageManager.publishRecoverably(file,category:category(file,action:record.action),root:root,journal:journal,preferred:preferred)
            if [.audio,.video].contains(ContentDetector.kind(output)) { audio=output };try await event(.output(index,output))
        }
        try Task.checkCancellation();if cleanup { try? FileManager.default.removeItem(at:directory) }
    }
    static func category(_ file:URL,action:SmartAction)->String {
        switch ContentDetector.kind(file) {
        case .video:return "Video";case .audio:return "Audio";case .image:return "Images";case .archive:return "Archives";default:break
        }
        if [.transcribe,.lecture,.podcast].contains(action) { return "Transcriptions" };if [.extract,.createArchive].contains(action) { return "Archives" };return "Documents"
    }
    static func process(_ source:URL,action:SmartAction,options:ActionOptions,directory:URL,event:@escaping @Sendable(WorkflowEvent) async throws -> Void) async throws -> [URL] {
        let state:JobState=action == .transcribe ? .transcribing:action == .compress ? .compressing:.processing
        try await event(.state(state,0,0));let progress:@Sendable(Double)->Void={ value in Task { try? await event(.state(state,value,0)) } }
        switch action {
        case .transcribe:return try await WhisperEngine.transcribe(source,options:options,into:directory,progress:progress)
        case .frames:return [try await NativeMediaEngine.frames(source,interval:options.frameInterval,into:directory)]
        case .createArchive:return [try await ArchiveEngine.create([source],format:options.format.isEmpty ? "zip":options.format,into:directory)]
        case .extract:let output=directory.appendingPathComponent(source.deletingPathExtension().lastPathComponent);try await ArchiveEngine.extract(source,into:output);return [output]
        case .info:
            let values=try source.resourceValues(forKeys:[.fileSizeKey,.contentTypeKey]),output=directory.appendingPathComponent(source.lastPathComponent+"-Info.json")
            try JSONSerialization.data(withJSONObject:["name":source.lastPathComponent,"bytes":values.fileSize ?? 0,"type":values.contentType?.identifier ?? "unknown"],options:[.prettyPrinted]).write(to:output);return [output]
        default:break
        }
        switch ContentDetector.kind(source) {
        case .image:return [try await ImageEngine.process(source,action:action,options:options,into:directory,progress:progress)]
        case .audio,.video:return [try await NativeMediaEngine.export(source,action:action,options:options,into:directory,progress:progress)]
        case .pdf:return [try PDFEngine.process(source,action:action,into:directory)]
        default:throw ToolkitError.unavailable
        }
    }
}
