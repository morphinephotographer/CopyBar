import AppKit
import AVFoundation
import AudioToolbox
import PDFKit
import ImageIO
import UniformTypeIdentifiers
import MorphineImageCore

enum ImageEngine {
    static func process(_ source:URL,action:SmartAction,options:ActionOptions,into directory:URL,progress:@escaping @Sendable(Double)->Void) async throws -> URL {
        _ = try options.validated();_ = try StorageManager.directory(directory)
        if action == .instagram {
            var settings=ProcessingSettings();settings.width=[1080,1440,3072].contains(options.width) ? options.width:1440;settings.quality=options.quality
            let request=try JobRequest(source:source,destination:directory,settings:settings),token=CancellationToken()
            return try await withTaskCancellationHandler { try await Task.detached { try PostEngine.export(request,token:token) { _,fraction in progress(fraction) }.output }.value } onCancel:{ token.cancel() }
        }
        return try autoreleasepool {
            guard let input=CGImageSourceCreateWithURL(source as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),CGImageSourceGetCount(input)==1,
                  let properties=CGImageSourceCopyPropertiesAtIndex(input,0,nil) as? [String:Any],let w=properties[kCGImagePropertyPixelWidth as String] as? Int,
                  let h=properties[kCGImagePropertyPixelHeight as String] as? Int,w>0,h>0,w<=102_000_000/h,
                  CGImageSourceCopyAuxiliaryDataInfoAtIndex(input,0,kCGImageAuxiliaryDataTypeHDRGainMap)==nil else { throw ToolkitError.unavailable }
            let orientation=properties[kCGImagePropertyOrientation as String] as? Int ?? 1,orientedWidth=(5...8).contains(orientation) ? h:w
            let wanted=options.width>0 && [.resize,.convert].contains(action) ? min(options.width,orientedWidth):orientedWidth
            let edge=max(1,Int(Double(max(w,h))*Double(wanted)/Double(orientedWidth)))
            guard let decoded=CGImageSourceCreateThumbnailAtIndex(input,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:edge] as CFDictionary),decoded.colorSpace.map({CGColorSpaceUsesITUR_2100TF($0)}) != true else { throw ToolkitError.unavailable }
            let format=options.format.isEmpty ? source.pathExtension.lowercased():options.format
            let type:UTType
            switch format { case "jpg","jpeg":type = .jpeg;case "png":type = .png;case "heic":type = .heic;case "tif","tiff":type = .tiff;default:throw ToolkitError.unavailable }
            var image=decoded
            let alpha = ![CGImageAlphaInfo.none,.noneSkipFirst,.noneSkipLast].contains(image.alphaInfo)
            if options.convertSRGB || type == .jpeg && alpha {
                let space=options.convertSRGB ? CGColorSpace(name:CGColorSpace.sRGB)!:(image.colorSpace?.model == .rgb ? image.colorSpace!:CGColorSpace(name:CGColorSpace.sRGB)!)
                guard let context=CGContext(data:nil,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:0,space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ToolkitError.unavailable }
                if type == .jpeg { context.setFillColor(CGColor(gray:1,alpha:1));context.fill(CGRect(x:0,y:0,width:image.width,height:image.height)) }
                context.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height));guard let converted=context.makeImage() else { throw ToolkitError.unavailable };image=converted
            }
            try Task.checkCancellation();progress(0.7)
            let output=directory.appendingPathComponent(source.deletingPathExtension().lastPathComponent+"."+format)
            guard let destination=CGImageDestinationCreateWithURL(output as CFURL,type.identifier as CFString,1,nil) else { throw ToolkitError.unavailable }
            var metadata:[String:Any]=options.preserveMetadata ? properties:[:]
            metadata[kCGImagePropertyOrientation as String]=1;metadata[kCGImagePropertyPixelWidth as String]=image.width;metadata[kCGImagePropertyPixelHeight as String]=image.height
            if var tiff=metadata[kCGImagePropertyTIFFDictionary as String] as? [String:Any] { tiff[kCGImagePropertyTIFFOrientation as String]=1;metadata[kCGImagePropertyTIFFDictionary as String]=tiff }
            if var exif=metadata[kCGImagePropertyExifDictionary as String] as? [String:Any] { exif[kCGImagePropertyExifPixelXDimension as String]=image.width;exif[kCGImagePropertyExifPixelYDimension as String]=image.height;metadata[kCGImagePropertyExifDictionary as String]=exif }
            metadata[kCGImageDestinationLossyCompressionQuality as String]=Double(options.quality)/100
            CGImageDestinationAddImage(destination,image,metadata as CFDictionary)
            guard CGImageDestinationFinalize(destination),let verify=CGImageSourceCreateWithURL(output as CFURL,nil),CGImageSourceCreateImageAtIndex(verify,0,nil) != nil else { throw ToolkitError.verification }
            progress(1)
            return action == .compress && options.preserveMetadata && !options.convertSRGB && StorageManager.size(output)>=StorageManager.size(source) ? source:output
        }
    }
}
enum NativeMediaEngine {
    static func isHDR(_ source:URL) async -> Bool {
        guard let track=try? await AVURLAsset(url:source).loadTracks(withMediaType:.video).first,let descriptions=try? await track.load(.formatDescriptions) else { return false }
        return descriptions.contains { description in
            let properties=CMFormatDescriptionGetExtensions(description) as? [String:Any],transfer=properties?[kCMFormatDescriptionExtension_TransferFunction as String] as? String
            return transfer==(kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String) || transfer==(kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
        }
    }
    static func export(_ source:URL,action:SmartAction,options:ActionOptions,into directory:URL,progress:@escaping @Sendable(Double)->Void) async throws -> URL {
        _ = try options.validated()
        let audio=ContentDetector.kind(source) == .audio || action == .extractAudio
        let format=options.format.isEmpty ? (audio ? "m4a":"mp4"):options.format
        if audio && ["m4a","wav","aiff"].contains(format) { return try await audioExport(source,format:format,options:options,into:directory,progress:progress) }
        if audio || [.target,.custom].contains(options.preset) || options.fps>0 || !["mp4","mov","m4v"].contains(format) || !["h264","hevc"].contains(options.codec) { return try await FFmpegEngine.convert(source,action:action,options:options,into:directory,progress:progress) }
        if options.preset != .original && action != .convert,await isHDR(source) { throw ToolkitError.unavailable }
        let asset=AVURLAsset(url:source),preset:String
        if options.preset == .original || action == .convert { preset=AVAssetExportPresetPassthrough }
        else if options.codec=="hevc" { preset=AVAssetExportPresetHEVCHighestQuality }
        else { preset=[.small,.telegram].contains(options.preset) ? AVAssetExportPreset640x480:options.preset == .high ? AVAssetExportPresetHighestQuality:AVAssetExportPreset1920x1080 }
        guard let session=AVAssetExportSession(asset:asset,presetName:preset) else { return try await FFmpegEngine.convert(source,action:action,options:options,into:directory,progress:progress) }
        let type:AVFileType=format=="mov" ? .mov:format=="m4v" ? .m4v:.mp4
        guard session.supportedFileTypes.contains(type) else { return try await FFmpegEngine.convert(source,action:action,options:options,into:directory,progress:progress) }
        let output=directory.appendingPathComponent(source.deletingPathExtension().lastPathComponent+"."+format)
        session.outputURL=output;session.outputFileType=type;session.shouldOptimizeForNetworkUse=true;session.metadata=options.preserveMetadata ? try await asset.load(.metadata):[]
        let reporter=Task { while !Task.isCancelled { progress(Double(session.progress));try? await Task.sleep(for:.milliseconds(250)) } };defer { reporter.cancel() }
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation:CheckedContinuation<Void,Error>) in
                session.exportAsynchronously { if session.status == .completed { continuation.resume() } else if session.status == .cancelled { continuation.resume(throwing:CancellationError()) } else { continuation.resume(throwing:ToolkitError.processFailed) } }
            }
            try Task.checkCancellation()
        } onCancel:{ session.cancelExport() }
        guard StorageManager.size(output)>0 else { throw ToolkitError.verification };return output
    }
    static func audioExport(_ source:URL,format:String,options:ActionOptions,into directory:URL,progress:@escaping @Sendable(Double)->Void={_ in}) async throws -> URL {
        let asset=AVURLAsset(url:source)
        guard let track=try await asset.loadTracks(withMediaType:.audio).first else { throw ToolkitError.unavailable }
        let duration=try await asset.load(.duration).seconds
        let pcm:[String:Any]=[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:options.sampleRate,AVNumberOfChannelsKey:options.channels,AVLinearPCMBitDepthKey:16,AVLinearPCMIsFloatKey:false,AVLinearPCMIsBigEndianKey:format=="aiff",AVLinearPCMIsNonInterleaved:false]
        let reader=try AVAssetReader(asset:asset),readerOutput=AVAssetReaderTrackOutput(track:track,outputSettings:pcm)
        guard reader.canAdd(readerOutput) else { throw ToolkitError.unavailable };reader.add(readerOutput)
        let output=directory.appendingPathComponent(source.deletingPathExtension().lastPathComponent+"."+format)
        let writer=try AVAssetWriter(outputURL:output,fileType:format=="wav" ? .wav:format=="aiff" ? .aiff:.m4a)
        let settings:[String:Any]=format=="m4a" ? [AVFormatIDKey:kAudioFormatMPEG4AAC,AVSampleRateKey:options.sampleRate,AVNumberOfChannelsKey:min(2,options.channels),AVEncoderBitRateKey:options.bitrate*1000]:pcm
        let input=AVAssetWriterInput(mediaType:.audio,outputSettings:settings)
        guard writer.canAdd(input) else { throw ToolkitError.unavailable };writer.add(input)
        if options.preserveMetadata { writer.metadata=try await asset.load(.metadata) }
        guard writer.startWriting(),reader.startReading() else { throw ToolkitError.processFailed };writer.startSession(atSourceTime:.zero)
        do {
            while let sample=readerOutput.copyNextSampleBuffer() {
                try Task.checkCancellation()
                while !input.isReadyForMoreMediaData { guard writer.status == .writing else { throw ToolkitError.processFailed };try await Task.sleep(for:.milliseconds(5)) }
                guard input.append(sample) else { throw ToolkitError.processFailed }
                if duration.isFinite,duration>0 { progress(min(0.99,CMSampleBufferGetPresentationTimeStamp(sample).seconds/duration)) }
            }
            guard reader.status == .completed else { throw ToolkitError.processFailed }
            input.markAsFinished();await writer.finishWriting();guard writer.status == .completed else { throw ToolkitError.processFailed };return output
        } catch { reader.cancelReading();writer.cancelWriting();throw error }
    }
    static func frames(_ source:URL,interval:Double,into directory:URL) async throws -> URL {
        let asset=AVURLAsset(url:source),duration=try await AVURLAsset(url:source).load(.duration).seconds
        guard duration.isFinite,duration>0,interval>=1,duration/interval<=2000 else { throw ToolkitError.invalid }
        let output=try StorageManager.directory(directory.appendingPathComponent("Frames")),generator=AVAssetImageGenerator(asset:asset)
        generator.appliesPreferredTrackTransform=true;generator.maximumSize=CGSize(width:3072,height:3072)
        for index in 0..<Int(ceil(duration/interval)) {
            try Task.checkCancellation();let (image,_)=try await generator.image(at:CMTime(seconds:Double(index)*interval,preferredTimescale:600))
            let file=output.appendingPathComponent(String(format:"Frame-%05d.jpg",index))
            guard let destination=CGImageDestinationCreateWithURL(file as CFURL,UTType.jpeg.identifier as CFString,1,nil) else { throw ToolkitError.processFailed }
            CGImageDestinationAddImage(destination,image,[kCGImageDestinationLossyCompressionQuality:0.9] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw ToolkitError.processFailed }
        };return output
    }
}
enum FFmpegEngine {
    static func convert(_ source:URL,action:SmartAction,options:ActionOptions,into directory:URL,progress:@escaping @Sendable(Double)->Void) async throws -> URL {
        _ = try options.validated();let engine=try await DependencyManager.shared.executable(.ffmpeg)
        let audio=ContentDetector.kind(source) == .audio || action == .extractAudio,format=options.format.isEmpty ? (audio ? "m4a":"mp4"):options.format
        guard ["mp4","mov","mkv","webm","avi","m4v","mp3","aac","m4a","wav","aiff","flac","ogg","opus"].contains(format) else { throw ToolkitError.invalid }
        if !audio,options.preset != .original,await NativeMediaEngine.isHDR(source) { throw ToolkitError.unavailable }
        let output=directory.appendingPathComponent(source.deletingPathExtension().lastPathComponent+"."+format)
        var duration=(try? await AVURLAsset(url:source).load(.duration).seconds) ?? 0
        if !duration.isFinite || duration<=0 {
            let probe=try await DependencyManager.shared.executable(.ffprobe),result=try await ProcessRunner.run(probe,["-v","error","-show_entries","format=duration","-of","default=noprint_wrappers=1:nokey=1","-i",source.path])
            duration=Double(String(decoding:result.data,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)) ?? 0
        }
        let total=duration
        for attempt in 0..<(options.preset == .target ? 3:1) {
            try? FileManager.default.removeItem(at:output)
            var args=["-nostdin","-hide_banner","-loglevel","error","-n","-protocol_whitelist","file,pipe","-i",source.path,"-map_metadata",options.preserveMetadata ? "0":"-1"]
            if options.preset == .original && action == .convert { args += ["-map","0","-c","copy"] }
            else if audio {
                let codecs=["mp3":"libmp3lame","aac":"aac","m4a":"aac","wav":"pcm_s16le","aiff":"pcm_s16be","flac":"flac","ogg":"libvorbis","opus":"libopus"]
                guard let codec=codecs[format] else { throw ToolkitError.invalid };args += ["-vn","-c:a",codec,"-b:a","\(options.bitrate)k","-ar","\(options.sampleRate)","-ac","\(options.channels)"]
            } else {
                let codecs=["h264":options.hardware ? "h264_videotoolbox":"libx264","hevc":options.hardware ? "hevc_videotoolbox":"libx265","prores":"prores_ks","av1":"libsvtav1","vp9":"libvpx-vp9"]
                guard let codec=codecs[options.codec] else { throw ToolkitError.invalid };args += ["-map","0:v:0","-map","0:a?","-c:v",codec,"-c:a",format=="webm" ? "libopus":"aac","-b:a","\(options.bitrate)k"]
                if options.maxHeight>0 { args += ["-vf","scale=w=-2:h='min(ih,\(options.maxHeight))'"] };if options.fps>0 { args += ["-r","\(options.fps)"] }
                if options.preset == .target {
                    guard total>0 else { throw ToolkitError.invalid }
                    let budget=Double(options.targetMB)*1_000_000*8*0.94*pow(0.85,Double(attempt))/total-Double(options.bitrate*1000)
                    guard budget>=80000 else { throw ToolkitError.targetFailed };args += ["-b:v","\(Int(budget))","-maxrate","\(Int(budget))","-bufsize","\(Int(budget*2))"]
                } else { args += ["-b:v",options.preset == .small ? "1500k":options.preset == .high ? "12000k":"5000k"] }
                if ["mp4","mov"].contains(format) { args += ["-movflags","+faststart"] }
            }
            args += ["-progress","pipe:1",output.path]
            _ = try await ProcessRunner.run(engine,args) { line in if line.hasPrefix("out_time_us="),let us=Double(line.dropFirst(12)),total>0 { progress(min(0.99,us/1_000_000/total)) } }
            guard StorageManager.size(output)>0 else { throw ToolkitError.verification }
            if options.preset != .target || StorageManager.size(output)<=Int64(options.targetMB)*1_000_000 { return output }
        };throw ToolkitError.targetFailed
    }
}
enum PDFEngine {
    static func process(_ source:URL,action:SmartAction,into directory:URL) throws -> URL {
        guard StorageManager.size(source)<512*1024*1024,let document=PDFDocument(url:source),!document.isLocked,document.pageCount<=10000 else { throw ToolkitError.unavailable }
        let base=source.deletingPathExtension().lastPathComponent
        if action == .extractText {
            guard let text=document.string,!text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw ToolkitError.unavailable }
            let result=directory.appendingPathComponent(base+".txt");try text.write(to:result,atomically:true,encoding:.utf8);return result
        }
        guard action == .compress else { throw ToolkitError.unavailable }
        let output=directory.appendingPathComponent(base+".pdf")
        guard document.write(to:output,withOptions:[.saveImagesAsJPEGOption:true,.optimizeImagesForScreenOption:true]),let verify=PDFDocument(url:output),verify.pageCount==document.pageCount,verify.string==document.string else { throw ToolkitError.verification }
        return StorageManager.size(output)<StorageManager.size(source) ? output:source
    }
}
