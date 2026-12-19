import Foundation
import Metal
import Synchronization

struct SeparationPlan:Sendable {
    static let gpuName=MTLCreateSystemDefaultDevice()?.name
    static let gpuAvailable=gpuName != nil
    private let runner=BatchRunner()
    private let harmonyRunner=BatchRunner()
    static let harmonyStart=0.58
    static let harmonyFolder="mel_band_roformer_karaoke_aufr33_viperx"
    static let compactInst="inst_v2.fp16.bin"
    static let compactHarmony="karaoke.fp16.bin"
    private static func compactModel(_ name:String,in folder:URL,size:UInt64)->URL? {
        let url=folder.appendingPathComponent(name)
        guard fm.isReadableFile(atPath:url.path),SourceStamp(url)?.size==size else{return nil}
        return url
    }
    static func harmonyModel(in folder:URL)->URL? {
        if let small=compactModel(compactHarmony,in:folder,size:456405832){return small}
        let candidate=folder.appendingPathComponent(harmonyFolder+"_sdr_10.1956.ckpt")
        guard fm.isReadableFile(atPath:candidate.path),SourceStamp(candidate)?.size==913096801 else{return nil}
        return candidate
    }
    // Only migrate the old implicit location once. Explicit paths stay independent.
    static func initialHarmonyPath(_ defaults:UserDefaults)->String {
        if let saved=defaults.string(forKey:"harmonyModelPath") {return saved}
        guard let old=defaults.string(forKey:"modelPath"),!old.isEmpty else{return ""}
        let folder=URL(fileURLWithPath:old,isDirectory:true)
        let sibling=folder.deletingLastPathComponent().appendingPathComponent(harmonyFolder)
        for candidate in [sibling,folder] where harmonyModel(in:candidate) != nil {
            defaults.set(candidate.path,forKey:"harmonyModelPath")
            return candidate.path
        }
        return ""
    }
    let folder:URL
    let mp3:Bool
    let gpu:Bool
    var harmonyDirectory:URL?=nil
    var harmony:Bool {harmonyDirectory != nil}

    private struct Config:Decodable {
        let type:String,sample_rate:Int,stereo:Bool,num_stems:Int,n_fft:Int,hop_length:Int,win_length:Int
        let chunk_size:Int,num_overlap:Int,stem_names:[String],residual_name:String
    }
    static func model(in folder:URL)throws->URL {
        if let small=compactModel(compactInst,in:folder,size:787039240){return small}
        let files=try fm.contentsOfDirectory(at:folder.resolvingSymlinksInPath(),includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
        var matches=[URL]()
        for url in files where url.pathExtension.lowercased()=="json" {
            guard let data=try? Data(contentsOf:url),let c=try? JSONDecoder().decode(Config.self,from:data),
                  c.type=="mel_band_roformer",c.sample_rate==44100,c.stereo,c.num_stems==1,
                  c.n_fft==2048,c.win_length==2048,c.hop_length==441,c.chunk_size==485100,c.num_overlap==2,
                  c.stem_names==["instrumental"],c.residual_name=="vocals" else{continue}
            let name=url.deletingPathExtension().lastPathComponent
            if let model=[".fp16.onnx",".onnx"].compactMap({suffix in files.first{$0.lastPathComponent==name+suffix}}).first,
               fm.isReadableFile(atPath:model.path){matches.append(model)}
        }
        guard matches.count==1 else{throw Problem("请选择「精简版」中的「伴奏分离模型」文件夹，或含 Inst v2 JSON 和 ONNX 的原版文件夹。")}
        return matches[0]
    }

    // Compact files support both CPU and MPS directly.
    static func checkpoint(for model:URL)->URL {
        if model.pathExtension=="bin" {return model}
        var base=model.deletingPathExtension()
        if base.pathExtension=="fp16" {base=base.deletingPathExtension()}
        return base.appendingPathExtension("ckpt")
    }
    func split(_ file:URL,beside output:URL,fallback:()->Void={},progress:(Double)->Void)throws->URL {
        progress(0)
        let model=try Self.model(in:folder)
        let karaoke=harmonyDirectory.flatMap{Self.harmonyModel(in:$0)}
        if harmony && karaoke==nil {throw Problem("请在设置中重新选择「和声分离模型」文件夹。")}
        let parent=output.deletingLastPathComponent()
        let temp=parent.appendingPathComponent(".stems-"+UUID().uuidString)
        let result=temp.appendingPathComponent("result")
        try fm.createDirectory(at:temp,withIntermediateDirectories:false)
        defer{try? fm.removeItem(at:temp)}
        try fm.createDirectory(at:result,withIntermediateDirectories:false)
        // The ordinary conversion has already finished. The helper loads weights
        // while we prepare PCM, then waits for the first complete mix on stdin.
        if gpu {runner.prepareGPU(model:model,dir:temp)}
        try AudioJobs.check()
        let (input,sourceInfo)=try inspect(file,temp)
        let mix=temp.appendingPathComponent("mix.raw")
        let flags=["-v","error","-nostdin","-xerror","-abort_on","empty_output"]
        let pcm=["-ar","44100","-ac","2","-f","f32le"]
        // Apply headroom once to the model input, shared by both stems and CPU retries.
        let decode=["-i",input.path,"-map","0:a:0","-vn","-af","volume=-2dB:precision=double"]
        try run("ffmpeg",flags+sourceInfo.inputOptions+decode+pcm+[mix.path])
        progress(0.04)
        let second=temp.appendingPathComponent("harmony")
        let first=["伴奏","人声"].map{temp.appendingPathComponent($0+".raw")}
        let extra=["和声","主唱"].map{second.appendingPathComponent($0+".raw")}
        let stems=harmony ? first+extra:first
        let codec=mp3 ? ["-c:a","libmp3lame","-b:a","320k","-compression_level","0"]:["-c:a","pcm_f32le","-rf64","auto"]
        guard let size=SourceStamp(mix)?.size,size>0 else{throw Problem("没有可分离的音频。")}
        let ext=mp3 ? "mp3":"wav"
        let urls=stems.map{result.appendingPathComponent($0.deletingPathExtension().lastPathComponent).appendingPathExtension(ext)}
        // For longer MP3 jobs, start encoding as soon as the first block is
        // committed. The raw files remain available for an ordinary retry.
        func startEncoders(_ indices:Range<Int>)->[StemEncoder?] {
            indices.map{i in
                guard mp3,size>44100*8*10 else{return nil}
                return try? StemEncoder(source:stems[i],arguments:flags+pcm+["-i","pipe:0"]+codec+[urls[i].path])
            }
        }
        let original=startEncoders(0..<2)
        defer{for encoder in original {encoder?.cancel()}}
        let mid=Self.harmonyStart
        try runner.process(model:model,dir:temp,gpu:gpu,encoders:original,fallback:fallback){p in
            progress(harmony ? min(mid,0.04+max(0,p-0.04)*(mid-0.04)/0.88):p)
        }
        guard first.allSatisfy({SourceStamp($0)?.size==size}) else{throw Problem("分离音频长度异常。")}
        var additional=[StemEncoder?]()
        defer{for encoder in additional {encoder?.cancel()}}
        if let karaoke {
            try AudioJobs.check()
            try fm.createDirectory(at:second,withIntermediateDirectories:false)
            // Feed the first pass's exact float samples to the second pass.
            // No second gain change, lossy encode or sample-rate conversion.
            let voice=second.appendingPathComponent("mix.raw")
            do{try fm.linkItem(at:first[1],to:voice)}
            catch{try fm.copyItem(at:first[1],to:voice)}
            additional=startEncoders(2..<4)
            progress(mid)
            do{
                try harmonyRunner.process(model:karaoke,dir:second,gpu:gpu,encoders:additional,fallback:fallback){p in
                    progress(mid+max(0,p-0.04)*(0.92-mid)/0.88)
                }
            }catch{
                try AudioJobs.check()
                throw Problem("和声分离失败。"+error.localizedDescription)
            }
            guard extra.allSatisfy({SourceStamp($0)?.size==size}) else{throw Problem("和声分轨长度异常。")}
        }
        let encoders=original+additional
        // Each encoder owns one output. Join both before publishing the folder
        // or removing temporary files. Dispatch workers need the same cancel scope.
        let jobs=AudioJobs.current
        let failure=Mutex<Error?>(nil)
        progress(0.95)
        DispatchQueue.concurrentPerform(iterations:stems.count){i in
            do{
                try AudioJobs.$current.withValue(jobs){
                    let stem=stems[i]
                    let url=urls[i]
                    if encoders[i]?.finish(expected:Int64(size)) != true {
                        try AudioJobs.check()
                        try run("ffmpeg",flags+["-y"]+pcm+["-i",stem.path]+codec+[url.path])
                    }
                    let options=allowed + (mp3 ? ["-f","mp3"]:[])
                    try run("ffmpeg",flags+options+["-i",url.path,"-map","0:a:0","-f","null","-"])
                }
            }catch{failure.withLock{if $0==nil {$0=error}}}
        }
        if let error=failure.withLock({$0}) {throw error}
        progress(0.99)
        let base=file.deletingPathExtension().lastPathComponent
        let dest=try saveAudio(result,parent,base)
        progress(1)
        return dest
    }
}

// Home serializes the queue. Keep one helper alive until the batch releases its plan.
private final class BatchRunner:@unchecked Sendable {
    private let lock=NSLock()
    private var worker:ModelWorker?
    private var failedGPU=false
    private var fast=UserDefaults.standard.object(forKey:"mpsFast") as? Bool ?? true
    private var rapid=UserDefaults.standard.bool(forKey:"rapidSeparation")

    func prepareGPU(model:URL,dir:URL){
        lock.withLock{
            guard !failedGPU,worker==nil,SeparationPlan.gpuAvailable else{return}
            // A failed prelaunch is handled by the normal retry path in process.
            worker=try? ModelWorker(model:model,gpu:true,dir:dir,fast:fast,rapid:rapid)
        }
    }

    func process(model:URL,dir:URL,gpu:Bool,encoders:[StemEncoder?],fallback:()->Void,progress:(Double)->Void)throws{
        lock.lock()
        defer{lock.unlock()}
        if gpu && failedGPU {fallback()}
        while true {
            let accelerated=gpu && !failedGPU
            do{
                if worker==nil {
                    worker=try ModelWorker(model:model,gpu:accelerated,dir:dir,fast:accelerated && fast,rapid:rapid)
                }
                try worker!.infer(dir,encoders:encoders,progress:progress)
                return
            }catch{
                worker=nil
                for encoder in encoders {encoder?.cancel()}
                try AudioJobs.check()
                guard accelerated else{throw error}
                if fast && SeparationPlan.gpuAvailable && fm.isReadableFile(atPath:SeparationPlan.checkpoint(for:model).path) {
                    if rapid {rapid=false}else{fast=false}
                    continue
                }
                UserDefaults.standard.set("上次 GPU 尝试失败，已转 CPU。"+String(error.localizedDescription.prefix(150)),forKey:"gpuSeparationStatus")
                failedGPU=true
                fallback()
                progress(0.04)
            }
        }
    }
}

private final class ModelWorker {
    private let process=Process()
    private let gpu:Bool
    private let fast:Bool
    private let harmony:Bool
    private let rapid:Bool
    private var verified=false
    private let input=Pipe(),output=Pipe()
    init(model:URL,gpu:Bool,dir:URL,fast:Bool,rapid:Bool)throws{
        let harmony=model.pathExtension.lowercased()=="ckpt" || model.lastPathComponent==SeparationPlan.compactHarmony
        let native=gpu || harmony || model.lastPathComponent==SeparationPlan.compactInst
        self.harmony=harmony
        self.rapid=fast && rapid
        self.fast=fast
        self.gpu=gpu
        let bundle=Bundle.main
        let helpers=bundle.bundleURL.pathExtension=="app" ? bundle.bundleURL.appendingPathComponent("Contents/Helpers"):bundle.resourceURL!
        process.executableURL=helpers.appendingPathComponent(native ? "AudioMPS":"AudioSeparate")
        if native {
            let checkpoint=SeparationPlan.checkpoint(for:model)
            guard fm.isReadableFile(atPath:checkpoint.path) else{throw Problem("模型文件夹缺少同名 CKPT 文件。")}
            process.arguments=[checkpoint.path,gpu ? "gpu":"reference",self.rapid ? "rapid":(fast ? "fast":"classic")]+(harmony ? ["karaoke"]:[])
            var environment=ProcessInfo.processInfo.environment
            environment["PYTORCH_ENABLE_MPS_FALLBACK"]="0"
            process.environment=environment
        }else{
            let system=ProcessInfo.processInfo
            let cores=system.activeProcessorCount
            let longInput=(SourceStamp(dir.appendingPathComponent("mix.raw"))?.size ?? 0)>485100*8
            let parallel=cores>=14 && system.physicalMemory>=32*1024*1024*1024 && longInput
            process.arguments=[model.path,parallel ? "cpu2":"cpu",String(cores)]
        }
        process.standardInput=input
        process.standardOutput=output
        process.standardError=FileHandle.nullDevice
        try AudioJobs.launch(process)
        // A failed device can close the pipe between jobs.
        _=fcntl(input.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)
    }
    deinit {
        try? input.fileHandleForWriting.close()
    }
    func infer(_ directory:URL,encoders:[StemEncoder?],progress:(Double)->Void)throws{
        verified=false
        var started:TimeInterval?
        var samples=0.0
        // During preloading the helper can finish before PCM is ready.
        // Drain its startup error (or inspect SIGALRM at EOF) even in that case.
        if process.isRunning {
            do {
                try input.fileHandleForWriting.write(contentsOf:Data(directory.path.utf8)+Data([0]))
            }catch {
                try AudioJobs.check()
                if process.isRunning {throw error}
            }
        }
        var buffer=Data()
        while true {
            let data=output.fileHandleForReading.availableData
            if data.isEmpty {
                process.waitUntilExit()
                if gpu && process.terminationReason == .uncaughtSignal && process.terminationStatus==SIGALRM {
                    throw Problem("MPS 初始化或单段推理超时。")
                }
                throw Problem("模型进程退出（\(process.terminationStatus)），请检查模型和可用内存。")
            }
            buffer.append(data)
            while let i=buffer.firstIndex(of:10) {
                let line=String(decoding:buffer[..<i],as:UTF8.self)
                buffer.removeSubrange(...i)
                if line=="mps-ok" && gpu {
                    verified=true
                    continue
                }
                if line=="done" {
                    guard !gpu || verified else{throw Problem("未收到 MPS 计算确认。")}
                    if gpu,let started,samples>0 {
                        let seconds=max(0.001,ProcessInfo.processInfo.systemUptime-started)
                        let speed=String(format:"%.2f",samples/44100/seconds)
                        let mode=rapid ? "CPU + GPU 极速":(fast ? "GPU 优化":"GPU 标准")
                        UserDefaults.standard.set((harmony ? "上次和声分离 · ":"上次分离 · ")+mode+" · "+speed+" 倍实时速度",forKey:"gpuSeparationStatus")
                    }
                    return
                }
                if line.hasPrefix("error ") {throw Problem(String(line.dropFirst(6)))}
                let pair=line.split(separator:" ").compactMap{Double($0)}
                if pair.count==2,pair[1]>0 {
                    if pair[0]==0 {
                        started=ProcessInfo.processInfo.systemUptime
                        samples=pair[1]
                    }else if let frames=Int64(exactly:pair[0]),frames>0,frames<=Int64.max/8 {
                        for encoder in encoders {encoder?.commit(frames*8)}
                    }
                    progress(0.08+0.84*pair[0]/pair[1])
                }
            }
        }
    }
}

// Only this serial queue accesses the read cursor and the pipe's write end.
// A failed GPU attempt invalidates the prefix, so never reuse its encoders.
private final class StemEncoder:@unchecked Sendable {
    private let queue=DispatchQueue(label:"audio.stem.encoder",qos:.userInitiated)
    private let source:URL
    private let task=Process()
    private let pipe=Pipe()
    private var reader:FileHandle?
    private var written:Int64=0
    private var closed=false

    init(source:URL,arguments:[String])throws {
        self.source=source
        task.executableURL=Bundle.main.resourceURL!.appendingPathComponent("ffmpeg")
        task.arguments=arguments
        task.standardInput=pipe
        task.standardError=FileHandle.nullDevice
        task.standardOutput=FileHandle.nullDevice
        guard fcntl(pipe.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)==0 else{throw invalid}
        try AudioJobs.launch(task)
    }

    func commit(_ end:Int64){
        queue.async{[self] in
            guard !closed,end>written else{return}
            do {
                if reader==nil {reader=try FileHandle(forReadingFrom:source)}
                guard let reader else{throw invalid}
                while written<end {
                    guard let bytes=try reader.read(upToCount:Int(min(262144,end-written))),!bytes.isEmpty else{throw invalid}
                    try pipe.fileHandleForWriting.write(contentsOf:bytes)
                    written+=Int64(bytes.count)
                }
            }catch{close()}
        }
    }

    private func close(){
        guard !closed else{return}
        closed=true
        try? reader?.close()
        try? pipe.fileHandleForWriting.close()
    }

    func finish(expected:Int64)->Bool {
        queue.sync{
            let complete = !closed && written==expected
            close()
            // Even after a short read or a failed write, wait for FFmpeg to
            // release the destination before a full-file retry can overwrite it.
            task.waitUntilExit()
            return complete && task.terminationStatus==0
        }
    }

    func cancel(){
        if task.isRunning {task.terminate()}
        queue.sync{close()}
        task.waitUntilExit()
    }
}
