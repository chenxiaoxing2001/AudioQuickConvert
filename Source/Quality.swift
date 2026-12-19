import Foundation

let samples = [7350,8000,11025,12000,16000,22050,24000,32000,44100,48000,64000,88200,96000,176400,192000,352800,384000]
func frequency(_ hz:Int)->String {
    if hz == 0 { return "自动" }
    let n = hz % 1000 == 0 ? String(hz/1000) : String(Double(hz)/1000)
    return n+" kHz"
}
enum DepthChoice:Hashable {
    case automatic, integer(Int), float32
    var label:String {
        switch self {
        case .automatic:return "自动"
        case .integer(let n):return n==32 ? "32 位整数":"\(n) 位"
        case .float32:return "32 位浮点"
        }
    }
}
struct Quality {
    var hz=0, bits=0, kbps=0, vorbis=10
    var floating=false
    var layout="auto"
    var choice:DepthChoice {
        get {floating ? .float32 : (bits==0 ? .automatic:.integer(bits))}
        set {
            floating=newValue == .float32
            if case .integer(let n)=newValue {bits=n}
            else {bits=floating ? 32:0}
        }
    }
}
struct Profile {
    let type:String
    private let maxHz:Int,maxBits:Int,maxKbps:Int
    private struct RateInput:Hashable {
        let hz:Int,mono:Bool,kbps:Int?
    }
    private let rateInputs:Set<RateInput>
    init(_ target:String,_ sources:[AudioInfo]=[]) {
        type=target
        maxHz=sources.map{$0.hz}.min() ?? Int.max
        maxBits=sources.map{$0.bits}.filter{$0>0}.min() ?? Int.max
        maxKbps=sources.compactMap{$0.kbps}.min() ?? Int.max
        if sources.count>1 && ["mp3","m4a","aac"].contains(target) {
            rateInputs=Set(sources.map{RateInput(hz:$0.hz,mono:$0.layout=="mono",kbps:$0.kbps)})
        }else{rateInputs=[]}
    }
    var restriction:String? {
        if rates.isEmpty{return "源采样率低于此格式的最低档，请更换输出格式"}
        if !lossy && depths.isEmpty{return "源位深低于此格式的最低档，请选择 WAV 或 AIFF"}
        if lossy && type != "ogg" && bitrates(rates.first ?? 0).isEmpty{return "源码率低于此格式的最低档，请更换输出格式"}
        return nil
    }
    var depths:[Int] {supportedDepths.filter{$0<=maxBits}}
    private var supportedDepths:[Int] {
        switch type {
        case "wav","aiff": return [8,16,24,32]
        case "flac","ape": return [16,24]
        default: return []
        }
    }
    var allowsFloat:Bool {depths.contains(32)}
    var choices:[DepthChoice] {
        if depths.isEmpty{return []}
        return [.automatic]+depths.map(DepthChoice.integer)+(allowsFloat ? [.float32]:[])
    }
    var rates:[Int] {
        // MPEG-1 Layer III has no target below 32 kbps.
        supportedRates.filter{$0<=maxHz && !(type=="mp3" && maxKbps<32 && $0>=32000)}
    }
    private var supportedRates:[Int] {
        switch type {
        case "mp3","wma": return samples.filter{(8000...48000).contains($0)}
        case "m4a","aac": return samples.filter{$0<=96000}
        case "ogg":return samples.filter{(8000...192000).contains($0)}
        default:return samples.filter{$0>=8000}
        }
    }
    var lossy:Bool {supportedDepths.isEmpty}
    func sample(_ wanted:Int)->Int {
        let hz=wanted>0 ? wanted:44100
        return rates.last{$0<=hz} ?? 0
    }
    func bitrates(_ hz:Int,_ mono:Bool=false)->[Int] {
        guard lossy,type != "ogg" else{return []}
        let ceiling:Int
        switch type {
        case "mp3":ceiling=hz<16000 ? 64:(hz<32000 ? 160:320)
        case "wma":ceiling=256
        default:ceiling=min(320,(mono ? 6:12)*hz/1000)
        }
        let low:[Int]
        switch type {
        case "mp3":low=hz<32000 ? [8,16,24]:[]
        case "wma":low=[24]
        default:low=[4,6,8,10,12,16,20,24]
        }
        return (low+[32,48,64,80,96,112,128,160,192,224,256,320]).filter{$0<=ceiling && $0<=maxKbps}
    }
    // In automatic mode each file can end up in a different MPEG rate band.
    func commonBitrates(_ q:Quality,_ inputs:[Int],_ hasMono:Bool=false)->[Int] {
        guard lossy,type != "ogg" else{return []}
        if q.hz != 0 || rateInputs.count<2 {
            let hz=q.hz != 0 ? q.hz:(inputs.map(sample).min() ?? 44100)
            return bitrates(hz,q.layout=="mono" || (q.layout=="auto" && hasMono))
        }
        var common:Set<Int>?
        for item in rateInputs {
            let source=AudioInfo(kind:"",hz:item.hz,bits:0,layout:item.mono ? "mono":"stereo",kbps:item.kbps)
            let single=Profile(type,[source])
            let values=single.bitrates(single.sample(item.hz),q.layout=="mono" || (q.layout=="auto" && item.mono))
            common=common?.intersection(values) ?? Set(values)
            if common?.isEmpty==true {break}
        }
        return common?.sorted() ?? []
    }
    func limit(_ q:Quality,_ inputs:[Int],_ hasMono:Bool=false)->Quality {
        var result=q
        if !layouts.contains(q.layout){result.layout="auto"}
        if !rates.contains(q.hz){result.hz=0}
        if !choices.contains(q.choice){result.choice = .automatic}
        let available=commonBitrates(result,inputs,hasMono)
        if !available.contains(q.kbps){result.kbps=0}
        return result
    }
    // Resolve automatic settings only for the individual file being encoded.
    func resolved(_ quality:Quality,for source:AudioInfo)->Quality {
        var q=limit(quality,[source.hz],source.layout=="mono")
        if q.hz==0 {q.hz=sample(source.hz)}
        if q.bits==0 && !lossy {
            q.bits=depth(0,source.bits)
            q.floating=allowsFloat && (source.floating || source.bits==0)
        }
        if q.kbps==0 {
            let mono=destination(q.layout,source.layout)=="mono"
            q.kbps=bitrates(q.hz,mono).last ?? 0
        }
        return q
    }
    func depth(_ requested:Int,_ source:Int)->Int {
        if depths.contains(requested){return requested}
        return depths.last{$0 <= (source>0 ? source:32)} ?? 0
    }
}
struct AudioInfo {
    let kind:String,hz:Int,bits:Int
    var floating=false
    var layout="stereo"
    var originalLayout=""
    var kbps:Int?
    var duration:Double?
    var hasOtherStreams=false
    var forcedFormat:String?
    var inputOptions:[String] {allowed + (forcedFormat.map{["-f",$0]} ?? [])}
    var peaks=[Float]()
    var bpm:Double?
    var detail:String {
        let depth=floating ? "\(bits) 位浮点":DepthChoice.integer(bits).label
        let rate=["dsf","dff"].contains(kind) ? frequency(hz*8)+" DSD":frequency(hz)
        return kind.uppercased()+"   ·   "+rate+(bits>0 ? "   ·   "+depth:"")+"   ·   "+layoutName(layout)
    }
}
let allowed=["-protocol_whitelist","file","-format_whitelist","mp3,wav,mov,asf,ogg,flac,ape,aiff,aac,caf,wv,tta,ac3,eac3,dsf,iff,dts,dtshd,mpc,mpc8,amr,amrnb,amrwb,shn,tak,au,alac"]
func probe(_ url:URL,forcedFormat:String?=nil)throws->AudioInfo {
    let options=allowed + (forcedFormat.map{["-f",$0]} ?? [])
    let log=try run("ffmpeg",["-hide_banner","-nostdin","-abort_on","empty_output"]+options+["-i",url.path,"-map","0:a:0","-frames:a","1","-f","null","-"])
    let lines=log.components(separatedBy:"\n")
    let streams=lines.prefix{!$0.hasPrefix("Stream mapping:") && !$0.hasPrefix("Output #")}
        .filter{$0.trimmingCharacters(in:.whitespaces).hasPrefix("Stream #0:")}
    guard let container=lines.first(where:{$0.hasPrefix("Input #0, ")})?.split(separator:",").dropFirst().first,
          let stream=streams.first(where:{$0.contains("Audio: ")}),
          let raw=stream.components(separatedBy:"Audio: ").last,
          let hz=raw.components(separatedBy:", ").first(where:{$0.hasSuffix(" Hz")}).flatMap({Int($0.dropLast(3))}),hz>0 else{throw invalid}
    let codec=String(raw.prefix{ $0 != " " && $0 != "," })
    var kind=String(container).trimmingCharacters(in:.whitespaces)
    if kind=="mov"{kind="m4a"}
    if kind=="asf"{kind="wma"}
    if kind=="iff" {
        guard codec.hasPrefix("dsd_") else{throw Problem("仅支持未压缩的 DFF 音频。")}
        kind="dff"
    }
    if codec=="amr_nb"{kind="amr-nb"}
    if codec=="amr_wb"{kind="amr-wb"}
    if codec=="musepack7"{kind="mpc sv7"}
    if codec=="musepack8"{kind="mpc sv8"}
    if codec=="alac"{kind="alac"}
    if kind=="ogg" && codec=="opus"{kind="opus"}
    if codec=="wavpack"{kind="wv"}
    var bits=0
    if codec.hasPrefix("pcm") || ["flac","alac","ape","wavpack","tta","shorten","tak"].contains(codec) {
        bits=[8,16,20,24,32,64].first{raw.contains("(\($0) bit)")} ?? 0
        if bits==0 {
            if raw.contains(", s16"){bits=16}
            else if raw.contains(", s32") || raw.contains(", flt"){bits=32}
            else if raw.contains(", u8"){bits=8}
            else if raw.contains(", dbl"){bits=64}
        }
    }
    let fields=raw.components(separatedBy:", ")
    guard let pos=fields.firstIndex(of:"\(hz) Hz"),pos+1<fields.count else{throw invalid}
    let layout=standardLayout(fields[pos+1])
    // Only a reported lossy audio stream rate is comparable to an encoder target.
    let rate=fields.first{$0.contains(" kb/s")}.flatMap{Int($0.prefix{$0.isNumber})}
    let kbps=bits==0 && (rate ?? 0)>0 ? rate:nil
    let duration=lines.first(where:{$0.hasPrefix("  Duration: ")})
        .flatMap { line -> Double? in
            let parts=line.dropFirst(12).prefix{$0 != ","}.split(separator:":").compactMap{Double($0)}
            guard parts.count==3 else{return nil}
            let value=parts[0]*3600+parts[1]*60+parts[2]
            return value.isFinite && value>0 ? value:nil
        }
    let media=streams.filter{!($0.contains("Video: ") && $0.contains("(attached pic)"))}
    return AudioInfo(kind:kind,hz:hz,bits:bits,floating:bits>0 && (codec.hasPrefix("pcm_f") || raw.contains(", flt") || raw.contains(", dbl")),layout:layout,originalLayout:fields[pos+1],kbps:kbps,duration:duration,hasOtherStreams:media.count != 1,forcedFormat:forcedFormat)
}
// A neutral local filename prevents an incorrect extension from forcing a demuxer.
func inspect(_ url:URL,_ dir:URL)throws->(URL,AudioInfo){
    let h=try FileHandle(forReadingFrom:url)
    defer{try? h.close()}
    let prefix=[UInt8](try h.read(upToCount:80) ?? Data())
    let ext=url.pathExtension.lowercased()
    let file=dir.appendingPathComponent("audio")
    do {try fm.createSymbolicLink(at:file,withDestinationURL:url)}
    catch {try fm.copyItem(at:url,to:file)}
    if let audio=try? probe(file){return (file,audio)}
    // Some tiny MP3/ADTS clips have too few consecutive frames for auto-probing.
    try AudioJobs.check()
    let sync=prefix.count>1 && prefix[0]==0xff && prefix[1]&0xe0==0xe0
    if ["mp3","aac"].contains(ext),sync || prefix.starts(with:"ID3".utf8),
       let audio=try? probe(file,forcedFormat:ext){return (file,audio)}
    try fm.removeItem(at:file)
    if prefix.starts(with:"tBaK".utf8){throw Problem("此 TAK 编码版本无法解码，部分早期版本暂不支持。")}
    if prefix.starts(with:"FRM8".utf8),prefix.dropFirst(12).starts(with:"DSD ".utf8){throw Problem("无法读取 DFF，请使用未压缩的 DSD 音频。暂不支持 DST 压缩。")}
    throw invalid
}
func identify(_ url:URL)throws->AudioInfo {
    let dir=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:dir,withIntermediateDirectories:false)
    defer{try? fm.removeItem(at:dir)}
    return try inspect(url,dir).1
}

let commonLayouts=["mono","stereo","2.1","3.0","quad","4.0","5.0","5.1","6.1","7.1"]
func layoutName(_ value:String)->String {
    switch value {
    case "auto": return "与源相同"
    case "mono": return "单声道"
    case "stereo": return "立体声"
    case "quad": return "四声道 (Quad)"
    case "4.0": return "4.0（中置后环绕）"
    case "2.1","3.0": return value+" 声道"
    default:return commonLayouts.contains(value) ? value+" 环绕声":value
    }
}
func standardLayout(_ value:String)->String {
    if value=="8 channels (FL+FR+FC+LFE+SL+SR+BL+BR)" {return "7.1"}
    if value=="1 channels"{return "mono"}
    if value=="2 channels"{return "stereo"}
    return String(value.prefix{$0 != "("}).trimmingCharacters(in:.whitespaces)
}
extension Profile {
    var layouts:[String] {
        switch type {
        case "mp3","wma","ape": return ["mono","stereo"]
        case "ogg":return commonLayouts.filter{$0 != "2.1" && $0 != "4.0"}
        case "aac":return commonLayouts.filter{$0 != "7.1"}
        default:return commonLayouts
        }
    }
    func destination(_ choice:String,_ source:String)->String {
        if layouts.contains(choice){return choice}
        if layouts.contains(source){return source}
        return "stereo"
    }
}

// Reduce interleaved samples by peak, without mixing channels or cancelling opposite phases.
// Merge adjacent blocks as the file grows to keep memory bounded.
func scanPCM(_ input:URL,leftOnly:Bool=false,tempoSource:AudioInfo?=nil,options:[String]?=nil)throws->(peaks:[Float],signal:Bool,bpm:Double?,duration:Double?) {
    var sampleCount=0,samplesPerSecond=0
    var analyzer:OpaquePointer?
    if !leftOnly,let source=tempoSource {
        let channels=["mono":1,"stereo":2,"quad":4,"hexagonal":6,"octagonal":8,"cube":8,"hexadecagonal":16,"binaural":2,"downmix":2]
        let fields=source.layout.split(separator:".")
        let values=fields.compactMap{Int($0)}
        var channelCount=channels[source.layout]
        if source.layout.hasSuffix(" channels") {
            channelCount=Int(source.layout.prefix(while:{$0.isNumber}))
        }else if fields.count>=2,values.count==fields.count,values.allSatisfy({(0...32).contains($0)}) {
            channelCount=values.reduce(0,+)
        }
        if let count=channelCount,(1...32).contains(count),source.hz<=Int32.max {
            samplesPerSecond=source.hz * count
            analyzer=tempo_create(Int32(source.hz),Int32(count))
        }
    }
    defer{tempo_free(analyzer)}
    let task=Process(),pipe=Pipe()
    task.executableURL=Bundle.main.resourceURL!.appendingPathComponent("ffmpeg")
    var args=["-v","error","-nostdin","-xerror"]+(options ?? tempoSource?.inputOptions ?? allowed)+["-i",input.path,"-map","0:a:0","-vn"]
    if leftOnly {args += ["-af","pan=mono|c0=c0"]}
    task.arguments=args+["-c:a","pcm_f64le","-f","f64le","pipe:1"]
    task.standardError=FileHandle.nullDevice
    task.standardOutput=pipe
    try AudioJobs.launch(task)
    let stream=pipe.fileHandleForReading
    defer {try? stream.close();if task.isRunning{task.terminate()}}
    var peaks=[Float](),width=1,count=0,peak=0.0,nonzero=false
    while let chunk=try stream.read(upToCount:131072),!chunk.isEmpty {
        var bytes=chunk
        while bytes.count%8 != 0 {
            guard let extra=try stream.read(upToCount:8-bytes.count%8),!extra.isEmpty else{throw invalid}
            bytes.append(extra)
        }
        bytes.withUnsafeBytes { raw in
            let frames=raw.bindMemory(to:Double.self)
            sampleCount+=frames.count
            if let analyzer {tempo_feed(analyzer,frames.baseAddress,frames.count)}
            for sample in frames {
                if sample.isFinite && sample != 0 {nonzero=true}
                if sample.isFinite {peak=max(peak,abs(sample))}
                count+=1
                if count==width {
                    peaks.append(Float(min(1,peak)));peak=0;count=0
                    if peaks.count==4096 {
                        for i in 0..<2048 {peaks[i]=max(peaks[2*i],peaks[2*i+1])}
                        peaks.removeLast(2048);width*=2
                    }
                }
            }
        }
    }
    task.waitUntilExit()
    if count>0{peaks.append(Float(min(1,peak)))}
    guard task.terminationStatus==0,!peaks.isEmpty else{throw Problem("无法完整读取音频波形，请检查源文件。")}
    let bpm=tempo_result(analyzer)
    let duration=samplesPerSecond>0 ? Double(sampleCount)/Double(samplesPerSecond):nil
    return (peaks,nonzero,bpm>0 ? bpm:nil,duration)
}
func preview(_ url:URL)throws->AudioInfo {
    let dir=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:dir,withIntermediateDirectories:false)
    defer{try? fm.removeItem(at:dir)}
    let (input,source)=try inspect(url,dir)
    var info=source
    let scan=try scanPCM(input,tempoSource:source)
    info.peaks=scan.peaks;info.bpm=scan.bpm
    info.duration=scan.duration ?? source.duration
    return info
}
