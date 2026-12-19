import Foundation
import Synchronization

// All files are synthetic. Never ask Finder to trash a file during a test.
@main struct ReleaseCheck {
    static func main() {
        do {try check()}
        catch {fputs("FAIL "+error.localizedDescription+"\n",stderr);exit(1)}
    }
    static func check()throws{
        let root=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        var passed=0
        func verify(_ condition:Bool,_ name:String)throws{
            guard condition else{throw Problem(name)}
            print("PASS",name);fflush(stdout);passed+=1
        }
        func make(_ name:String,_ args:[String])throws->URL{
            let dest=root.appendingPathComponent(name)
            try run("ffmpeg",["-v","error","-nostdin","-n"]+args+[dest.path])
            return dest
        }
        func tone(_ hz:Int=44100,_ duration:String="1")->[String]{
            ["-f","lavfi","-i","sine=frequency=440:sample_rate=\(hz):duration=\(duration)"]
        }
        let source=try make("测试 🎧 #1%.wav",tone())
        let unchanged=try Data(contentsOf:source)
        let stamp=SourceStamp(source)
        let low=AudioInfo(kind:"wav",hz:16000,bits:16,layout:"mono")
        let high=AudioInfo(kind:"wav",hz:44100,bits:16)
        let mp3=Profile("mp3",[low,high])
        let values=mp3.commonBitrates(Quality(),[16000,44100],true)
        try verify(values.first==32 && values.last==160 && mp3.limit(Quality(kbps:8),[16000,44100],true).kbps==0,"mixed MP3 rates")
        try verify(mp3.commonBitrates(Quality(hz:16000),[16000,44100],true).first==8,"manual sample rate")
        let stereo=AudioInfo(kind:"wav",hz:16000,bits:16)
        let mono=AudioInfo(kind:"wav",hz:44100,bits:16,layout:"mono")
        try verify(Profile("aac",[stereo,mono]).commonBitrates(Quality(),[16000,44100],true).last==192,"per-track AAC channel ceilings")
        let clip=try make("开头有声.wav",["-f","lavfi","-i","aevalsrc=0.7*sin(2*PI*800*t)*lt(t\\,0.002):s=96000:d=1"])
        for hz in Profile("wma").rates {
            let out=try convert(clip,"wma",root,Quality(hz:hz))
            let a=try preview(out)
            try verify(a.hz==hz && (a.peaks.max() ?? 0)>0.25 && (a.duration ?? 0)>=1,"WMA transient \(hz)")
        }
        for ms in [1,10,20,50,100,200] {
            let seed=try make("短音\(ms).wav",tone(44100,String(Double(ms)/1000)))
            for type in ["wma","ogg"] {
                let out=try convert(seed,type,root,Quality())
                let a=try preview(out)
                let length=(a.duration ?? 0)*44100
                let error=length-(Double(ms)*44.1).rounded()
                try verify((a.peaks.max() ?? 0)>0.03 && error >= -1 && error<=(type=="ogg" ? 1:2048),"\(type) \(ms) ms")
            }
        }
        for layout in ["3.1","4.1","3.0(back)"]{
            let seed=try make(layout+".wav",tone()+["-ch_layout",layout])
            let a=try preview(seed)
            try verify(abs((a.duration ?? 0)-1)<0.0001,"duration "+layout)
            if layout=="3.0(back)"{
                for type in ["wav","flac"]{
                    let out=try convert(seed,type,root,Quality())
                    try verify(try identify(out).originalLayout==layout,"preserve rear center "+type)
                }
            }
        }
        let lowTone=try make("31Hz.wav",["-f","lavfi","-i","sine=frequency=31:sample_rate=44100:duration=12"])
        try verify(try preview(lowTone).bpm==nil,"steady 31 Hz tone")
        let multi=try make("两音轨.m4a",tone()+tone(48000)+["-map","0:a","-map","1:a"])
        let video=try make("有画面.mp4",tone()+["-f","lavfi","-i","color=s=64x64:duration=1","-c:v","mpeg4"])
        var recycled=[URL]()
        func convertDeleting(_ file:URL,_ separate:((URL)throws->URL)?=nil)throws->ConversionResult{
            try convertTrack(file,"wav",root,Quality(),deleteOriginal:true,expectedSource:SourceStamp(file),separate:separate,recycle:{recycled.append($0)})
        }
        for src in [multi,video] {
            let r=try convertDeleting(src)
            try verify(!r.trashed && r.warning != nil && recycled.isEmpty,"keep "+src.lastPathComponent)
        }
        let swap=try convertDeleting(source){output in
            try fm.moveItem(at:output,to:output.appendingPathExtension("orig"))
            try fm.copyItem(at:clip,to:output)
            return root
        }
        try verify(!swap.trashed && swap.warning != nil && recycled.isEmpty,"substituted output")
        let failure=try convertDeleting(source){_ in throw Problem("simulated separation failure")}
        try verify(!failure.trashed && failure.warning != nil && recycled.isEmpty && fm.fileExists(atPath:failure.output.path),"failed separation")
        let replaced=try make("被替换.wav",tone())
        let old=SourceStamp(replaced)
        try fm.moveItem(at:replaced,to:replaced.appendingPathExtension("bak"))
        try fm.copyItem(at:clip,to:replaced)
        var blocked=false
        do{_=try convertTrack(replaced,"mp3",root,Quality(),deleteOriginal:true,expectedSource:old,recycle:{recycled.append($0)})}
        catch{blocked=error.localizedDescription.contains("源文件发生了变化")}
        try verify(blocked && recycled.isEmpty,"replaced queued file")
        let changed=try convertDeleting(replaced){_ in
            try fm.moveItem(at:replaced,to:replaced.appendingPathExtension("saved"))
            try fm.copyItem(at:source,to:replaced)
            return root
        }
        try verify(!changed.trashed && recycled.isEmpty,"source changed during split")
        let job=AudioJobs()
        let cancellation=try AudioJobs.$current.withValue(job){
            try convertDeleting(source){_ in job.cancel();return root}
        }
        try verify(!cancellation.trashed && recycled.isEmpty,"cancel before recycle")
        let clean=try convertDeleting(source)
        try verify(clean.trashed && recycled==[source] && clean.warning==nil,"success calls test recycler once")
        let regular=try convertTrack(source,"flac",nil,Quality(),recycle:{recycled.append($0)})
        try verify(!regular.trashed && recycled==[source],"default retains source")
        let lfe=try make("仅低频.wav",["-f","lavfi","-i","aevalsrc=0|0|0|0.5*sin(2*PI*60*t)|0|0:c=5.1:s=44100:d=1","-c:a","pcm_f32le"])
        var protected=false
        do{_=try convertTrack(lfe,"mp3",root,Quality(),deleteOriginal:true,recycle:{recycled.append($0)})}
        catch{protected=error.localizedDescription.contains("声音完全消失")}
        try verify(protected && recycled==[source],"reject silent downmix of non-silent 5.1")
        let silence=try make("静音.wav",["-f","lavfi","-i","anullsrc=r=44100:cl=stereo:d=0.2","-c:a","pcm_s16le"])
        let silent=try convertTrack(silence,"wav",root,Quality(layout:"mono"),deleteOriginal:true,recycle:{recycled.append($0)})
        try verify(silent.warning != nil && !silent.trashed && recycled==[source] && (try !preview(silent.output).peaks.contains{$0>0}),"keep intentional silence")
        let same=Mutex<[URL]>([])
        DispatchQueue.concurrentPerform(iterations:6){_ in
            if let file=try? convert(source,"mp3",root,Quality(),progress:{_ in}) {
                same.withLock{$0.append(file)}
            }
        }
        let urls=same.withLock{$0}
        try verify(Set(urls).count==6 && urls.allSatisfy{(SourceStamp($0)?.size ?? 0)>0},"six simultaneous exports")
        let long=root.appendingPathComponent(String(repeating:"x",count:251)+".wav")
        try fm.copyItem(at:source,to:long)
        for type in ["wav","flac"] {
            let out=try convert(long,type,root,Quality())
            try verify(out != long && out.pathExtension==type && out.lastPathComponent.utf8.count<=255,"long filename "+type)
        }
        for name in ["empty.wav","short.mp3","truncated.wav"]{
            let url=root.appendingPathComponent(name)
            try unchanged.prefix(name=="empty.wav" ? 0:name=="short.mp3" ? 4:4020).write(to:url)
            try verify((try? preview(url))==nil,"reject "+name)
        }
        for (ext,hz,br,ch) in [("mp3",32000,80,1),("mp3",32000,96,1),("mp3",32000,128,2),("aac",7350,64,2)] {
            let src=try make("short-\(br)."+ext,["-f","lavfi","-i","sine=frequency=550:sample_rate=\(hz):duration=0.125","-ac","\(ch)","-b:a","\(br)k"])
            try verify(try preview(src).hz==hz,"short \(ext) \(br)")
        }
        let inbox=QuickInbox(support:root)
        let ticket=try inbox.submit([source])
        try verify(try inbox.take(ticket)==[source] && inbox.take(ticket)==nil,"Finder ticket consumed only once")
        if CommandLine.arguments.count>2 {
            let models=URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
            let short=try make("分轨.wav",tone(44100,"0.12")+["-ac","2"])
            for useMP3 in [false,true] {
                let plan=SeparationPlan(folder:models.appendingPathComponent("伴奏分离模型"),mp3:useMP3,gpu:false,harmonyDirectory:models.appendingPathComponent("和声分离模型"))
                let directory=try plan.split(short,beside:short){_ in}
                for name in ["人声","伴奏","主唱","和声"] {
                    let out=directory.appendingPathComponent(name+(useMP3 ? ".mp3":".wav"))
                    let audio=try preview(out)
                    try verify(audio.layout=="stereo" && abs((audio.duration ?? 0)-0.12)<0.0001,"CPU "+out.lastPathComponent)
                }
            }
        }
        try verify(SourceStamp(source)==stamp && (try Data(contentsOf:source))==unchanged,"source unchanged")
        let leftovers=try fm.contentsOfDirectory(atPath:root.path).filter{$0.hasPrefix(".audio-") || $0.hasPrefix(".stems-")}
        try verify(leftovers.isEmpty,"temporary cleanup")
        print("Passed \(passed) tests")
    }
}
