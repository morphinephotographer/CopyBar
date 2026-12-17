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
enum SuggestionLayout {
    static let compactHeight:CGFloat=246
    static let expandedHeight:CGFloat=480
    static func frame(in visible:CGRect,expanded:Bool) -> CGRect {
        let width=min(360,max(1,visible.width-24))
        let height=min(expanded ? expandedHeight:compactHeight,max(1,visible.height-24))
        return CGRect(x:visible.maxX-width-12,y:visible.maxY-height-12,width:width,height:height)
    }
}

@MainActor final class SmartWindows {
    static let shared=SmartWindows()
    private var windows:[String:NSWindow]=[:]
    private var panel:NSPanel?
    private var completionPanel:NSPanel?
    private var completionExpiry:Task<Void,Never>?
    private var completionGeneration=UUID()
    private var panelScreen:CGRect?
    private var expiry:Task<Void,Never>?
    private var hovered=false,interacting=false
    private var generation=UUID()
    func suggest(_ content:DetectedContent,force:Bool=false,action:SmartAction?=nil) {
        guard force || UserDefaults.standard.bool(forKey:"smartFloating"),!ActionResolver.actions(for:content).isEmpty else { return }
        // Copying another item still adds it to History; keep a panel the user is using.
        guard force || panel==nil || (!hovered && !interacting) else { return }
        dismiss()
        guard let frame=(NSScreen.screens.first(where:{$0.frame.contains(NSEvent.mouseLocation)}) ?? NSScreen.main)?.visibleFrame else { return }
        let stamp=generation
        panelScreen=frame
        let window=SuggestionPanel(contentRect:SuggestionLayout.frame(in:frame,expanded:false),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        window.backgroundColor = .clear;window.isOpaque=false;window.hasShadow=true;window.level = .floating;window.hidesOnDeactivate=false
        window.becomesKeyOnlyIfNeeded=true;window.isReleasedWhenClosed=false;window.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary]
        panel=window
        window.contentView=NSHostingView(rootView:SmartSuggestionView(content:content,initial:action,onMode:{ [weak self] value in
            guard let self,self.generation==stamp else { return };self.interacting=value;self.resize(expanded:value);self.armExpiry()
        },onHover:{ [weak self] value in
            guard let self,self.generation==stamp else { return };self.hovered=value;self.armExpiry()
        },onClose:{ [weak self] in guard let self,self.generation==stamp else { return };self.dismiss() }))
        window.orderFrontRegardless();armExpiry()
    }
    private func resize(expanded:Bool) {
        guard let panel,let frame=panelScreen else { return }
        panel.setFrame(SuggestionLayout.frame(in:frame,expanded:expanded),display:true)
    }
    private func armExpiry() {
        expiry?.cancel();guard !hovered,!interacting else { return }
        let stamp=generation,seconds=max(2,min(60,UserDefaults.standard.double(forKey:"smartDuration")))
        expiry=Task { try? await Task.sleep(for:.seconds(seconds));guard !Task.isCancelled,generation==stamp,!hovered,!interacting else { return };dismiss() }
    }
    func dismiss() {
        expiry?.cancel();expiry=nil;generation=UUID();hovered=false;interacting=false
        panel?.orderOut(nil);panel?.contentView=nil;panel=nil;panelScreen=nil
    }
    private func show<V:View>(_ key:String,title:String,size:CGSize,view:V,reuse:Bool=false) {
        if reuse,let existing=windows[key] { existing.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true);return }
        let window=windows[key] ?? NSWindow(contentRect:CGRect(origin:.zero,size:size),styleMask:[.titled,.closable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
        window.title=title;window.titlebarAppearsTransparent=true;window.isReleasedWhenClosed=false;window.contentView=NSHostingView(rootView:view);window.setContentSize(size);window.minSize=CGSize(width:340,height:300);window.center();windows[key]=window
        window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
    }
    func tasks() { show("tasks",title:"CopyBar · "+S.tasks,size:CGSize(width:580,height:520),view:SmartTasksView()) }
    func settings() { show("smart",title:"CopyBar · "+S.smart,size:CGSize(width:480,height:640),view:SmartPreferencesView()) }
    func dependencies() { show("dependencies",title:S.models,size:CGSize(width:560,height:600),view:DependenciesView(),reuse:true) }
    func transcript(_ file:URL) {
        guard let transcript=try? Transcript.load(file) else { NSWorkspace.shared.open(file);return }
        show("transcript:"+file.standardizedFileURL.path,title:tr("Transcription","Транскрипция","Транскрипція"),size:CGSize(width:740,height:640),view:TranscriptEditor(transcript:transcript,file:file),reuse:true)
    }
    private func dismissCompletion() {
        completionExpiry?.cancel();completionExpiry=nil;completionGeneration=UUID()
        completionPanel?.orderOut(nil);completionPanel?.contentView=nil;completionPanel=nil
    }
    private func expireCompletion(_ stamp:UUID) {
        completionExpiry?.cancel()
        completionExpiry=Task {
            try? await Task.sleep(for:.seconds(12))
            guard !Task.isCancelled,completionGeneration==stamp else { return }
            dismissCompletion()
        }
    }
    func transcriptionCompleted(_ job:JobRecord) {
        let files=job.transcriptFiles.filter { FileManager.default.fileExists(atPath:$0.path) }
        guard (UserDefaults.standard.object(forKey:"smartSpeechCompletion") as? Bool ?? true),!files.isEmpty,
              let screen=(NSScreen.screens.first(where:{$0.frame.contains(NSEvent.mouseLocation)}) ?? NSScreen.main)?.visibleFrame else { return }
        dismissCompletion();let stamp=completionGeneration
        let width=min(360,max(1,screen.width-24)),height=min(138,max(1,screen.height-24))
        let top=CGRect(x:screen.maxX-width-12,y:screen.maxY-height-12,width:width,height:height)
        var frame=top
        if let panel,panel.frame.intersects(top) {
            let below=panel.frame.minY-height-10
            frame.origin.y=below>=screen.minY+12 ? below:top.minY
            if frame.intersects(panel.frame) { frame.origin.x=max(screen.minX+12,panel.frame.minX-width-10) }
            // Do not cover a panel the user is actively configuring on a cramped display.
            if frame.intersects(panel.frame) { return }
        }
        let window=SuggestionPanel(contentRect:frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        window.backgroundColor = .clear;window.isOpaque=false;window.hasShadow=true;window.level = .floating;window.hidesOnDeactivate=false
        window.becomesKeyOnlyIfNeeded=true;window.isReleasedWhenClosed=false;window.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary]
        window.contentView=NSHostingView(rootView:SpeechCompletionView(files:files,onOpen:{ [weak self] file in self?.dismissCompletion();self?.transcript(file) },onTasks:{ [weak self] in self?.dismissCompletion();self?.tasks() },onClose:{ [weak self] in self?.dismissCompletion() },onHover:{ [weak self] hovering in
            guard let self,self.completionGeneration==stamp else { return }
            if hovering { self.completionExpiry?.cancel() } else { self.expireCompletion(stamp) }
        }))
        completionPanel=window;window.orderFrontRegardless();expireCompletion(stamp)
    }
    func importFiles() {
        let chooser=NSOpenPanel();chooser.canChooseFiles=true;chooser.canChooseDirectories=true;chooser.allowsMultipleSelection=true
        if chooser.runModal() == .OK { let content=ToolkitContent(chooser.urls);ClipboardMonitor.shared.ingest(content,suggest:false);suggest(content,force:true) }
    }
}
func ToolkitContent(_ urls:[URL],text:String="")->DetectedContent {
    ContentDetector.detect(text:text,urls:urls)
}

private struct SmartSuggestionView:View {
    let content:DetectedContent
    var initial:SmartAction?
    let onMode:(Bool)->Void
    let onHover:(Bool)->Void
    let onClose:()->Void
    @LocalState private var selection:SmartAction?
    @LocalState private var options=ActionOptions.current
    @LocalState private var metadata:MediaMetadata?
    @LocalState private var metadataTask:Task<Void,Never>?
    @LocalState private var loading=false
    @LocalState private var error=""
    @LocalState private var confirmation:String?
    @AppStorage("appTheme") private var theme="system"
    private var actions:[SmartAction] { ActionResolver.actions(for:content) }
    private var kind:ContentKind { content.processingKind }
    private var icon:String {
        switch kind {
        case .mediaURL,.website,.directURL:return "link"
        case .image:return "photo"
        case .video:return "film"
        case .audio:return "waveform"
        case .folder:return "folder"
        case .archive:return "archivebox"
        default:return "doc"
        }
    }
    private var sourceCaption:String {
        switch kind {
        case .mediaURL:return tr("Media link","Ссылка на медиа","Посилання на медіа")
        case .website:return tr("Web link","Веб-ссылка","Вебпосилання")
        case .directURL:return tr("File link","Ссылка на файл","Посилання на файл")
        case .image:return tr("Image","Изображение","Зображення")
        case .video:return tr("Video","Видео","Відео")
        case .audio:return tr("Audio","Аудио","Аудіо")
        case .folder:return tr("Folder","Папка","Папка")
        case .archive:return tr("Archive","Архив","Архів")
        case .pdf:return "PDF"
        default:return tr("File","Файл","Файл")
        }
    }
    private var sourceTitle:String {
        if content.references.count==1,let ref=content.references.first,content.primary == .directURL,!ref.url.lastPathComponent.isEmpty { return ref.url.lastPathComponent }
        return content.title
    }
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:8) {
                if selection != nil { Button { back() } label:{ Image(systemName:"chevron.left") }.buttonStyle(.plain).accessibilityLabel(tr("Back","Назад","Назад")) }
                Text("CopyBar").font(.system(size:15,weight:.semibold))
                Spacer()
                Button(action:onClose) { Image(systemName:"xmark").frame(width:24,height:24) }.buttonStyle(.plain).help(S.close).accessibilityLabel(S.close)
            }
            HStack(spacing:10) {
                Image(systemName:icon).font(.system(size:21,weight:.medium)).foregroundStyle(.secondary).frame(width:36,height:36)
                    .background(.primary.opacity(0.06),in:RoundedRectangle(cornerRadius:10))
                VStack(alignment:.leading,spacing:2) {
                    Text(metadata?.title ?? sourceTitle).font(.system(size:13,weight:.medium)).lineLimit(1).truncationMode(.middle)
                    Text(content.references.count>1 ? tr("Multiple items","Несколько объектов","Кілька об’єктів"):sourceCaption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength:0)
            }
            if let confirmation {
                Spacer(minLength:4)
                Label(confirmation,systemImage:"checkmark.circle.fill").font(.system(size:15,weight:.medium)).foregroundStyle(Color.accentColor)
                Spacer(minLength:4)
                Button(S.tasks) { SmartWindows.shared.tasks();onClose() }.buttonStyle(.borderedProminent)
            } else if let selection {
                ScrollView {
                    SmartOptionsView(kind:kind,action:selection,options:$options,metadata:metadata)
                    if [.mediaURL,.website].contains(content.primary),let ref=content.references.first {
                        Button { loadMetadata(ref.url) } label:{ Label(tr("Load available formats","Получить доступные форматы","Отримати доступні формати"),systemImage:"list.bullet") }.disabled(loading)
                        if loading { ProgressView().controlSize(.small) }
                        if let image=metadata?.thumbnail { AsyncImage(url:image) { photo in photo.resizable().scaledToFit() } placeholder:{ ProgressView() }.frame(maxHeight:100) }
                        if let duration=metadata?.duration,duration.isFinite,duration>=0 { Text(Duration.seconds(duration).formatted(.time(pattern:.hourMinuteSecond))).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red).lineLimit(3) }
                HStack {
                    Button { SmartWindows.shared.dependencies() } label:{ Image(systemName:"shippingbox") }.help(S.models)
                    Spacer()
                    Button(S.start) { submit(selection,options:options) }.buttonStyle(.borderedProminent)
                }
            } else {
                VStack(spacing:4) {
                    ForEach(Array(actions.prefix(3))) { action in
                        HStack(spacing:4) {
                            Button { submit(action,options:ActionOptions.suggested(for:action,content:content)) } label:{
                                HStack(spacing:7) {
                                    Image(systemName:action.symbol).frame(width:18)
                                    Text(action.title).lineLimit(1)
                                    Spacer(minLength:3)
                                    if let detail=summary(action) { Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                                }.font(.system(size:12,weight:.medium)).padding(.horizontal,8).frame(height:30).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(action.title)
                            if action.hasOptions {
                                Button { choose(action) } label:{ Image(systemName:"slider.horizontal.3").font(.system(size:12)).frame(width:28,height:30) }.buttonStyle(.plain)
                                    .help(S.settings+" · "+action.title).accessibilityLabel(S.settings+" · "+action.title)
                            }
                        }.background(.primary.opacity(0.06),in:RoundedRectangle(cornerRadius:8))
                    }
                }
                if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red).lineLimit(1) }
                Spacer(minLength:0)
                HStack {
                    Button { SmartWindows.shared.tasks();onClose() } label:{ Label(S.tasks,systemImage:"tray") }.buttonStyle(.plain)
                    Spacer()
                    if actions.count>3 {
                        Menu(tr("More","Ещё","Ще")) {
                            ForEach(Array(actions.dropFirst(3))) { action in Button(action.title) { if action.hasOptions { choose(action) } else { submit(action,options:ActionOptions.suggested(for:action,content:content)) } } }
                        }.menuStyle(.borderlessButton).fixedSize()
                    }
                }.font(.system(size:11)).foregroundStyle(.secondary)
            }
        }.padding(14).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).modifier(GlassPanel(radius:22)).clipShape(RoundedRectangle(cornerRadius:22))
            .onHover(perform:onHover).onAppear { if let initial,actions.contains(initial) { if initial.hasOptions { choose(initial) } else { submit(initial,options:ActionOptions.suggested(for:initial,content:content)) } } }
            .onDisappear { metadataTask?.cancel() }
            .preferredColorScheme(theme=="dark" ? .dark:theme=="light" ? .light:nil)
    }
    private func summary(_ action:SmartAction)->String? {
        let value=ActionOptions.suggested(for:action,content:content)
        switch action {
        case .video,.smallVideo:return value.format.uppercased()+" · "+String(value.maxHeight)+"p"
        case .audio,.extractAudio:return value.format.uppercased()+" · "+String(value.bitrate)+" kbps"
        case .transcribe,.lecture,.podcast:
            if let model=WhisperModel.available.first(where:{$0.id==value.model}),StorageManager.size(ModelManager.directory.appendingPathComponent(model.filename))<model.bytes*9/10 { return model.id+" · "+ByteCountFormatter.string(fromByteCount:model.bytes,countStyle:.file) }
            return value.model
        case .convert,.createArchive:return value.format.uppercased()
        case .resize:return String(value.width)+" px"
        case .compress:return kind == .image ? (value.format.isEmpty ? String(value.quality)+"%":value.format.uppercased()):value.preset.title
        case .instagram:return String(value.width)+" px"
        default:return nil
        }
    }
    private func cancelMetadata() { metadataTask?.cancel();metadataTask=nil;loading=false;metadata=nil }
    private func back() { cancelMetadata();selection=nil;error="";onMode(false) }
    private func loadMetadata(_ url:URL) {
        cancelMetadata();error="";loading=true
        metadataTask=Task {
            do { let result=try await MediaDownloadEngine.metadata(url);try Task.checkCancellation();metadata=result }
            catch { if !Task.isCancelled { self.error=error.localizedDescription } }
            if !Task.isCancelled { loading=false }
        }
    }
    private func choose(_ action:SmartAction) {
        guard actions.contains(action) else { error=S.invalid;return }
        cancelMetadata();error="";options=ActionOptions.suggested(for:action,content:content);selection=action;onMode(true)
    }
    private func submit(_ action:SmartAction,options:ActionOptions) {
        guard actions.contains(action) else { error=S.invalid;return }
        if action == .open { for ref in content.references { NSWorkspace.shared.open(ref.resolve()) };onClose();return }
        if action == .copyLink { let board=NSPasteboard.general;board.clearContents();board.setString(content.references.map{$0.url.absoluteString}.joined(separator:"\n"),forType:.string);ClipboardMonitor.shared.suppressCurrentWrite();onClose();return }
        let manager=SmartTaskManager.shared
        let result=manager.enqueue(content,action:action,options:options)
        switch result {
        case .rejected:
            error=manager.errorMessage.isEmpty ? S.invalid:manager.errorMessage
            if selection==nil { self.options=options;selection=action;onMode(true) }
        case .queued,.alreadyQueued:
            if action == .convert { UserDefaults.standard.set(options.format,forKey:"smartLastFormat."+kind.rawValue) }
            confirmation = result == .queued ? tr("Added to tasks","Добавлено в задачи","Додано до завдань"):tr("Already in tasks","Уже в задачах","Вже у завданнях")
            cancelMetadata();selection=nil;error="";onMode(false)
        }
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
                Picker(tr("Model","Модель","Модель"),selection:$options.model) { ForEach(WhisperModel.available) { Text($0.id+" · "+ByteCountFormatter.string(fromByteCount:$0.bytes,countStyle:.file)).tag($0.id) } }
                Picker(S.language,selection:$options.language) { Text(S.automatic).tag("auto");Text("English").tag("en");Text("Українська").tag("uk");Text("Русский").tag("ru") }
                Text(tr("Only the selected model downloads. For Ukrainian or Russian, choose the language explicitly: Auto can misidentify short recordings.","Скачивается только выбранная модель. Для украинской и русской речи лучше указать язык явно: автоопределение иногда ошибается на коротких записях.","Завантажується лише обрана модель. Для української та російської мови краще вказати мову явно: автовизначення іноді помиляється на коротких записах.")).font(.caption).foregroundStyle(.secondary)
                #if arch(arm64)
                if options.model != "large-v3-turbo-q5_0" || !options.hardware {
                    Button(tr("Recommended on Apple silicon: Turbo + Metal","Рекомендуем для Apple silicon: Turbo + Metal","Рекомендуємо для Apple silicon: Turbo + Metal")) { options.model="large-v3-turbo-q5_0";options.hardware=true }.font(.caption)
                }
                #endif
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
            if (kind == .video && [.compress,.convert].contains(action)) || action == .video || action == .smallVideo {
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
                                if let transcript=job.transcriptFiles.first {
                                    Button { SmartWindows.shared.transcript(transcript) } label:{ Label(tr("Open text","Открыть текст","Відкрити текст"),systemImage:"text.bubble") }
                                    Button { if let value=try? Transcript.load(transcript) { copyTextToClipboard(value.text) } } label:{ Image(systemName:"doc.on.doc") }.help(S.copy)
                                }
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
    @AppStorage("smartSpeechCompletion") private var speechCompletion=true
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
                Toggle(tr("Transcription completion popup","Уведомление о готовом тексте","Сповіщення про готовий текст"),isOn:$speechCompletion).disabled(!transcription)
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
                Picker(tr("Default model","Модель по умолчанию","Модель за замовчуванням"),selection:$model) { ForEach(WhisperModel.available) { Text($0.id+" · "+ByteCountFormatter.string(fromByteCount:$0.bytes,countStyle:.file)).tag($0.id) } }
                Picker(S.language,selection:$language) { Text(S.automatic).tag("auto");Text("English").tag("en");Text("Українська").tag("uk");Text("Русский").tag("ru") }
                Text(tr("For Ukrainian and Russian, selecting the language explicitly can improve recognition.","Для украинского и русского языка лучше выбрать язык записи явно.","Для української та російської мови краще обрати мову запису явно.")).font(.caption).foregroundStyle(.secondary)
                #if arch(arm64)
                if model != "large-v3-turbo-q5_0" {
                    Button(tr("Use recommended Turbo model","Выбрать рекомендованную модель Turbo","Обрати рекомендовану модель Turbo")) { model="large-v3-turbo-q5_0" }
                }
                #endif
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
            HStack { Text(S.models).font(.title2.weight(.semibold));Spacer();Button { Task { await refresh() } } label:{ Image(systemName:"arrow.clockwise") }.help(tr("Refresh","Обновить список","Оновити список")).disabled(busy != nil) }
            Text(tr("Install only the tools you need. File processing stays local.","Устанавливайте только нужные инструменты. Обработка файлов выполняется локально.","Установлюйте лише потрібні інструменти. Обробка файлів відбувається локально.")).font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing:12) {
                    ForEach(EngineDependency.allCases) { engine in
                        HStack {
                            VStack(alignment:.leading) { Text(engine.rawValue);Text(installed[engine.rawValue] ?? "—").font(.caption).foregroundStyle(.secondary).lineLimit(2) };Spacer()
                            if engine == .whisper {
                                Text(tr("Built in","Встроен","Вбудований")).font(.caption).foregroundStyle(.secondary)
                            } else {
                            Button(installed[engine.rawValue]==nil ? tr("Install","Установить","Установити"):tr("Update","Обновить","Оновити")) { run(engine.rawValue) { _ = try await DependencyManager.shared.install(engine) } }.disabled(busy != nil || tasks.activeCount>0)
                            Menu { Button(tr("Roll back","Откатить","Відкотити")) { run(engine.rawValue) { try await DependencyManager.shared.rollback(engine) } };Button(tr("Delete","Удалить","Видалити")) { run(engine.rawValue) { try await DependencyManager.shared.remove(engine) } } } label:{ Image(systemName:"ellipsis") }.fixedSize().disabled(busy != nil || tasks.activeCount>0)
                            }
                        }
                    }
                    Divider()
                    ForEach(WhisperModel.available) { model in
                        HStack {
                            VStack(alignment:.leading) { Text("Whisper "+model.id);Text(ByteCountFormatter.string(fromByteCount:model.bytes,countStyle:.file)).font(.caption).foregroundStyle(.secondary) };Spacer()
                            if installed[model.id] != nil { Text(tr("Installed","Установлена","Встановлена")).font(.caption).foregroundStyle(.secondary);Button(tr("Delete","Удалить","Видалити")) { run(model.id) { try await ModelManager.shared.remove(model.id) } }.disabled(busy != nil || tasks.activeCount>0) }
                            else { Button(tr("Download","Скачать","Завантажити")) { run(model.id) { try await ModelManager.shared.download(model.id) { p in Task { @MainActor in fraction=p.fraction } } } }.disabled(busy != nil) }
                        }
                    }
                }.padding(.vertical,8)
            }
            if let busy { HStack { Text(busy).font(.caption);ProgressView();Button(S.cancel) { operation?.cancel() } };if fraction>0 { ProgressView(value:fraction) } }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.red) }
        }.padding(20).background(.ultraThinMaterial).task { await refresh() }
    }
    private func run(_ name:String,action:@escaping @MainActor () async throws -> Void) { busy=name;message="";fraction=0;operation=Task { do { try await action() } catch is CancellationError { message="" } catch { message=error.localizedDescription };busy=nil;await refresh() } }
    private func refresh() async {
        var values:[String:String]=[:]
        for engine in EngineDependency.allCases { if let version=await DependencyManager.shared.version(engine) { values[engine.rawValue]=version } }
        for model in WhisperModel.available { if (try? await ModelManager.shared.url(model.id)) != nil { values[model.id]="installed" } };installed=values
    }
}
@MainActor private func copyTextToClipboard(_ text:String) {
    let board=NSPasteboard.general;board.clearContents();board.setString(text,forType:.string);ClipboardMonitor.shared.suppressCurrentWrite()
}

private struct SpeechCompletionView:View {
    let files:[URL]
    let onOpen:(URL)->Void
    let onTasks:()->Void
    let onClose:()->Void
    let onHover:(Bool)->Void
    @AppStorage("appTheme") private var theme="system"
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Image(systemName:"checkmark.circle.fill").foregroundStyle(Color.accentColor)
                Text(tr("Transcription complete","Транскрипция завершена","Транскрипцію завершено")).font(.system(size:14,weight:.semibold)).lineLimit(1)
                Spacer()
                Button(action:onClose) { Image(systemName:"xmark") }.buttonStyle(.plain).accessibilityLabel(S.close)
            }
            Text(files.count==1 ? tr("Your text is ready","Текст готов","Текст готовий"):String(files.count)+" "+tr("transcripts ready","готовых транскрипций","готових транскрипцій")).font(.caption).foregroundStyle(.secondary)
            HStack {
                if let file=files.first {
                    Button(tr("Open text","Открыть текст","Відкрити текст")) { onOpen(file) }.buttonStyle(.borderedProminent)
                    if files.count==1 { Button { if let value=try? Transcript.load(file) { copyTextToClipboard(value.text) };onClose() } label:{ Image(systemName:"doc.on.doc") }.help(S.copy) }
                }
                Spacer()
                Button(S.tasks,action:onTasks).buttonStyle(.plain)
            }
        }.padding(15).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.center).modifier(GlassPanel(radius:22)).clipShape(RoundedRectangle(cornerRadius:22)).onHover(perform:onHover)
        .preferredColorScheme(theme=="dark" ? .dark:theme=="light" ? .light:nil)
    }
}

struct TranscriptEditor:View {
    @LocalState var transcript:Transcript
    let file:URL
    @LocalState private var saving=false
    @LocalState private var savedText:String?
    @LocalState private var player:AVPlayer?
    @LocalState private var error=""
    @LocalState private var query=""
    @LocalState private var plain=false
    private var dirty:Bool { savedText != transcript.text }
    var body:some View {
        VStack(spacing:12) {
            HStack {
                VStack(alignment:.leading,spacing:2) {
                    Text(tr("Transcription","Транскрипция","Транскрипція")).font(.title2.weight(.semibold))
                    Text(transcript.source.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                };Spacer()
                Button(dirty ? S.save:tr("Saved","Сохранено","Збережено")) { save() }.disabled(saving || !dirty).keyboardShortcut("s",modifiers:.command)
                Button(S.copy) { copyTextToClipboard(transcript.text) }
                Menu(tr("Export","Экспорт","Експорт")) { ForEach(["txt","srt","vtt","md","json","docx","pdf"],id:\.self) { format in Button(format.uppercased()) { export(format) } } }
            }
            if let player { VideoPlayer(player:player).frame(height:84) }
            HStack(spacing:12) {
                Text(Locale.current.localizedString(forLanguageCode:transcript.language) ?? transcript.language.uppercased()).font(.caption.weight(.semibold)).help(tr("Language reported by Whisper","Язык, определённый Whisper","Мова, визначена Whisper"))
                Text(Transcript.timestamp(transcript.duration,separator:".")).monospacedDigit()
                Text(String(transcript.wordCount)+" "+tr("words","слов","слів"))
                Spacer()
                Picker("",selection:$plain) { Text(tr("Segments","Фрагменты","Фрагменти")).tag(false);Text(tr("Full text","Весь текст","Весь текст")).tag(true) }.pickerStyle(.segmented).frame(maxWidth:220)
            }.font(.caption).foregroundStyle(.secondary)
            if plain {
                ScrollView { Text(transcript.text).font(.system(size:14)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(8) }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                HStack { Image(systemName:"magnifyingglass");TextField(tr("Find in transcript","Поиск в тексте","Пошук у тексті"),text:$query).textFieldStyle(.plain);if !query.isEmpty { Button { query="" } label:{ Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain).help(tr("Clear search","Очистить поиск","Очистити пошук")) } }.padding(8).background(.primary.opacity(0.05),in:RoundedRectangle(cornerRadius:8))
                let matches=transcript.matchingIndices(query)
                if matches.isEmpty { Text(tr("No matches","Ничего не найдено","Нічого не знайдено")).font(.callout).foregroundStyle(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity) }
                else {
                    List(matches,id:\.self) { index in
                        VStack(alignment:.leading,spacing:5) {
                            HStack {
                                Button(Transcript.timestamp(transcript.segments[index].start,separator:".")) { player?.seek(to:CMTime(seconds:transcript.segments[index].start,preferredTimescale:1000));player?.play() }.buttonStyle(.plain).disabled(player==nil)
                                Spacer()
                                Button { copyTextToClipboard(transcript.segments[index].text) } label:{ Image(systemName:"doc.on.doc") }.buttonStyle(.plain)
                            }.font(.caption).foregroundStyle(.secondary)
                            TextEditor(text:$transcript.segments[index].text).font(.system(size:14)).frame(minHeight:55)
                        }.padding(.vertical,5)
                    }.listStyle(.plain)
                }
            }
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                if dirty { Text(tr("Unsaved changes","Несохранённые изменения","Незбережені зміни")).foregroundStyle(.secondary) }
                else { Text(tr("Export uses the current text and timestamps.","Экспорт использует текущий текст и таймкоды.","Експорт використовує поточний текст і таймкоди.")).foregroundStyle(.secondary) }
                Spacer()
            }.font(.caption)
        }.padding(20).background(.ultraThinMaterial).onAppear {
            if savedText==nil { savedText=transcript.text }
            if FileManager.default.fileExists(atPath:transcript.source.path) { player=AVPlayer(url:transcript.source) }
        }.onDisappear { player?.pause();player?.replaceCurrentItem(with:nil);player=nil }
    }
    private func save() {
        let snapshot=transcript;saving=true;error=""
        Task {
            do { try await Task.detached { try TranscriptExporter.saveEdits(snapshot,to:file) }.value;savedText=snapshot.text }
            catch { self.error=error.localizedDescription }
            saving=false
        }
    }
    private func export(_ format:String) {
        let chooser=NSSavePanel();chooser.nameFieldStringValue=file.deletingPathExtension().lastPathComponent+"."+format
        if chooser.runModal() == .OK,let destination=chooser.url {
            let snapshot=transcript;error=""
            Task { do { try await Task.detached { try TranscriptExporter.export(snapshot,format:format,to:destination) }.value } catch { self.error=error.localizedDescription } }
        }
    }
}
