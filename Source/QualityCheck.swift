import Foundation
@main struct Verify {
 static func main() throws {
    let low=AudioInfo(kind:"wav",hz:44100,bits:16)
    let high=AudioInfo(kind:"wav",hz:96000,bits:24)
    let mixed=Profile("wav",[low,high])
    precondition(mixed.rates.last==44100 && mixed.depths==[8,16] && !mixed.choices.contains(.float32))
    let auto=mixed.limit(Quality(hz:96000,bits:32,floating:true),[low.hz,high.hz])
    precondition(auto.hz==0 && auto.choice == .automatic)
    for source in [low,high] {
        let q=Profile("flac",[source]).resolved(auto,for:source)
        precondition(q.hz==source.hz && q.bits==source.bits)
    }
    let mp3=AudioInfo(kind:"mp3",hz:44100,bits:0,kbps:128)
    precondition(Profile("mp3",[mp3]).resolved(Quality(),for:mp3).kbps==128)
    precondition(Profile("wav").sample(37800)==32000)
    if CommandLine.arguments.dropFirst().first=="--limits" {print("Limits OK");return}
    let root=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
    let seed=root.appendingPathComponent("full-range.wav")
    try run("ffmpeg",["-v","error","-f","lavfi","-i","sine=frequency=440:sample_rate=384000:duration=0.25","-c:a","pcm_s32le",seed.path])
    for format in normal {
        let src=try convert(seed,format,root,Quality())
        let fake=root.appendingPathComponent("识别 "+format+(format=="wav" ? ".aac":".wav"))
        try fm.copyItem(at:src,to:fake)
        do{print(format,try identify(fake).detail)}catch{print("ERROR",format,error)}
    }
    for type in normal {
        let p=Profile(type)
        for hz in p.rates {
            let bits=p.lossy ? [0]:p.depths
            for b in bits {
                let q=p.limit(Quality(hz:hz,bits:b,kbps:320,vorbis:9),[])
                do {
                    let file=try convert(seed,type,root,q)
                    let info=try identify(file)
                    if info.hz != hz || info.bits != b {throw invalid}
                    print("OK",type,hz,b,q.kbps)
                    try fm.removeItem(at:file)
                }catch{ print("ERROR",type,hz,b,error) }
                fflush(stdout)
            }
        }
    }
 }
}
