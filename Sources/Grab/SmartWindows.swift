import AppKit
import SwiftUI
import AVKit
import UniformTypeIdentifiers

// Use the stable State property wrapper explicitly; no compiler-plugin process is needed.
typealias LocalState<Value> = SwiftUI.State<Value>

@MainActor private final class SuggestionPanel:NSPanel {
    override var canBecomeKey:Bool { true }
    override var canBecomeMain:Bool { false }
}
@MainActor final class SmartWindows {
    static let shared=SmartWindows()
    private var windows:[String:NSWindow]=[:]
    private var panel:NSPanel?
    private var expiry:Task<Void,Never>?
    private var hovered=false,interacting=false
    private var generation=UUID()
    func suggest(_ content:DetectedContent,force:Bool=false,action:SmartAction?=nil) {
        guard force || UserDefaults.standard.bool(forKey:"smartFloating") else { return }
        expiry?.cancel();panel?.orderOut(nil);hovered=false;interacting=false;generation=UUID()
        let window=SuggestionPanel(contentRect:CGRect(x:0,y:0,width:360,height:148),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        window.backgroundColor = .clear;window.isOpaque=false;window.hasShadow=true;window.level = .floating;window.hidesOnDeactivate=false
        window.becomesKeyOnlyIfNeeded=true;window.isReleasedWhenClosed=false;window.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary]
        window.contentView=NSHostingView(rootView:SmartSuggestionView(content:content,initial:action,onInteraction:{ [weak self] in self?.interacting=true;self?.expiry?.cancel();self?.resize(480) },onHover:{ [weak self] value in self?.hovered=value;self?.armExpiry() },onClose:{ [weak self] in self?.dismiss() }))
        panel=window;resize(148);window.orderFrontRegardless();armExpiry()
    }
    private func resize(_ height:CGFloat) {
        guard let panel,let frame=(NSScreen.screens.first(where:{$0.frame.contains(NSEvent.mouseLocation)}) ?? NSScreen.main)?.visibleFrame else { return }
        panel.setFrame(CGRect(x:frame.maxX-380,y:max(frame.minY+12,frame.maxY-height-12),width:360,height:min(height,frame.height-24)),display:true)
    }
    private func armExpiry() {
        expiry?.cancel();guard !hovered,!interacting else { return }
        let stamp=generation,seconds=max(2,min(60,UserDefaults.standard.double(forKey:"smartDuration")))
        expiry=Task { try? await Task.sleep(for:.seconds(seconds));guard !Task.isCancelled,generation==stamp,!hovered,!interacting else { return };dismiss() }
    }
    func dismiss() { expiry?.cancel();panel?.orderOut(nil);panel=nil }
    private func show<V:View>(_ key:String,title:String,size:CGSize,view:V) {
        let window=windows[key] ?? NSWindow(contentRect:CGRect(origin:.zero,size:size),styleMask:[.titled,.closable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
        window.title=title;window.titlebarAppearsTransparent=true;window.isReleasedWhenClosed=false;window.contentView=NSHostingView(rootView:view);window.setContentSize(size);window.minSize=CGSize(width:340,height:300);window.center();windows[key]=window
        window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
    }
    func tasks() { show("tasks",title:"CopyBar · "+S.tasks,size:CGSize(width:580,height:520),view:SmartTasksView()) }
    func settings() { show("smart",title:"CopyBar · "+S.smart,size:CGSize(width:480,height:640),view:SmartPreferencesView()) }
    func dependencies() { show("dependencies",title:S.models,size:CGSize(width:560,height:600),view:DependenciesView()) }
    func transcript(_ file:URL) {
        guard StorageManager.size(file)<32*1024*1024,let data=try? Data(contentsOf:file),let transcript=try? JSONDecoder().decode(Transcript.self,from:data) else { NSWorkspace.shared.open(file);return }
        show("transcript",title:tr("Transcription","Транскрипция","Транскрипція"),size:CGSize(width:720,height:620),view:TranscriptEditor(transcript:transcript,file:file))
    }
    func importFiles() {
        let chooser=NSOpenPanel();chooser.canChooseFiles=true;chooser.canChooseDirectories=true;chooser.allowsMultipleSelection=true
        if chooser.runModal() == .OK { let content=ToolkitContent(chooser.urls);ClipboardMonitor.shared.ingest(content,suggest:false);suggest(content,force:true) }
    }
}
func ToolkitContent(_ urls:[URL],text:String="")->DetectedContent {
    let kinds=urls.map { (try? $0.resourceValues(forKeys:[.isDirectoryKey]).isDirectory)==true ? ContentKind.folder:ContentDetector.kind($0) }
    return .init(text:text,references:urls.map(ContentReference.init),kinds:kinds)
}
private struct SmartSuggestionView:View {
    let content:DetectedContent
    var initial:SmartAction?
    let onInteraction:()->Void
    let onHover:(Bool)->Void
    let onClose:()->Void
    @LocalState private var selection:SmartAction?
    @LocalState private var options=ActionOptions.current
    @LocalState private var metadata:MediaMetadata?
    @LocalState private var loading=false
    @LocalState private var error=""
    @AppStorage("appTheme") private var theme="system"
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack { Text("CopyBar").font(.system(size:15,weight:.semibold));Spacer();Button(action:onClose) { Image(systemName:"xmark") }.buttonStyle(.plain).help(S.close) }
            Text(metadata?.title ?? content.title).font(.system(size:12)).foregroundStyle(.secondary).lineLimit(2)
            if let selection {
                ScrollView {
                    SmartOptionsView(kind:content.primary,action:selection,options:$options,metadata:metadata)
                    if let ref=content.references.first,!ref.url.isFileURL,selection != .download {
                        Button { loading=true;Task { do { metadata=try await MediaDownloadEngine.metadata(ref.url) } catch { self.error=error.localizedDescription };loading=false } } label:{ Label(tr("Load available formats","Получить доступные форматы","Отримати доступні формати"),systemImage:"list.bullet") }.disabled(loading)
                        if let image=metadata?.thumbnail { AsyncImage(url:image) { photo in photo.resizable().scaledToFit() } placeholder:{ ProgressView() }.frame(maxHeight:100) }
                        if let duration=metadata?.duration { Text(Duration.seconds(duration).formatted(.time(pattern:.hourMinuteSecond))).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red).lineLimit(3) }
                HStack { Button { SmartWindows.shared.dependencies() } label:{ Image(systemName:"shippingbox") }.help(S.models);Spacer();Button(S.start) { if selection == .convert { UserDefaults.standard.set(options.format,forKey:"smartLastFormat."+content.primary.rawValue) };SmartTaskManager.shared.enqueue(content,action:selection,options:options);SmartWindows.shared.tasks();onClose() }.buttonStyle(.borderedProminent) }
            } else {
                HStack(spacing:6) {
                    ForEach(Array(ActionResolver.actions(for:content).prefix(3))) { action in Button { choose(action) } label:{ Label(action.title,systemImage:action.symbol).font(.system(size:11)).frame(maxWidth:.infinity).padding(.vertical,5) }.buttonStyle(.bordered) }
                    Menu { ForEach(Array(ActionResolver.actions(for:content).dropFirst(3))) { action in Button(action.title) { choose(action) } } } label:{ Image(systemName:"ellipsis") }.menuStyle(.borderlessButton).fixedSize()
                }
            }
        }.padding(16).frame(width:360,height:selection==nil ? 148:480).modifier(GlassPanel(radius:22)).clipShape(RoundedRectangle(cornerRadius:22))
            .onHover(perform:onHover).onAppear { if let initial { choose(initial) } }
            .preferredColorScheme(theme=="dark" ? .dark:theme=="light" ? .light:nil)
    }
    private func choose(_ action:SmartAction) {
        if action == .open { for ref in content.references { NSWorkspace.shared.open(ref.resolve()) };onClose();return }
        if action == .copyLink { let board=NSPasteboard.general;board.clearContents();board.setString(content.references.map{$0.url.absoluteString}.joined(separator:"\n"),forType:.string);ClipboardMonitor.shared.suppressCurrentWrite();onClose();return }
        options=ActionOptions.current
        if action == .instagram { options.width=1440;options.quality=99;options.convertSRGB=true;options.preserveMetadata=false }
        if action == .convert || action == .video || action == .smallVideo { options.format=content.primary == .image ? "jpg":content.primary == .audio ? "m4a":(UserDefaults.standard.string(forKey:"smartVideoFormat") ?? "mp4") }
        if action == .convert,let last=UserDefaults.standard.string(forKey:"smartLastFormat."+content.primary.rawValue),!last.isEmpty { options.format=last }
        if action == .audio || action == .extractAudio { options.format=UserDefaults.standard.string(forKey:"smartAudioFormat") ?? "m4a" }
        if action == .compress,content.primary == .image { options.format=content.references.first?.url.pathExtension.lowercased() ?? "jpg";options.width=0 }
        if action == .createArchive { options.format="zip" };selection=action;onInteraction()
    }
}
struct SmartOptionsView:View {
    let kind:ContentKind
    let action:SmartAction
    @Binding var options:ActionOptions
    var metadata:MediaMetadata?
    private var speech:Bool { [.transcribe,.lecture,.podcast].contains(action) }
    private var audio:Bool { kind == .audio || [.audio,.extractAudio].contains(action) }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Label(action.title,systemImage:action.symbol).font(.headline)
            if speech {
                Picker(tr("Model","Модель","Модель"),selection:$options.model) { ForEach(WhisperModel.available) { Text($0.id).tag($0.id) } }
                Picker(S.language,selection:$options.language) { Text(S.automatic).tag("auto");Text("English").tag("en");Text("Українська").tag("uk");Text("Русский").tag("ru") }
                Toggle(tr("Hardware acceleration","Аппаратное ускорение","Апаратне прискорення"),isOn:$options.hardware)
            } else if action == .video {
                Picker(tr("Container","Контейнер","Контейнер"),selection:$options.format) { Text("MP4").tag("mp4");Text("MKV").tag("mkv") }
                Picker(tr("Maximum height","Максимальная высота","Максимальна висота"),selection:$options.maxHeight) { ForEach([480,720,1080,1440,2160,4320],id:\.self) { Text("\($0)p").tag($0) } }
            } else if action == .createArchive { Picker(tr("Format","Формат","Формат"),selection:$options.format) { ForEach(["zip","tar","tgz"],id:\.self) { Text($0.uppercased()).tag($0) } } }
            else if kind == .image && action != .info {
                if action != .instagram { Picker(tr("Format","Формат","Формат"),selection:$options.format) { Text(S.original).tag("");ForEach(["jpg","png","heic","tiff"],id:\.self) { Text($0.uppercased()).tag($0) } } }
                Picker(tr("Width","Ширина","Ширина"),selection:$options.width) { Text(S.original).tag(0);ForEach([1080,1440,3072],id:\.self) { Text("\($0) px").tag($0) } }
                if action != .instagram { TextField(tr("Custom width · 0 = original","Своя ширина · 0 = исходная","Власна ширина · 0 = початкова"),value:$options.width,format:.number) }
                HStack { Text(tr("Quality","Качество","Якість"));Slider(value:Binding(get:{Double(options.quality)},set:{options.quality=Int($0)}),in:1...100,step:1);Text("\(options.quality)").monospacedDigit() }
                if action == .instagram { Text("Post · Lanczos3 · JPEG 4:4:4 · sRGB").font(.caption).foregroundStyle(.secondary) }
                else { Toggle(tr("Convert to sRGB","Перевести в sRGB","Перетворити на sRGB"),isOn:$options.convertSRGB);Toggle(tr("Keep EXIF","Сохранить EXIF","Зберегти EXIF"),isOn:$options.preserveMetadata) }
            } else if [.video,.audio,.smallVideo,.compress,.convert,.extractAudio].contains(action) && kind != .pdf {
                Picker(tr("Format","Формат","Формат"),selection:$options.format) { Text(S.original).tag("");ForEach(audio ? ([.audio,.podcast].contains(action) ? ["m4a","mp3","wav","flac","ogg","opus"]:["m4a","mp3","wav","aiff","flac","ogg","opus"]):["mp4","mov","mkv","webm","avi"],id:\.self) { Text($0.uppercased()).tag($0) } }
                if !audio {
                    Picker(tr("Preset","Пресет","Пресет"),selection:$options.preset) { ForEach(MediaPreset.allCases,id:\.self) { Text($0.title).tag($0) } }
                    Picker(tr("Codec","Кодек","Кодек"),selection:$options.codec) { ForEach(["h264","hevc","prores","av1","vp9"],id:\.self) { Text($0.uppercased()).tag($0) } }
                    Picker(tr("Maximum height","Максимальная высота","Максимальна висота"),selection:$options.maxHeight) { ForEach([480,720,1080,1440,2160,4320],id:\.self) { Text("\($0)p").tag($0) } }
                    if options.preset == .target { TextField(tr("Target size · MB","Целевой размер · МБ","Цільовий розмір · МБ"),value:$options.targetMB,format:.number) }
                    if options.preset == .custom { TextField("FPS · 0 = "+S.original,value:$options.fps,format:.number) }
                }
                TextField(tr("Audio bitrate · kbps","Битрейт аудио · кбит/с","Бітрейт аудіо · кбіт/с"),value:$options.bitrate,format:.number)
                if audio { Picker(tr("Sample rate","Частота дискретизации","Частота дискретизації"),selection:$options.sampleRate) { ForEach([16000,22050,44100,48000,96000],id:\.self) { Text("\($0) Hz").tag($0) } };Picker(tr("Channels","Каналы","Канали"),selection:$options.channels) { Text(tr("Mono","Моно","Моно")).tag(1);Text(tr("Stereo","Стерео","Стерео")).tag(2) } }
                Toggle(tr("Keep metadata","Сохранить метаданные","Зберегти метадані"),isOn:$options.preserveMetadata)
                Toggle(tr("Hardware acceleration","Аппаратное ускорение","Апаратне прискорення"),isOn:$options.hardware)
            }
            if action == .frames { TextField(tr("Frame interval · seconds","Интервал кадров · секунды","Інтервал кадрів · секунди"),value:$options.frameInterval,format:.number) }
            if action == .subtitles {
                TextField(tr("Subtitle languages · en,uk,ru","Языки субтитров · en,uk,ru","Мови субтитрів · en,uk,ru"),text:$options.subtitleLanguage)
                if let languages=metadata?.subtitleLanguages,!languages.isEmpty {
                    Menu(tr("Available subtitle languages","Доступные языки субтитров","Доступні мови субтитрів")) {
                        ForEach(languages,id:\.self) { language in Button(language) { options.subtitleLanguage=language } }
                    }
                }
            }
            if [.mediaURL,.website].contains(kind) {
                Toggle(tr("Playlist · up to 100 items","Плейлист · до 100 элементов","Плейлист · до 100 елементів"),isOn:$options.playlist).onChange(of:options.playlist) { _,enabled in if enabled { options.formatID="" } }
                if options.playlist {
                    TextField(tr("First item","Первый элемент","Перший елемент"),value:Binding(get:{options.firstPlaylistItem},set:{options.playlistStart=$0}),format:.number)
                    TextField(tr("Last item · maximum 100","Последний элемент · максимум 100","Останній елемент · максимум 100"),value:Binding(get:{options.lastPlaylistItem},set:{options.playlistEnd=$0}),format:.number)
                }
                if let formats=metadata?.formats,action == .video,!options.playlist { Picker(tr("Available format","Доступный формат","Доступний формат"),selection:$options.formatID) { Text(S.automatic).tag("");ForEach(formats.filter { $0.vcodec != "none" }) { Text($0.title).tag($0.format_id) } } }
            }
            if kind == .video || action == .video || action == .smallVideo {
                DisclosureGroup(tr("Workflow","Сценарий","Сценарій")) {
                    Toggle(tr("Then extract audio","Затем извлечь аудио","Потім витягти аудіо"),isOn:Binding(get:{options.customSteps.contains(.extractAudio)},set:{options.customSteps=$0 ? [.extractAudio]:[]}))
                    Toggle(tr("Then transcribe","Затем распознать речь","Потім розпізнати мовлення"),isOn:Binding(get:{options.customSteps.contains(.transcribe)},set:{options.customSteps=$0 ? [.extractAudio,.transcribe]:[]}))
                }
            }
        }.font(.system(size:12)).textFieldStyle(.roundedBorder).padding(.vertical,4)
    }
}
struct SmartTasksView:View {
    @ObservedObject private var manager=SmartTaskManager.shared
    var body:some View {
        VStack(spacing:12) {
            HStack { Text(S.tasks).font(.title2.weight(.semibold));Spacer();Button { SmartWindows.shared.importFiles() } label:{ Image(systemName:"plus") };Button { SmartWindows.shared.dependencies() } label:{ Image(systemName:"shippingbox") }.help(S.models);Button { manager.clearCompleted() } label:{ Image(systemName:"trash") } }
            if manager.jobs.isEmpty { VStack(spacing:12) { Image(systemName:"checkmark.circle").font(.system(size:30,weight:.light));Text(tr("No tasks yet","Задач пока нет","Завдань поки немає")) }.frame(maxWidth:.infinity,maxHeight:.infinity) }
            else {
                List(manager.jobs.reversed()) { job in
                    VStack(alignment:.leading,spacing:8) {
                        HStack { Label(job.action.title,systemImage:job.action.symbol).font(.headline);Spacer();Text(job.state.title).font(.caption).foregroundStyle(job.state == .failed ? Color.red:Color.secondary) }
                        Text(job.sources.count>1 ? "\(job.sources.count) "+S.files : job.source.url.isFileURL ? job.source.url.lastPathComponent:job.source.url.host ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if job.state.running { ProgressView(value:job.progress);if job.speed>0 { Text(ByteCountFormatter.string(fromByteCount:Int64(job.speed),countStyle:.file)+" / s").font(.caption2).monospacedDigit() } }
                        if let issue=job.issue { Text(issue).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                        HStack {
                            if job.state.terminal || job.state == .paused { if job.state != .completed { Button(S.retry) { manager.retry(job.id) } } }
                            else { Button(S.cancel) { manager.cancel(job.id) };if !job.source.url.isFileURL { Button(tr("Pause","Пауза","Пауза")) { manager.cancel(job.id,pause:true) } };if job.state == .pending { Button(tr("Prioritize","Повысить приоритет","Підвищити пріоритет")) { manager.prioritize(job.id) } } }
                            if !job.outputs.isEmpty {
                                Menu(tr("Results","Результаты","Результати")) { ForEach(job.outputs,id:\.self) { file in Button(file.lastPathComponent) { if job.speech && file.pathExtension=="json" { SmartWindows.shared.transcript(file) } else { NSWorkspace.shared.open(file) } } } }
                                Button { NSWorkspace.shared.activateFileViewerSelecting(job.outputs) } label:{ Image(systemName:"folder") }
                                if job.speech,let txt=job.outputs.first(where:{$0.pathExtension=="txt"}) { Button { copy(txt) } label:{ Image(systemName:"doc.on.doc") }.help(S.copy) }
                            }
                        }.font(.caption).buttonStyle(.bordered)
                    }.padding(.vertical,8)
                }.listStyle(.plain)
            }
            if !manager.errorMessage.isEmpty { HStack { Text(manager.errorMessage).font(.caption).foregroundStyle(.red);Spacer();Button { manager.errorMessage="" } label:{ Image(systemName:"xmark") }.buttonStyle(.plain) } }
        }.padding(20).background(.ultraThinMaterial)
    }
    private func copy(_ file:URL) { guard StorageManager.size(file)<32*1024*1024,let text=try? String(contentsOf:file,encoding:.utf8) else { return };let board=NSPasteboard.general;board.clearContents();board.setString(text,forType:.string);ClipboardMonitor.shared.suppressCurrentWrite() }
}
struct SmartPreferencesView:View {
    @AppStorage("smartEnabled") private var enabled=true
    @AppStorage("smartFloating") private var floating=true
    @AppStorage("smartDuration") private var duration=6.0
    @AppStorage("smartMedia") private var media=true
    @AppStorage("smartAudio") private var audio=true
    @AppStorage("smartCompression") private var compression=true
    @AppStorage("smartTranscription") private var transcription=true
    @AppStorage("smartDrop") private var drop=true
    @AppStorage("smartHardware") private var hardware=true
    @AppStorage("smartCleanup") private var cleanup=true
    @AppStorage("smartParallel") private var parallel=2
    @AppStorage("smartExcluded") private var excluded=""
    @AppStorage("smartAudioFormat") private var audioFormat="m4a"
    @AppStorage("smartVideoFormat") private var videoFormat="mp4"
    @AppStorage("smartPreset") private var preset="balanced"
    @AppStorage("smartModel") private var model="small"
    @AppStorage("smartLanguage") private var language="auto"
    @LocalState private var folder=StorageManager.output.path
    var body:some View {
        Form {
            Section(S.smart) {
                Toggle(tr("Enable Smart Actions","Включить умные действия","Увімкнути розумні дії"),isOn:$enabled)
                Toggle(tr("Floating suggestions","Всплывающие предложения","Спливні пропозиції"),isOn:$floating)
                HStack { Text(tr("Duration","Длительность","Тривалість"));Slider(value:$duration,in:2...30,step:1);Text("\(Int(duration)) s") }
                Toggle(tr("Media downloads","Скачивание медиа","Завантаження медіа"),isOn:$media)
                Toggle(tr("Audio extraction","Извлечение аудио","Витягування аудіо"),isOn:$audio)
                Toggle(tr("Compression","Сжатие","Стиснення"),isOn:$compression)
                Toggle(tr("Local transcription","Локальная транскрипция","Локальна транскрипція"),isOn:$transcription)
                Toggle(tr("Drag & drop","Перетягивание файлов","Перетягування файлів"),isOn:$drop)
            }
            Section(tr("Processing & export","Обработка и экспорт","Обробка та експорт")) {
                Toggle(tr("Hardware acceleration","Аппаратное ускорение","Апаратне прискорення"),isOn:$hardware)
                Toggle(tr("Delete temporary files after success","Удалять временные файлы после завершения","Видаляти тимчасові файли після завершення"),isOn:$cleanup)
                Stepper(tr("Parallel downloads","Параллельные загрузки","Паралельні завантаження")+": \(parallel)",value:$parallel,in:1...2)
                Picker(tr("Video format","Формат видео","Формат відео"),selection:$videoFormat) { Text("MP4").tag("mp4");Text("MKV").tag("mkv") }
                Picker(tr("Audio format","Формат аудио","Формат аудіо"),selection:$audioFormat) { ForEach(["m4a","mp3","wav"],id:\.self) { Text($0.uppercased()).tag($0) } }
                Picker(tr("Compression preset","Пресет сжатия","Пресет стиснення"),selection:$preset) { ForEach(MediaPreset.allCases,id:\.rawValue) { Text($0.title).tag($0.rawValue) } }
                Button(tr("Choose output folder…","Выбрать папку результатов…","Вибрати папку результатів…")) { let chooser=NSOpenPanel();chooser.canChooseDirectories=true;chooser.canChooseFiles=false;if chooser.runModal() == .OK,let url=chooser.url { UserDefaults.standard.set(url.path,forKey:"smartOutput");folder=url.path } }
                Text(folder).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Section(S.models) {
                Picker(tr("Default model","Модель по умолчанию","Модель за замовчуванням"),selection:$model) { ForEach(WhisperModel.available) { Text($0.id).tag($0.id) } }
                Picker(S.language,selection:$language) { Text(S.automatic).tag("auto");Text("English").tag("en");Text("Українська").tag("uk");Text("Русский").tag("ru") }
                Button(S.models) { SmartWindows.shared.dependencies() }
            }
            Section(tr("Privacy exceptions","Исключения приватности","Винятки приватності")) {
                Text(tr("Excluded app bundle IDs, one per line.","Bundle ID исключённых приложений, по одному в строке.","Bundle ID виключених застосунків, по одному в рядку.")).font(.caption).foregroundStyle(.secondary)
                TextEditor(text:$excluded).font(.system(size:11,design:.monospaced)).frame(height:100)
            }
        }.formStyle(.grouped)
    }
}
struct DependenciesView:View {
    @ObservedObject private var tasks=SmartTaskManager.shared
    @LocalState private var installed:[String:String]=[:]
    @LocalState private var operation:Task<Void,Never>?
    @LocalState private var busy:String?
    @LocalState private var fraction=0.0
    @LocalState private var message=""
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(S.models).font(.title2.weight(.semibold))
            Text(tr("Install only the tools you need. File processing stays local.","Устанавливайте только нужные инструменты. Обработка файлов выполняется локально.","Установлюйте лише потрібні інструменти. Обробка файлів відбувається локально.")).font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing:12) {
                    ForEach(EngineDependency.allCases) { engine in
                        HStack {
                            VStack(alignment:.leading) { Text(engine.rawValue);Text(installed[engine.rawValue] ?? "—").font(.caption).foregroundStyle(.secondary).lineLimit(2) };Spacer()
                            Button(installed[engine.rawValue]==nil ? tr("Install","Установить","Установити"):tr("Update","Обновить","Оновити")) { run(engine.rawValue) { _ = try await DependencyManager.shared.install(engine) } }.disabled(busy != nil || tasks.activeCount>0)
                            Menu { Button(tr("Roll back","Откатить","Відкотити")) { run(engine.rawValue) { try await DependencyManager.shared.rollback(engine) } };Button(tr("Delete","Удалить","Видалити")) { run(engine.rawValue) { try await DependencyManager.shared.remove(engine) } } } label:{ Image(systemName:"ellipsis") }.fixedSize().disabled(busy != nil || tasks.activeCount>0)
                        }
                    }
                    Divider()
                    ForEach(WhisperModel.available) { model in
                        HStack {
                            VStack(alignment:.leading) { Text("Whisper "+model.id);Text(ByteCountFormatter.string(fromByteCount:model.bytes,countStyle:.file)).font(.caption).foregroundStyle(.secondary) };Spacer()
                            if installed[model.id] != nil { Button(tr("Delete","Удалить","Видалити")) { run(model.id) { try await ModelManager.shared.remove(model.id) } }.disabled(busy != nil || tasks.activeCount>0) }
                            else { Button(tr("Download","Скачать","Завантажити")) { run(model.id) { try await ModelManager.shared.download(model.id) { p in Task { @MainActor in fraction=p.fraction } } } }.disabled(busy != nil) }
                        }
                    }
                }.padding(.vertical,8)
            }
            if let busy { HStack { Text(busy).font(.caption);ProgressView();Button(S.cancel) { operation?.cancel() } };if fraction>0 { ProgressView(value:fraction) } }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.red) }
        }.padding(20).background(.ultraThinMaterial).task { await refresh() }
    }
    private func run(_ name:String,action:@escaping @MainActor () async throws -> Void) { busy=name;message="";fraction=0;operation=Task { do { try await action() } catch { message=error.localizedDescription };busy=nil;await refresh() } }
    private func refresh() async {
        var values:[String:String]=[:]
        for engine in EngineDependency.allCases { if let version=await DependencyManager.shared.version(engine) { values[engine.rawValue]=version } }
        for model in WhisperModel.available { if (try? await ModelManager.shared.url(model.id)) != nil { values[model.id]="installed" } };installed=values
    }
}
struct TranscriptEditor:View {
    @LocalState var transcript:Transcript
    let file:URL
    @LocalState private var saving=false
    @LocalState private var saved=false
    @LocalState private var player:AVPlayer?
    @LocalState private var error=""
    var body:some View {
        VStack(spacing:10) {
            HStack { Text(tr("Transcription","Транскрипция","Транскрипція")).font(.title2.weight(.semibold));Spacer();Button(saved ? tr("Saved","Сохранено","Збережено"):S.save) { save() }.disabled(saving).keyboardShortcut("s",modifiers:.command);Button(S.copy) { copy(transcript.text) };Menu(tr("Export","Экспорт","Експорт")) { ForEach(["txt","srt","vtt","md","json","docx","pdf"],id:\.self) { format in Button(format.uppercased()) { export(format) } } } }
            if let player { VideoPlayer(player:player).frame(height:80) }
            List($transcript.segments) { $segment in
                VStack(alignment:.leading) {
                    HStack { Button(Transcript.timestamp(segment.start,separator:".")) { player?.seek(to:CMTime(seconds:segment.start,preferredTimescale:1000));player?.play() }.buttonStyle(.plain).disabled(player==nil);Spacer();Button { copy(segment.text) } label:{ Image(systemName:"doc.on.doc") }.buttonStyle(.plain) }.font(.caption).foregroundStyle(.secondary)
                    TextEditor(text:$segment.text).font(.system(size:14)).frame(minHeight:55)
                }.padding(.vertical,5)
            }.listStyle(.plain)
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
        }.padding(20).background(.ultraThinMaterial).onChange(of:transcript.text) { _,_ in saved=false }.onAppear { if FileManager.default.fileExists(atPath:transcript.source.path) { player=AVPlayer(url:transcript.source) } }.onDisappear { player?.pause();player?.replaceCurrentItem(with:nil);player=nil }
    }
    private func save() {
        let snapshot=transcript;saving=true;saved=false;error=""
        Task {
            do { try await Task.detached { try TranscriptExporter.saveEdits(snapshot,to:file) }.value;saved=true }
            catch { self.error=error.localizedDescription }
            saving=false
        }
    }
    private func copy(_ text:String) { let board=NSPasteboard.general;board.clearContents();board.setString(text,forType:.string);ClipboardMonitor.shared.suppressCurrentWrite() }
    private func export(_ format:String) { let chooser=NSSavePanel();chooser.nameFieldStringValue="Transcript."+format;if chooser.runModal() == .OK,let file=chooser.url { let snapshot=transcript;Task { do { try await Task.detached { try TranscriptExporter.export(snapshot,format:format,to:file) }.value } catch { self.error=error.localizedDescription } } } }
}
