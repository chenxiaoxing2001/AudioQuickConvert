import Foundation
let fm=FileManager.default
@discardableResult func run(_ name:String,_ args:[String])throws->String{
    let task=Process(),pipe=Pipe()
    task.executableURL=Bundle.main.resourceURL!.appendingPathComponent(name)
    task.arguments=args
    task.standardError=pipe
    task.standardOutput=FileHandle.nullDevice
    try AudioJobs.launch(task)
    let err=pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    if task.terminationStatus != 0 {
        throw Problem(String(decoding:err.suffix(450),as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines))
    }
    return String(decoding:err,as:UTF8.self)
}
typealias EncodeProgress = @Sendable (Double?) -> Void

private func encodeWithProgress(_ args:[String],duration:Double?,report:EncodeProgress)throws {
    let task=Process(),pipe=Pipe()
    task.executableURL=Bundle.main.resourceURL!.appendingPathComponent("ffmpeg")
    task.arguments=["-progress","pipe:1","-stats_period","0.12","-nostats"]+args
    task.standardOutput=pipe
    task.standardError=pipe
    var pending=Data(),tail=Data()
    report(duration == nil ? nil:0)
    try AudioJobs.launch(task)
    while true {
        let chunk=pipe.fileHandleForReading.availableData
        if chunk.isEmpty {break}
        pending.append(chunk)
        while let end=pending.firstIndex(of:10){
            let line=String(decoding:pending[..<end],as:UTF8.self)
            pending.removeSubrange(...end)
            if line.hasPrefix("out_time_us="),let time=Double(line.dropFirst(12)),time.isFinite,let duration {
                report(min(0.995,max(0,time/1_000_000/duration)))
            }else if !line.contains("=") {
                tail.append(contentsOf:(line+"\n").utf8)
                tail=tail.suffix(1024)
            }
        }
    }
    task.waitUntilExit()
    guard task.terminationStatus==0 else {
        let message=String(decoding:tail.suffix(420),as:UTF8.self)
        throw Problem(message.isEmpty ? "无法完成 MP3 编码。":message)
    }
}

func convert(_ from:URL,_ target:String,_ folder:URL?,_ quality:Quality,progress:EncodeProgress?=nil)throws->URL {
    try encodeTrack(from,target,folder,quality,progress:progress).url
}

private func encodeTrack(_ from:URL,_ target:String,_ folder:URL?,_ quality:Quality,progress:EncodeProgress?=nil,expectedSource:SourceStamp?=nil)throws->(url:URL,stamp:SourceStamp?,source:AudioInfo) {
    guard normal.contains(target) else{throw invalid}
    let original=SourceStamp(from)
    if let expectedSource,original != expectedSource {
        throw Problem("识别后源文件发生了变化，请移除后重新添加。")
    }
    let dir=folder ?? from.deletingLastPathComponent()
    let tmp=dir.appendingPathComponent(".audio-"+UUID().uuidString)
    try fm.createDirectory(at:tmp,withIntermediateDirectories:false)
    defer{try? fm.removeItem(at:tmp)}
    let title=from.deletingPathExtension().lastPathComponent
    let (input,source)=try inspect(from,tmp)
    let profile=Profile(target,[source]),type=profile.type
    if let message=profile.restriction {throw Problem(message)}
    let q=profile.resolved(quality,for:source)
    if profile.lossy && type != "ogg" && q.kbps==0 {throw Problem("没有合适的码率，请更换输出格式。")}
    let hz=q.hz,bits=q.bits,floating=q.floating
    let output=tmp.appendingPathComponent("encoded."+type)
    var codecs=["mp3":"libmp3lame","m4a":"aac","aac":"aac","wma":"wmav2","ogg":"libvorbis","flac":"flac"]
    codecs["aiff"]=floating ? "pcm_f32be":bits==8 ? "pcm_s8":"pcm_s\(bits)be"
    codecs["wav"]=floating ? "pcm_f32le":bits==8 ? "pcm_u8":"pcm_s\(bits)le"
    codecs["ape"]=codecs["wav"]
    var args=["-nostdin","-v","error","-xerror","-abort_on","empty_output"]+source.inputOptions+["-i",input.path,"-map","0:a:0","-vn","-c:a",codecs[type]!,"-ar",String(hz)]
    let layout=profile.destination(q.layout,source.layout)
    if layout=="mono" && source.layout=="stereo" {
        let useLeft=try scanPCM(input,leftOnly:true,tempoSource:source).1
        args += ["-af",useLeft ? "pan=mono|c0=c0":"pan=mono|c0=c1"]
    }else if (source.layout=="mono" || source.layout=="stereo") && layout != "mono" && layout != "stereo" {
        args += ["-af","aformat=channel_layouts=stereo,surround=chl_out="+layout]
    }
    // The bundled WMAv2 decoder discards the first frame. Delay in *output*
    // samples so that even a click at time zero survives resampling.
    if type=="wma" || (["dsf","dff"].contains(source.kind) && type=="aac") {
        let frame=hz<=16000 ? 512:(hz<=22050 ? 1024:2048)
        let padding=type=="wma" ? "adelay=\(frame)S:all=1":"apad=whole_len=2048"
        let filters="aresample=\(hz),"+padding
        if let filter=args.firstIndex(of:"-af"){args[filter+1]+=","+filters}
        else{args += ["-af",filters]}
    }
    let variants=["3.0(back)","5.1(side)","5.0(side)","quad(side)","7.1(wide)","7.1(wide-side)","6.1(back)","6.1(front)"]
    let preserve=q.layout=="auto" && ["wav","flac"].contains(type) && variants.contains(source.originalLayout)
    args += ["-ch_layout",preserve ? source.originalLayout:layout]
    if profile.lossy {
        if type=="ogg" {
            args += ["-q:a",String(q.vorbis)]
            // Keep the first and last granule positions on separate pages for short clips.
            args += ["-page_duration",(source.duration ?? 0)<0.25 ? "1":"100000"]
        }
        else {args += ["-b:a",String(q.kbps)+"k"]}
    }else if type=="flac"{
        args += ["-sample_fmt",bits==16 ? "s16":"s32","-bits_per_raw_sample",String(bits)]
    }else if type=="wav" {args += ["-rf64","auto"]}
    let wav=tmp.appendingPathComponent("pcm.wav")
    let command=args+[(type=="ape" ? wav:output).path]
    if let progress {try encodeWithProgress(command,duration:source.duration,report:progress)}
    else{try run("ffmpeg",command)}
    if type=="ape"{try run("mac",[wav.path,output.path,"-c2000"])}
    let check=try probe(output,forcedFormat:["mp3","aac"].contains(type) ? type:nil)
    guard check.layout==layout,!preserve || check.originalLayout==source.originalLayout else{throw Problem("编码后的声道布局与设置不同，请更换声道或格式。")}
    guard check.hz==hz,check.floating==floating, bits==0 || check.bits==bits else{throw Problem("输出采样率或位深与设置不符，请更换参数。")}
    // Downmix can drop an LFE-only track or cancel every sample. An intentionally
    // silent input is still a valid conversion.
    if layout != source.layout && (layout=="mono" || layout=="stereo"),
       try !scanPCM(output,options:check.inputOptions).signal,
       try scanPCM(input,options:source.inputOptions).signal {
        throw Problem("转换后声音完全消失。请改用保留源声道和位深的输出设置。")
    }
    if let original,SourceStamp(from) != original {
        throw Problem("转换期间源文件发生了变化，请重新添加。")
    }
    let stamp=SourceStamp(output)
    return (try saveAudio(output,dir,title,target),stamp,source)
}
func saveAudio(_ ready:URL,_ dir:URL,_ title:String,_ target:String?=nil)throws->URL {
    var i=1
    var shortened=false
    while true {
        try AudioJobs.check()
        let suffix=(i==1 ? "":" (\(i))")+(target.map{"."+$0} ?? "")
        var base=title
        if shortened {
            // Leave room for the complete extension and counter, including on
            // volumes whose name limit is measured in UTF-8 bytes.
            while !base.isEmpty,base.utf8.count+suffix.utf8.count>255 {base.removeLast()}
            if base.isEmpty {base="音频"}
        }
        let dest=dir.appendingPathComponent(base+suffix)
        // Finder and the main queue may finish the same title concurrently.
        // The temporary file lives on the destination volume.
        if renamex_np(ready.path,dest.path,UInt32(RENAME_EXCL))==0 {return dest}
        let code=errno
        if code==ENAMETOOLONG,!shortened,base.utf8.count+suffix.utf8.count>255 {
            shortened=true
            continue
        }
        if code != EEXIST {
            guard code==ENOTSUP || code==EINVAL else{throw POSIXError(POSIXErrorCode(rawValue:code) ?? .EIO)}
            do{try fm.moveItem(at:ready,to:dest);return dest}
            catch let e as CocoaError where e.code == .fileWriteFileExists {}
        }
        i+=1
    }
}

// Capture identity before encoding so a later replacement at the same path stays put.
struct SourceStamp:Equatable {
    let device:UInt64,inode:UInt64,size:UInt64,modified:Date
    init?(_ file:URL){
        guard let a=try? fm.attributesOfItem(atPath:file.path),
              a[.type] as? FileAttributeType == .typeRegular,
              let disk=a[.systemNumber] as? NSNumber,let id=a[.systemFileNumber] as? NSNumber,
              let length=a[.size] as? NSNumber,let date=a[.modificationDate] as? Date else{return nil}
        device=disk.uint64Value;inode=id.uint64Value;size=length.uint64Value;modified=date
    }
}
struct ConversionResult {
    var stems:URL?
    let output:URL
    var trashed=false
    var warning:String?
}

func convertTrack(_ file:URL,_ target:String,_ directory:URL?,_ quality:Quality,
                  deleteOriginal:Bool=false,
                  expectedSource:SourceStamp?=nil,
                  separate:((URL)throws->URL)?=nil,
                  recycle:(URL)throws->Void={try fm.trashItem(at:$0,resultingItemURL:nil)})throws->ConversionResult{
    let stamp=expectedSource ?? SourceStamp(file)
    let (output,encoded,source)=try encodeTrack(file,target,directory,quality,expectedSource:stamp)
    var result=ConversionResult(output:output)
    do{
        if separate != nil,let stamp,SourceStamp(file) != stamp {
            throw Problem("转换期间源文件发生了变化，请重新添加。")
        }
        result.stems=try separate?(output)
    }catch{
        result.warning="普通转换已完成，分离失败，已保留源文件。"+error.localizedDescription
        return result
    }
    guard deleteOriginal else{return result}
    do {
        guard !source.hasOtherStreams else {
            throw Problem("源文件含其他音轨、视频或附加流，只转换了第一条音轨。")
        }
        guard let stamp,let dest=encoded,dest.size>0,SourceStamp(output)==dest,
              stamp.device != dest.device || stamp.inode != dest.inode else{
            throw Problem("无法安全确认源文件和输出文件。")
        }
        let options=allowed + (["mp3","aac"].contains(target) ? ["-f",target]:[])
        guard try scanPCM(output,options:options).signal else {
            throw Problem("输出全程静音，请检查声道和位深设置。")
        }
        guard SourceStamp(file)==stamp,SourceStamp(output)==dest else {
            throw Problem("转换期间文件发生了变化。")
        }
        try AudioJobs.check()
        try recycle(file)
        result.trashed=true
    }catch{
        result.warning="已输出文件，未移除源文件。"+error.localizedDescription
    }
    return result
}


// Window and Finder tasks have independent cancellation scopes.
final class AudioJobs:@unchecked Sendable {
    @TaskLocal static var current:AudioJobs?
    static let activeWork=DispatchGroup()
    private let lock=NSLock()
    private var closed=false
    private let processes=NSHashTable<Process>.weakObjects()

    var cancelled:Bool {lock.withLock{closed}}
    func cancel(){
        let children=lock.withLock{
            closed=true
            return processes.allObjects
        }
        for task in children where task.isRunning {task.terminate()}
    }
    static func launch(_ task:Process)throws{
        guard let scope=current else{return try task.run()}
        try scope.lock.withLock{
            guard !scope.closed else{throw CancellationError()}
            try task.run()
            scope.processes.add(task)
        }
    }
    static func check()throws{
        if current?.cancelled==true {throw CancellationError()}
    }
    func perform<T:Sendable>(_ body:@escaping @Sendable ()throws->T)async throws->T{
        Self.activeWork.enter()
        defer { Self.activeWork.leave() }
        return try await Task.detached(priority:.userInitiated){
            try Self.$current.withValue(self){
                try Self.check()
                return try body()
            }
        }.value
    }
}
